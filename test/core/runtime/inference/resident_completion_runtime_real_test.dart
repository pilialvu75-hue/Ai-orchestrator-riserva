import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_process_lease.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';

class _StartupFixture extends ResidentCompletionRuntime {
  _StartupFixture(this.failure);
  final String failure;
  int allocated = 0;
  int launched = 0;
  Process? child;

  @override
  Duration get residentStartupTimeout => failure == 'health_timeout'
      ? const Duration(milliseconds: 300)
      : super.residentStartupTimeout;

  @override
  Future<int> allocateLoopbackPort() async {
    allocated++;
    if (failure == 'loopback') {
      throw const SocketException('synthetic-private-loopback-detail');
    }
    return super.allocateLoopbackPort();
  }

  @override
  Future<Process> launchResidentProcess(String executable,
      List<String> arguments) async {
    launched++;
    if (failure == 'launch') {
      throw ProcessException('synthetic-private-executable', arguments,
          'synthetic-private-launch-detail');
    }
    // Real, owned child which never serves /health. Delay exit sufficiently
    // for the production process tracker and Windows lifetime lease to attach.
    final seconds = failure == 'health_timeout' ? 30 : 3;
    final process = await (Platform.isWindows
        ? Process.start('powershell.exe', ['-NoProfile', '-NonInteractive',
            '-Command', 'Start-Sleep -Seconds $seconds; exit 7'])
        : Process.start('/bin/sh', ['-c', 'exec sleep $seconds']));
    child = process;
    return process;
  }
}

class _RecordingFallback extends LocalRuntimeProvider {
  int calls = 0;

  @override
  Stream<InferenceResponse> streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) async* {
    calls++;
    yield InferenceResponse.token(text: 'CLI', model: request.modelId);
    yield InferenceResponse.finalChunk(
        text: 'CLI', tokensGenerated: 1, model: request.modelId);
  }
}

List<String> _startupFailures() => RuntimeEventLog.instance.entries
    .where((entry) => entry.tag == 'ASSISTANT_RESIDENT_START_FAILURE')
    .map((entry) => entry.message).toList();

class _NoCliProvider extends LocalRuntimeProvider {
  @override
  Future<Process> startRuntimeProcess(String executable, List<String> arguments) =>
      throw StateError('Resident smoke test must not fall back to CLI.');
}


class _CompletedRuntime extends ResidentCompletionRuntime {
  @override
  Stream<String> generate({
    required String executable, required String modelPath,
    required String sessionId, required String prompt, required int maxTokens,
    required double temperature, required double topP,
    required double repeatPenalty, required int threads,
    int? batchSize, int? ubatchSize, bool flashAttention = false,
    String? device, int? gpuLayers, required CancellationToken cancellation,
    void Function(int cached, int evaluated)? onPromptUsage,
    bool rejectTokenLimit = false,
  }) async* {
    expect(rejectTokenLimit, isTrue);
    yield 'OK';
  }
}


class _IsolationQualificationRuntime extends ResidentCompletionRuntime {
  _IsolationQualificationRuntime() : super(qualifyIsolatedCpuSessionReuse: true);
  final launches = <List<String>>[];

  @override
  Future<Process> launchResidentProcess(String executable,
      List<String> arguments) {
    launches.add(List.of(arguments));
    return super.launchResidentProcess(executable, arguments);
  }
}

// An owned process and a loopback HTTP fixture exercise the actual client
// parser; even a server which sends content before proof must not emit it.
class _InvalidCacheProofRuntime extends ResidentCompletionRuntime {
  _InvalidCacheProofRuntime(this.proof)
      : super(qualifyIsolatedCpuSessionReuse: true);
  final Object? proof;
  HttpServer? fixture;
  Map<String, dynamic>? requestPayload;

  @override
  Future<Process> launchResidentProcess(String executable,
      List<String> arguments) async {
    final port = int.parse(arguments[arguments.indexOf('--port') + 1]);
    fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    fixture!.listen((request) async {
      if (request.uri.path == '/health') {
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
        return;
      }
      requestPayload = jsonDecode(await utf8.decoder.bind(request).join())
          as Map<String, dynamic>;
      request.response.headers.contentType = ContentType('text', 'event-stream');
      request.response.write('data: ${jsonEncode(<String, dynamic>{
        if (proof != null) 'prompt_progress': proof,
        'content': 'MUST_NOT_EMIT', 'stop': false,
      })}\n\n');
      await request.response.close();
    });
    return Platform.isWindows
        ? Process.start('powershell.exe', ['-NoProfile', '-NonInteractive',
            '-Command', 'Start-Sleep -Seconds 15'])
        : Process.start('/bin/sh', ['-c', 'exec sleep 15']);
  }
}

