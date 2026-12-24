import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_process_lease.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_engine_process_tracker.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_memory_guard.dart';

/// Native terminal statistics. Missing or malformed fields remain unknown.
class ResidentGenerationMetrics {
  const ResidentGenerationMetrics({
    this.generatedTokens,
    this.decodeMilliseconds,
    this.tokensPerSecond,
  });

  factory ResidentGenerationMetrics.fromTimings(Object? timings) {
    final map = timings is Map ? timings : const {};
    double? nonnegative(Object? value) =>
        value is num && value.isFinite && value >= 0
            ? value.toDouble()
            : null;
    final count = map['predicted_n'];
    return ResidentGenerationMetrics(
      generatedTokens: count is int && count >= 0 ? count : null,
      decodeMilliseconds: nonnegative(map['predicted_ms']),
      tokensPerSecond: nonnegative(map['predicted_per_second']),
    );
  }

  final int? generatedTokens;
  final double? decodeMilliseconds;
  final double? tokensPerSecond;
}

class ResidentRuntimeBusy implements Exception {}

/// The owned child did not confirm exit; no second engine may be started.
class ResidentRuntimeShutdownPending implements Exception {}

/// The engine completed transport but exhausted the requested output budget.
class ResidentGenerationLimitReached implements Exception {}

/// Closed startup phases retained in diagnostics; never attach error text,
/// process arguments, model paths, session IDs, ports or authentication data.
enum _ResidentStartupStage {
  preflight,
  previousShutdown,
  loopbackAllocation,
  authSetup,
  resourceCheck,
  executableLaunch,
  processOwnership,
  healthWait,
  processExited,
}

void _logStartupFailure(_ResidentStartupStage stage, Object error,
    Stopwatch watch, CancellationToken cancellation) {
  final kind = switch (error) {
    WindowsMemoryPressure() => 'memory_pressure',
    ResidentRuntimeShutdownPending() => 'shutdown_pending',
    _ when cancellation.isCancelled => 'cancelled',
    ProcessException() => 'process_exception',
    SocketException() => 'socket_exception',
    TimeoutException() => 'timeout',
    _ResidentStartupExit() => 'early_exit',
    ArgumentError() => 'argument_error',
    IOException() => 'io_exception',
    _ => 'unexpected',
  };
  RuntimeEventLog.instance.emit(
    '[ASSISTANT_RESIDENT_START_FAILURE] stage=${stage.name} kind=$kind '
    'elapsed_ms=${watch.elapsedMilliseconds}');
}

/// Preserves the existing StateError contract while distinguishing an exited
/// startup child from an unexpected Dart error; no exit code is logged.
class _ResidentStartupExit extends StateError {
  _ResidentStartupExit() : super('Local runtime failed to start.');
}

/// One local, authenticated process and one cache slot. Nothing is persisted.
/// A different model or conversation starts a fresh process by default.
/// The test-only opt-in below qualifies pinned CPU session isolation.
class ResidentCompletionRuntime {
  ResidentCompletionRuntime({
    this.idleTimeout = const Duration(minutes: 5),
    this.contextSize = 4096,
    this.windowsResources,
    this.qualifyIsolatedCpuSessionReuse = false,
  }) : assert(contextSize > 0);

  final Duration idleTimeout;
  final int contextSize;
  final ResourceMonitor? windowsResources;

  /// Experimental qualification only. No application provider enables this.
  /// Pinned llama.cpp b11753 resets KV on cache_prompt:false; do not enable
  /// this for arbitrary binaries or GPU routes without separate evidence.
  final bool qualifyIsolatedCpuSessionReuse;
  bool _isolatedReuseActive = false;
  String? _cacheSession;

  WindowsMemoryGuard? _memoryGuard() {
    final resources = windowsResources;
    return resources == null ? null : WindowsMemoryGuard(resources, abort: () {
      _process?.kill();
    });
  }
  Process? _process;
  Process? _terminating;
  Future<void>? _closing;
  ResidentProcessLease? _lease;
  HttpClient? _client;
  int? _port;
  String? _key;
  String? _identity;
  Timer? _idle;
  bool _busy = false;
  CancellationToken? _activeCancellation;
  int? get processId => _process?.pid;
  ResidentGenerationMetrics? _lastGenerationMetrics;
  ResidentGenerationMetrics? get lastGenerationMetrics => _lastGenerationMetrics;

  /// Load the engine without generating or adding any conversation tokens.
  Future<void> prepare({required String executable, required String modelPath,
      required String sessionId, required int threads, String? device, int? batchSize,
      int? ubatchSize, bool flashAttention = false}) async {
    if (_busy) throw ResidentRuntimeBusy();
    _busy = true;
    _idle?.cancel();
    final memory = _memoryGuard();
    final cancellation = CancellationToken();
    final startupWatch = Stopwatch()..start();
    var stage = _ResidentStartupStage.preflight;
    try {
      await memory?.start();
      await _ensureStarted(executable, modelPath, sessionId, threads,
          cancellation, batchSize, ubatchSize, device, flashAttention, memory,
          null, (next) => stage = next);
      stage = _ResidentStartupStage.resourceCheck;
      memory?.check();
    } catch (error) {
      _logStartupFailure(stage, error, startupWatch, cancellation);
      await close();
      memory?.check();
      rethrow;
    } finally {
      memory?.release();
      _busy = false;
      if (_process != null) _idle = Timer(idleTimeout, _closeInBackground);
    }
  }

  Stream<String> generate({
    required String executable,
    required String modelPath,
    required String sessionId,
    required String prompt,
    required int maxTokens,
    required double temperature,
    required double topP,
    required double repeatPenalty,
    required int threads,
    int? batchSize,
    int? ubatchSize,
    bool flashAttention = false,
    String? device,
    int? gpuLayers,
    required CancellationToken cancellation,
    void Function(int cached, int evaluated)? onPromptUsage,
    bool rejectTokenLimit = false,
  }) async* {
    if (_busy) throw ResidentRuntimeBusy();
    // A rejected concurrent call must not clear the active request's data.
    _lastGenerationMetrics = null;
    if (cancellation.isCancelled) throw StateError('Inference cancelled.');
    _busy = true;
    _idle?.cancel();
    _activeCancellation = cancellation;
    cancellation.onCancel(() {
      if (identical(_activeCancellation, cancellation)) _closeInBackground();
    });
    final memory = _memoryGuard();
    var transportCompleted = false;
    var shutdownAttempted = false;
    final startupWatch = Stopwatch()..start();
    var stage = _ResidentStartupStage.preflight;
    var startupComplete = false;
    try {
      await memory?.start();
      if (batchSize != null && (batchSize < 1 || batchSize > 2048)) {
        throw ArgumentError.value(batchSize, 'batchSize');
      }
      if (ubatchSize != null && (ubatchSize < 1 || ubatchSize > 2048 ||
          (batchSize != null && ubatchSize > batchSize))) {
        throw ArgumentError.value(ubatchSize, 'ubatchSize');
      }
      if (device != null && !RegExp(r'^(?:Vulkan|CUDA)\d+$').hasMatch(device)) {
        throw ArgumentError.value(device, 'device');
      }
      resolveGpuLayers(device, gpuLayers);
      final firstContentWatch = Stopwatch()..start();
      var sawContent = false;
      await _ensureStarted(executable, modelPath, sessionId, threads, cancellation,
          batchSize, ubatchSize, device, flashAttention, memory, gpuLayers,
          (next) => stage = next);
      stage = _ResidentStartupStage.resourceCheck;
      memory?.check();
      startupComplete = true;
      if (cancellation.isCancelled) throw StateError('Inference cancelled.');
      final resetSession = _isolatedReuseActive && _cacheSession != sessionId;
      var resetVerified = !resetSession;
      final request = await _request('POST', '/completion');
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({
        'prompt': prompt, 'n_predict': maxTokens, 'temperature': temperature,
        'top_p': topP, 'top_k': 40, 'repeat_penalty': repeatPenalty,
        'cache_prompt': !resetSession, 'id_slot': 0, 'stream': true,
        if (resetSession) 'return_progress': true,
      }));
      final response = await request.close().timeout(const Duration(minutes: 4));
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('Local inference returned HTTP ${response.statusCode}.');
      }
      var stopped = false;
      var tokenLimitReached = false;
      ResidentGenerationMetrics? terminalMetrics;
      await for (final line in response.transform(utf8.decoder)
          .transform(const LineSplitter()).timeout(const Duration(minutes: 4))) {
        memory?.check();
        if (cancellation.isCancelled) throw StateError('Inference cancelled.');
        if (!line.startsWith('data:')) continue;
        final raw = line.substring(5).trim();
        if (raw == '[DONE]') continue;
        final value = jsonDecode(raw) as Map<String, dynamic>;
        if (value.containsKey('error')) throw StateError('Local generation failed.');
        if (resetSession && value.containsKey('prompt_progress')) {
          final progress = value['prompt_progress'];
          // b11753 reports cache size before the first generated token.
          // Do not forward text without explicit zero-cache proof.
          if (progress is! Map || progress['cache'] is! int || progress['cache'] != 0) {
            throw StateError('Local session cache reset could not be verified.');
          }
          if (!resetVerified) {
            resetVerified = true;
            RuntimeEventLog.instance.emit('[ASSISTANT_RESIDENT_SESSION] reset=verified');
          }
        }
        final content = value['content'] as String? ?? '';
        if (content.isNotEmpty && !resetVerified) {
          throw StateError('Local session cache reset could not be verified.');
        }
        if (content.isNotEmpty) {
          if (!sawContent) {
            sawContent = true;
            RuntimeEventLog.instance.emit('[ASSISTANT_RESIDENT_PHASE] phase=first_content elapsed_ms=${firstContentWatch.elapsedMilliseconds}');
          }
          yield content;
        }
        if (value['stop'] == true) {
          stopped = true;
          tokenLimitReached = value['stop_type'] == 'limit';
          final timings = value['timings'];
          if (resetSession && (!resetVerified || timings is! Map ||
              timings['cache_n'] is! int || timings['cache_n'] != 0)) {
            throw StateError('Local session cache reset could not be verified.');
          }
          terminalMetrics = ResidentGenerationMetrics.fromTimings(timings);
          if (timings is Map) {
            onPromptUsage?.call((timings['cache_n'] as num?)?.toInt() ?? 0,
                (timings['prompt_n'] as num?)?.toInt() ?? 0);
          }
        }
      }
      if (cancellation.isCancelled) throw StateError('Inference cancelled.');
      memory?.check();
      if (!stopped) throw StateError('Local inference ended without completion.');
      transportCompleted = true;
      if (_isolatedReuseActive) _cacheSession = sessionId;
      if (rejectTokenLimit && tokenLimitReached) throw ResidentGenerationLimitReached();
      _lastGenerationMetrics = terminalMetrics;
    } catch (error) {
      if (!startupComplete) {
        _logStartupFailure(stage, error, startupWatch, cancellation);
      }
      if (error is! ResidentGenerationLimitReached || memory?.tripped == true) {
        shutdownAttempted = true;
        await close();
      }
      memory?.check();
      rethrow;
    } finally {
      try {
        // Cancelling an async* subscription at a yield can enter finally
        // without throwing. Do not retain a server that may still generate
        // into its single slot. Wait for the shared, confirmed shutdown
        // before clearing the busy flag. Normal completed responses and
        // completed token-limit responses keep their warm cache.
        if (!shutdownAttempted &&
            (!transportCompleted || cancellation.isCancelled)) {
          await close();
        }
      } finally {
        memory?.release();
        _activeCancellation = null;
        _busy = false;
        if (_process != null) _idle = Timer(idleTimeout, _closeInBackground);
      }
    }
  }

  Future<HttpClientRequest> _request(String method, String endpoint) async {
    final request = await _client!.openUrl(method,
        Uri(scheme: 'http', host: '127.0.0.1', port: _port, path: endpoint));
    // Model startup and shutdown can close a server-side keep-alive socket.
    // A fresh loopback connection avoids reusing it for the next generation.
    request.persistentConnection = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_key');
    return request;
  }

  Future<void> _ensureStarted(String executable, String model, String session,
      int threads, CancellationToken cancellation, int? batchSize, int? ubatchSize,
      String? device, bool flashAttention, WindowsMemoryGuard? memory,
      int? gpuLayers, void Function(_ResidentStartupStage) setStage) async {
    final layers = resolveGpuLayers(device, gpuLayers);
    final isolatedReuse = qualifyIsolatedCpuSessionReuse && device == null && layers == 0;
    // Only the opt-in proof shares the process across sessions. Include the
    // model file revision and thread count in its engine identity.
    String sessionOrRevision = session;
    if (isolatedReuse) {
      final file = await File(model).stat();
      sessionOrRevision = '${file.size}:${file.modified.microsecondsSinceEpoch}:$threads';
    }
    final identity = '$executable\u0000$model\u0000$sessionOrRevision\u0000$batchSize\u0000$ubatchSize\u0000$device\u0000$flashAttention\u0000$layers\u0000$isolatedReuse';
    if (_process != null && _identity == identity) return;
    final startupWatch = Stopwatch()..start();
    setStage(_ResidentStartupStage.previousShutdown);
    await close();
    if (cancellation.isCancelled) throw StateError('Inference cancelled.');
    setStage(_ResidentStartupStage.loopbackAllocation);
    _port = await allocateLoopbackPort();
    setStage(_ResidentStartupStage.authSetup);
    final random = Random.secure();
    _key = List.generate(32, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    _client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    setStage(_ResidentStartupStage.resourceCheck);
    memory?.check();
    if (cancellation.isCancelled) throw StateError('Inference cancelled.');
    setStage(_ResidentStartupStage.executableLaunch);
    final process = await launchResidentProcess(executable, [
      '-m', model, '--host', '127.0.0.1', '--port', '$_port', '--api-key', _key!,
      '-c', '$contextSize', '-t', '${threads.clamp(1, 8)}', '-ngl', '$layers', '--parallel', '1',
      // Avoid an extra synthetic generation before the first real request.
      // Measured with this pinned Vulkan package; CPU/legacy paths unchanged.
      if (device != null) ...['--device', device, '--no-warmup'],
      if (flashAttention) ...['--flash-attn', 'on'],
      '--threads-batch', '${threads.clamp(1, 8)}',
      // Bound recurrent-state rollback only for an explicitly measured profile.
      if (batchSize != null) ...['--batch-size', '$batchSize'],
      if (ubatchSize != null) ...['--ubatch-size', '$ubatchSize'],
      // Keep authenticated loopback and no slot-save endpoint. Disable the
      // server-wide RAM cache, which otherwise may restore another prompt.
      if (isolatedReuse) ...['--cache-ram', '0', '--no-cache-idle-slots'],
      '--no-slots', '--sleep-idle-seconds', '${idleTimeout.inSeconds.clamp(1, 86400)}',
    ]);
    RuntimeEventLog.instance.emit('[ASSISTANT_RESIDENT_PHASE] phase=process_started elapsed_ms=${startupWatch.elapsedMilliseconds}');
    _process = process;
    setStage(_ResidentStartupStage.processOwnership);
    WindowsEngineProcessTracker.instance.track(process);
    _lease = ResidentProcessLease.attach(process.pid);
    _identity = identity;
    _isolatedReuseActive = isolatedReuse;
    _cacheSession = null;
    // Drain both pipes. Neither prompts, process arguments nor credentials go
    // to diagnostics. The API returns only bounded error status to callers.
    unawaited(process.stdout.drain<void>().catchError((Object _) {}));
    unawaited(process.stderr.drain<void>().catchError((Object _) {}));
    int? exitCode;
    unawaited(process.exitCode.then((value) {
      exitCode = value;
      if (identical(_process, process)) {
        _process = null;
        _identity = null;
        _isolatedReuseActive = false;
        _cacheSession = null;
      }
    }));
    memory?.check();
    setStage(_ResidentStartupStage.healthWait);
    final deadline = DateTime.now().add(residentStartupTimeout);
    while (DateTime.now().isBefore(deadline)) {
      memory?.check();
      if (cancellation.isCancelled) throw StateError('Inference cancelled.');
      if (exitCode != null) {
        setStage(_ResidentStartupStage.processExited);
        throw _ResidentStartupExit();
      }
      try {
        final request = await _request('GET', '/health');
        final response = await request.close().timeout(const Duration(seconds: 2));
        final ready = response.statusCode == HttpStatus.ok;
        await response.drain<void>();
        if (ready) {
          RuntimeEventLog.instance.emit('[ASSISTANT_RESIDENT_PHASE] phase=health_ready elapsed_ms=${startupWatch.elapsedMilliseconds}');
          return;
        }
      } on IOException {
        // The socket is unavailable until model startup reaches the HTTP loop.
      } on TimeoutException {
        // Retry within the bounded startup window.
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    throw TimeoutException('Local model startup timed out.');
  }

  /// Production budget remains unchanged. Tests may use a bounded synthetic
  /// child which never becomes ready without waiting two minutes.
  Duration get residentStartupTimeout => const Duration(minutes: 2);

  /// Native loopback allocation seam for deterministic startup-failure tests.
  Future<int> allocateLoopbackPort() async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      return probe.port;
    } finally {
      await probe.close();
    }
  }

  /// Real launch remains the default; tests may substitute a short-lived
  /// owned child without downloading any model or exposing its arguments.
  Future<Process> launchResidentProcess(String executable,
      List<String> arguments) => Process.start(executable, arguments);

  /// Only an idle resident can be released for a new memory admission.
  Future<void> releaseForAdmission() async {
    if (_busy) throw ResidentRuntimeBusy();
    await close();
  }

  /// Legacy defaults remain identical. CPU-only may explicitly request zero
  /// layers; a positive, bounded offload must name the selected GPU device.
  static int resolveGpuLayers(String? device, int? requested) {
    if (device == null) {
      if (requested == null || requested == 0) return 0;
      throw ArgumentError.value(requested, 'gpuLayers');
    }
    if (requested == null) return 99;
    if (requested < 1 || requested > 513) {
      throw ArgumentError.value(requested, 'gpuLayers');
    }
    return requested;
  }

  void _closeInBackground() {
    unawaited(close().catchError((Object error) {
      RuntimeEventLog.instance.emit('[ASSISTANT_RESIDENT_CLOSE] status=pending');
    }));
  }

  /// All callers share the same shutdown; never release an engine identity
  /// as proof that its actual OS process has exited.
  Future<void> close() => _closing ??= _closeOwnedProcess().whenComplete(() {
    _closing = null;
  });

  Future<void> _closeOwnedProcess() async {
    _idle?.cancel();
    _idle = null;
    final process = _terminating ?? _process;
    _terminating = process;
    _process = null;
    _identity = null;
    _isolatedReuseActive = false;
    _cacheSession = null;
    _client?.close(force: true);
    _client = null;
    _key = null;
    _port = null;
    _lease?.close();
    _lease = null;
    if (process == null) return;
    final watch = Stopwatch()..start();
    await confirmExit(
      exitCode: process.exitCode,
      terminate: (force) {
        process.kill(force ? ProcessSignal.sigkill : ProcessSignal.sigterm);
      },
    );
    // Retain the process if confirmation failed, so future close/admission
    // attempts cannot silently forget it and start another memory allocation.
    _terminating = null;
    RuntimeEventLog.instance.emit(
      '[ASSISTANT_RESIDENT_CLOSE] status=exited elapsed_ms=${watch.elapsedMilliseconds}');
  }

  /// Wait for both graceful and forced termination. Injectable callbacks keep
  /// the timeout path testable without intentionally hanging a real engine.
  static Future<void> confirmExit({
    required Future<int> exitCode,
    required void Function(bool force) terminate,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    terminate(false);
    try {
      await exitCode.timeout(timeout);
      return;
    } on TimeoutException {
      terminate(true);
    }
    try {
      await exitCode.timeout(timeout);
    } on TimeoutException {
      throw ResidentRuntimeShutdownPending();
    }
  }
}