// This is a real loopback integration test. The default widget-test binding
// replaces HttpClient with an HTTP-400 fake, including localhost requests.
class _RealRuntimeBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _RealRuntimeBinding();
  final helper = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_HELPER'];
  final model = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODEL'];
  final server = helper == null ? null : p.join(p.dirname(helper), 'runtime-modern', 'llama-server.exe');
  final skip = !Platform.isWindows || server == null || model == null || !File(server).existsSync();

  for (final scenario in ['preflight', 'loopback', 'launch', 'health_exit', 'health_timeout']) {
    test('resident startup failure stage is bounded and private: $scenario',
        () async {
      final runtime = _StartupFixture(scenario);
      RuntimeEventLog.instance.clear();
      try {
        final output = runtime.generate(
          executable: 'synthetic-private-executable',
          modelPath: 'synthetic-private-model',
          sessionId: 'synthetic-private-session',
          prompt: 'synthetic-private-prompt',
          maxTokens: 8, temperature: 0, topP: 0.9, repeatPenalty: 1.1,
          threads: 2, gpuLayers: 0,
          batchSize: scenario == 'preflight' ? 0 : 128,
          cancellation: CancellationToken(),
        ).join();
        if (scenario == 'preflight') {
          await expectLater(output, throwsArgumentError);
        } else if (scenario == 'loopback') {
          await expectLater(output, throwsA(isA<SocketException>()));
        } else if (scenario == 'launch') {
          await expectLater(output, throwsA(isA<ProcessException>()));
        } else if (scenario == 'health_timeout') {
          await expectLater(output, throwsA(isA<TimeoutException>()));
        } else {
          await expectLater(output, throwsStateError);
        }
        final expected = switch (scenario) {
          'preflight' => 'stage=preflight kind=argument_error',
          'loopback' => 'stage=loopbackAllocation kind=socket_exception',
          'launch' => 'stage=executableLaunch kind=process_exception',
          'health_timeout' => 'stage=healthWait kind=timeout',
          _ => 'stage=processExited kind=early_exit',
        };
        expect(_startupFailures(), hasLength(1));
        final entry = _startupFailures().single;
        expect(entry, matches(RegExp(
          r'^\[ASSISTANT_RESIDENT_START_FAILURE\] ' +
              expected + r' elapsed_ms=\d+$')));
        expect(entry, isNot(contains('synthetic-private')));
        expect(runtime.allocated, scenario == 'preflight' ? 0 : 1);
        expect(runtime.launched,
            scenario == 'preflight' || scenario == 'loopback' ? 0 : 1);
        expect(runtime.processId, isNull);
        if (runtime.child != null) {
          await runtime.child!.exitCode.timeout(const Duration(seconds: 5));
        }
      } finally {
        await runtime.close();
      }
    }, timeout: const Timeout(Duration(seconds: 15)));
  }

  test('startup failure diagnostic preserves the exact Solo CPU recovery route',
      () async {
    final temp = await Directory.systemTemp.createTemp('resident-stage-test-');
    final fixtureModel = File(p.join(temp.path, 'fixture.gguf'));
    await fixtureModel.writeAsBytes([71, 71, 85, 70]);
    final runtime = _StartupFixture('launch');
    final delegate = _RecordingFallback();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: delegate,
      runtime: runtime,
      executable: () => 'synthetic-private-executable',
      isWindowsHost: () => true,
      isModernWindowsHost: () => true,
      windowsCpuOnly: () => true,
    );
    RuntimeEventLog.instance.clear();
    try {
      final responses = await provider.streamInference(
        request: InferenceRequest(sessionId: 'synthetic-private-session',
          prompt: 'test', modelId: 'qwen2_5_3b_instruct',
          modelPath: fixtureModel.path, maxTokens: 8, temperature: 0),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(runtime.launched, 1);
      expect(delegate.calls, 1);
      expect(responses.last.text, 'CLI');
      expect(responses.last.isError, isFalse);
      final messages = RuntimeEventLog.instance.entries.map((e) => e.message).toList();
      final failure = messages.indexWhere((m) =>
          m.startsWith('[ASSISTANT_RESIDENT_START_FAILURE]'));
      final fallback = messages.indexWhere((m) =>
          m == '[ASSISTANT_LOCAL_CACHE] status=unavailable action=cli_fallback');
      expect(failure, greaterThanOrEqualTo(0));
      expect(fallback, greaterThan(failure));
      expect(messages[failure], contains('stage=executableLaunch kind=process_exception'));
      expect(messages[failure], isNot(contains('synthetic-private')));
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });

  test('shutdown waits for confirmed forced exit and reports unconfirmed exit', () async {
    final exit = Completer<int>();
    final signals = <bool>[];
    final shutdown = ResidentCompletionRuntime.confirmExit(
      exitCode: exit.future, timeout: const Duration(milliseconds: 10),
      terminate: (force) {
        signals.add(force);
        if (force) exit.complete(0);
      },
    );
    await shutdown;
    expect(signals, [false, true]);
    final stuck = Completer<int>();
    final stuckSignals = <bool>[];
    await expectLater(ResidentCompletionRuntime.confirmExit(
      exitCode: stuck.future, terminate: stuckSignals.add,
      timeout: const Duration(milliseconds: 10)),
      throwsA(isA<ResidentRuntimeShutdownPending>()));
    expect(stuckSignals, [false, true]);
    stuck.complete(0);
  });

  test('closing the Windows lifetime lease terminates only its child process', () async {
    final child = await Process.start('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 60']);
    ResidentProcessLease? lease;
    try {
      lease = ResidentProcessLease.attach(child.pid);
      expect(lease, isNotNull);
      lease!.close();
      await child.exitCode.timeout(const Duration(seconds: 5));
    } finally {
      lease?.close();
      child.kill();
    }
  }, skip: !Platform.isWindows);

  test('real resident cache is reused only within one conversation', () async {
    final runtime = ResidentCompletionRuntime();
    final cached = <int>[];
    Future<String> generate(String session, String prompt) => runtime.generate(
      executable: server!, modelPath: model!, sessionId: session, prompt: prompt,
      maxTokens: 8, temperature: 0, topP: 0.9, repeatPenalty: 1.1, threads: 2, batchSize: 128,
      cancellation: CancellationToken(), onPromptUsage: (cache, evaluated) => cached.add(cache),
    ).join();
    try {
      print('Resident cache check: first request');
      await runtime.prepare(executable: server!, modelPath: model!,
          sessionId: 'one', threads: 2, batchSize: 128);
      final preparedProcess = runtime.processId;
      expect(preparedProcess, isNotNull);
      final first = await generate('one', 'Once upon a time');
      expect(runtime.processId, preparedProcess, reason: 'The first real request must reuse the prepared engine.');
      expect(first.trim(), isNotEmpty);
      final firstMetrics = runtime.lastGenerationMetrics;
      expect(firstMetrics, isNotNull);
      expect(firstMetrics!.generatedTokens, greaterThan(0));
      expect(firstMetrics.generatedTokens, lessThanOrEqualTo(8));
      expect(firstMetrics.decodeMilliseconds, greaterThan(0));
      expect(firstMetrics.tokensPerSecond, greaterThan(0));
      expect(cached.first, 0, reason: 'Preparation must not add synthetic conversation tokens.');
      print('Resident cache check: warm request');
      final second = await generate('one', 'Once upon a time$first');
      expect(second.trim(), isNotEmpty);
      expect(runtime.lastGenerationMetrics, isNotNull);
      expect(identical(runtime.lastGenerationMetrics, firstMetrics), isFalse);
      expect(cached[1], greaterThan(0));
      print('Resident cache check: new conversation');
      // Explicitly exercise coalesced shutdown before loading a new model.
      final firstClose = runtime.releaseForAdmission();
      await Future.wait([firstClose, runtime.close()]);
      expect(runtime.processId, isNull);
      await generate('two', 'Once upon a time');
      expect(cached[2], 0, reason: 'A different conversation must not inherit KV state.');
      final cancelled = CancellationToken()..cancel();
      await expectLater(runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'two',
        prompt: 'Once upon a time', maxTokens: 8, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2,
        cancellation: cancelled,
      ).join(), throwsStateError);
      expect(runtime.lastGenerationMetrics, isNull);
      await generate('two', 'Once upon a time');
      expect(runtime.lastGenerationMetrics, isNotNull);
      await expectLater(runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'two',
        prompt: 'Once upon a time', maxTokens: 8, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2, batchSize: 0,
        cancellation: CancellationToken(),
      ).join(), throwsArgumentError);
      expect(runtime.lastGenerationMetrics, isNull);
    } finally { await runtime.close(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));


  test('pinned CPU opt-in keeps weights but proves zero session cache before text', () async {
    final runtime = _IsolationQualificationRuntime();
    final baseline = _IsolationQualificationRuntime();
    final cached = <int>[];
    Future<String> reply(ResidentCompletionRuntime engine, String session,
        String prompt, {bool record = true}) => engine.generate(
      executable: server!, modelPath: model!, sessionId: session, prompt: prompt,
      maxTokens: 8, temperature: 0, topP: 0.9, repeatPenalty: 1.1,
      threads: 2, batchSize: 128, cancellation: CancellationToken(),
      onPromptUsage: (cache, _) { if (record) cached.add(cache); },
    ).join();
    const prefix = 'Once upon a time';
    const privateFirst = '$prefix, the private code is AIVEXUS_SENTINEL_8461.';
    try {
      final reference = await reply(baseline, 'fresh-B', prefix, record: false);
      await baseline.close();
      await runtime.prepare(executable: server!, modelPath: model!,
          sessionId: 'prewarm', threads: 2, batchSize: 128);
      final pid = runtime.processId;
      expect(pid, isNotNull);
      final first = await reply(runtime, 'chat-A', privateFirst);
      expect(first.trim(), isNotEmpty);
      expect(runtime.processId, pid, reason: 'Prewarm must not reload on real chat');
      final warm = await reply(runtime, 'chat-A', '$privateFirst$first');
      expect(warm.trim(), isNotEmpty);
      expect(cached[1], greaterThan(0), reason: 'Same chat retains its own KV');
      final second = await reply(runtime, 'chat-B', prefix);
      expect(runtime.processId, pid, reason: 'Same weights, different chat');
      expect(second.trim(), isNotEmpty);
      expect(cached[2], 0, reason: 'Overlapping prefix from A cannot be inherited');
      expect(second, reference, reason: 'Greedy B output must match an isolated fresh engine');
      expect(second, isNot(contains('AIVEXUS_SENTINEL_8461')));
      await reply(runtime, 'chat-A', privateFirst);
      expect(cached[3], 0, reason: 'Returning to A must not restore a saved prompt');
      expect(runtime.processId, pid);
      expect(runtime.launches, hasLength(1));
      final args = runtime.launches.single;
      expect(args, containsAllInOrder(['--cache-ram', '0', '--no-cache-idle-slots']));
      expect(args, contains('--no-slots'));
      expect(args, isNot(contains('--slot-save-path')));
      expect(args, containsAllInOrder(['--host', '127.0.0.1']));
      expect(args, contains('--api-key'));
    } finally { await baseline.close(); await runtime.close(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 4)));

  for (final proof in <Object?>[null, {'cache': 1}, {'cache': '0'}]) {
    test('CPU reuse fails closed before text when cache proof is missing/invalid: $proof',
        () async {
      final dir = await Directory.systemTemp.createTemp('isolated-cache-proof');
      final model = await File(p.join(dir.path, 'fixture.gguf')).writeAsBytes([71, 71, 85, 70]);
      final runtime = _InvalidCacheProofRuntime(proof);
      final visible = <String>[];
      try {
        await expectLater(runtime.generate(
          executable: 'fixture', modelPath: model.path, sessionId: 'fresh',
          prompt: 'new prompt', maxTokens: 8, temperature: 0, topP: 0.9,
          repeatPenalty: 1.1, threads: 2, cancellation: CancellationToken(),
        ).forEach(visible.add), throwsStateError);
        expect(visible, isEmpty);
        expect(runtime.processId, isNull);
        expect(runtime.requestPayload?['cache_prompt'], isFalse);
        expect(runtime.requestPayload?['return_progress'], isTrue);
      } finally {
        await runtime.close();
        await runtime.fixture?.close(force: true);
        await dir.delete(recursive: true);
      }
    }, timeout: const Timeout(Duration(seconds: 20)));
  }

  test('Solo CPU starts the actual modern resident and never uses the CLI', () async {
    final delegate = _NoCliProvider();
    final runtime = ResidentCompletionRuntime();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: delegate,
      runtime: runtime,
      executable: () => server,
      isWindowsHost: () => true,
      isModernWindowsHost: () => true,
      windowsCpuOnly: () => true,
    );
    try {
      // The tiny fixture is not a chat model. Verify the raw completion even
      // when it uses its full token budget instead of giving a natural EOS.
      final chunks = await provider.streamVerificationInference(
        request: InferenceRequest(
          sessionId: 'solo-cpu-smoke',
          prompt: 'Once upon a time',
          modelId: 'tinyllama',
          modelPath: model,
          maxTokens: 8,
          temperature: 0,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(chunks.any((chunk) => !chunk.isFinal && !chunk.isError &&
          chunk.text.trim().isNotEmpty), isTrue);
      expect(chunks.last.isFinal, isTrue);
      expect(chunks.last.isError, isFalse);
      expect(delegate.isRuntimeVerified(modelPath: model), isTrue);
    } finally {
      await provider.dispose();
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('real Assistant wrapper reports a token cap without CLI fallback', () async {
    final delegate = _NoCliProvider();
    final provider = AssistantResidentLocalRuntimeProvider(delegate: delegate, executable: () => server);
    try {
      final chunks = await provider.streamInference(request: InferenceRequest(
        sessionId: 'wrapper', prompt: 'Once upon a time', modelId: 'tinyllama',
        modelPath: model, maxTokens: 1, temperature: 0,
      ), cancellationToken: CancellationToken()).toList();
      expect(chunks.last.isError, isTrue);
      expect(chunks.last.errorMessage, contains('generation limit'));
      expect(chunks.where((chunk) => chunk.isFinal && !chunk.isError), isEmpty);
      expect(delegate.isRuntimeVerified(modelPath: model), isFalse);
    } finally { await provider.dispose(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));



  test('Assistant still verifies and completes an uncapped answer', () async {
    final delegate = _NoCliProvider();
    final provider = AssistantResidentLocalRuntimeProvider(
        delegate: delegate, runtime: _CompletedRuntime(), executable: () => server);
    try {
      final chunks = await provider.streamInference(request: InferenceRequest(
        sessionId: 'complete', prompt: 'Reply OK', modelId: 'tinyllama',
        modelPath: model, maxTokens: 128, temperature: 0,
      ), cancellationToken: CancellationToken()).toList();
      expect(chunks.last.isFinal, isTrue);
      expect(chunks.last.isError, isFalse);
      expect(chunks.last.text, 'OK');
      expect(delegate.isRuntimeVerified(modelPath: model), isTrue);
    } finally { await provider.dispose(); }
  }, skip: skip);

  test('opted-in token cap preserves the engine for a subsequent request', () async {
    final runtime = ResidentCompletionRuntime();
    try {
      await runtime.prepare(executable: server!, modelPath: model!,
          sessionId: 'limit', threads: 2);
      final process = runtime.processId;
      await expectLater(runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'limit',
        prompt: 'Once upon a time', maxTokens: 1, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2,
        rejectTokenLimit: true, cancellation: CancellationToken(),
      ).join(), throwsA(isA<ResidentGenerationLimitReached>()));
      expect(runtime.processId, process);
      expect(runtime.lastGenerationMetrics, isNull);
      final following = await runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'limit',
        prompt: 'Once upon a time', maxTokens: 8, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2,
        cancellation: CancellationToken(),
      ).join();
      expect(following.trim(), isNotEmpty);
      expect(runtime.processId, process);
    } finally { await runtime.close(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('real resident consumer cancellation drains before next generation', () async {
    final runtime = ResidentCompletionRuntime();
    final token = CancellationToken();
    final stream = runtime.generate(
      executable: server!, modelPath: model!, sessionId: 'consumer-cancel',
      prompt: 'Once upon a time', maxTokens: 1000, temperature: 0,
      topP: 0.9, repeatPenalty: 1.1, threads: 2, cancellation: token,
    );
    final iterator = StreamIterator<String>(stream);
    try {
      expect(await iterator.moveNext(), isTrue);
      expect(runtime.processId, isNotNull);
      await iterator.cancel();
      // No explicit token cancellation: stopping the consumer alone must
      // close the incomplete native generation before admitting another.
      expect(token.isCancelled, isFalse);
      expect(runtime.processId, isNull);
      expect(runtime.lastGenerationMetrics, isNull);
      final following = await runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'consumer-cancel',
        prompt: 'Once upon a time', maxTokens: 8, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2,
        cancellation: CancellationToken(),
      ).join();
      expect(following.trim(), isNotEmpty);
      expect(runtime.lastGenerationMetrics, isNotNull);
    } finally {
      await iterator.cancel();
      await runtime.close();
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('real resident request cancellation closes the active generation', () async {
    final runtime = ResidentCompletionRuntime();
    final token = CancellationToken();
    try {
      final stream = runtime.generate(executable: server!, modelPath: model!, sessionId: 'cancel',
        prompt: 'Once upon a time', maxTokens: 1000, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2, cancellation: token);
      await expectLater(stream.map((value) { token.cancel(); return value; }).toList(), throwsA(anything));
      expect(token.isCancelled, isTrue);
      expect(runtime.lastGenerationMetrics, isNull);
    } finally { await runtime.close(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));
}
