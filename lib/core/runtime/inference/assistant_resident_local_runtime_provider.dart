import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/completion_output.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_reasoning_output.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_windows_gpu_policy.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_prompt_templates.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_inference_model_ids.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_generation_metrics.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_core.dart' show AndroidFfiRuntimeProvider;
import 'package:ai_orchestrator/core/runtime/inference/windows_memory_guard.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_memory_review.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/sampling_metadata.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_llama_runtime.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_vulkan_device.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_cuda_device.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_gpu_probe_cache.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_gpu_device_capacity.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_gguf_block_sizes.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_large_model_admission.dart';

/// Shared warm desktop engine. The Assistant and explicit Workshop facade
/// keep independent prompt/output contracts and cache identities. Unsupported
/// platforms and startup failures retain the canonical guarded CLI route.
final class AssistantResidentLocalRuntimeProvider extends LocalRuntimeProvider {
  AssistantResidentLocalRuntimeProvider({required LocalRuntimeProvider delegate,
      ResidentCompletionRuntime? runtime, String? Function()? executable,
      bool Function()? isWindowsHost, bool Function()? isModernWindowsHost,
      Future<String?> Function(String executable)? gpuDeviceListing,
      bool Function()? cudaQaEnabled, bool Function()? windowsCpuOnly,
      Future<WindowsMemoryChoice> Function(String, WindowsMemoryReview, CancellationToken)? memoryReview})
      : _delegate = delegate, _runtime = runtime ?? ResidentCompletionRuntime(
          windowsResources: Platform.isWindows ? ResourceMonitor.instance : null),
        _executable = executable ?? _bundledServer,
        _cpuExecutable = executable ?? (() => _bundledServer(allowCudaQa: false)),
        _isWindowsHost = isWindowsHost ?? _platformIsWindows,
        _isModernWindowsHost = isModernWindowsHost ?? _platformIsModernWindows,
        _gpuDeviceListing = gpuDeviceListing,
        _cudaQaEnabled = cudaQaEnabled ?? _defaultCudaQaEnabled,
        _windowsCpuOnly = windowsCpuOnly ?? _disabled,
        _memoryReview = memoryReview;

  static bool _disabled() => false;
  static bool _platformIsWindows() => Platform.isWindows;

  // A stale runtime-cuda directory from a Beta must never affect Stable.
  // Only a deliberately compiled Windows CUDA QA build may select it.
  static bool _defaultCudaQaEnabled() => const bool.fromEnvironment(
        'AIVEXUS_WINDOWS_CUDA_QA', defaultValue: false);
  static bool _platformIsModernWindows() => Platform.isWindows &&
      WindowsLlamaRuntime.isModernWindows(Platform.operatingSystemVersion);

  final LocalRuntimeProvider _delegate;
  final ResidentCompletionRuntime _runtime;
  final String? Function() _executable;
  final String? Function() _cpuExecutable;
  final bool Function() _windowsCpuOnly;
  bool get _useWindowsCpuOnly =>
      _isWindowsHost() && _isModernWindowsHost() && _windowsCpuOnly();
  final bool Function() _isWindowsHost;
  final bool Function() _isModernWindowsHost;
  final Future<String?> Function(String executable)? _gpuDeviceListing;
  final bool Function() _cudaQaEnabled;
  final Future<WindowsMemoryChoice> Function(String, WindowsMemoryReview, CancellationToken)? _memoryReview;
  AppLifecycleListener? _lifecycle;
  bool _unavailable = false;
  bool _gpuUnavailable = false;
  bool _cudaUnavailable = false;
  final _gpuDevices = WindowsGpuProbeCache();
  final _cudaDevices = WindowsGpuProbeCache();
  Future<void>? _preparation;
  ({String model, String session, int pid, bool cpuOnly, bool explicitWorkshopGpu,
      WindowsLargeModelAdmission plan})? _largeRoute;

  /// Prepare only the measured Windows GPU route while the app opens.
  /// This does not verify inference or populate the conversation cache.
  Future<void> prepareSelectedModel(AiModel model) {
    return _preparation ??= _prepareSelectedModel(model);
  }

  Future<void> _prepareSelectedModel(AiModel model) async {
    if (!_isWindowsHost() || !_isModernWindowsHost() || _gpuUnavailable || _useWindowsCpuOnly ||
        !AssistantWindowsGpuPolicy.supportsAutomaticPreparation(model.effectiveRuntimeModelId)) return;
    final cpuExecutable = _executable();
    final modelPath = model.localPath;
    if (cpuExecutable == null || modelPath == null || !File(modelPath).existsSync()) return;
    final watch = Stopwatch()..start();
    final modelBytes = await File(modelPath).length();
    // Large files must go through the explicit fresh-memory admission path.
    if (modelBytes > WindowsLargeModelAdmission.protectedFileBytes) return;
    final cudaCandidate = p.join(p.dirname(cpuExecutable), '..', 'runtime-cuda', 'llama-server.exe');
    if (_cudaQaEnabled() && !_cudaUnavailable && File(cudaCandidate).existsSync()) {
      final cudaListing = await _cudaDevices.get(() => _listGpuDevices(cudaCandidate),
          usable: (value) => WindowsCudaDevice.select(value, modelBytes: modelBytes) != null);
      final cudaDevice = WindowsCudaDevice.select(cudaListing ?? '', modelBytes: modelBytes);
      if (cudaDevice != null) {
        try {
          await _runtime.prepare(executable: cudaCandidate, modelPath: modelPath,
              sessionId: 'default', threads: (Platform.numberOfProcessors ~/ 2).clamp(1, 8),
              device: cudaDevice, batchSize: 512, ubatchSize: 256, flashAttention: true);
          RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_PREPARE] backend=cuda status=ready elapsed_ms=${watch.elapsedMilliseconds}');
          return;
        } on WindowsMemoryPressure {
          RuntimeEventLog.instance.emit('[WINDOWS_MEMORY_GUARD] stage=prepare action=stop');
          return;
        } catch (_) {
          _cudaUnavailable = true;
        }
      }
    }
    final candidate = p.join(p.dirname(cpuExecutable), '..', 'runtime-vulkan', 'llama-server.exe');
    if (!File(candidate).existsSync()) return;
    try {
      final listing = await _gpuDevices.get(() => _listGpuDevices(candidate),
          usable: (value) => WindowsVulkanDevice.select(value, modelBytes: File(modelPath).lengthSync()) != null);
      final device = WindowsVulkanDevice.select(listing ?? '', modelBytes: await File(modelPath).length());
      if (device == null) {
        RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_GPU] stage=prepare reason=no_eligible_device_or_headroom');
        return;
      }
      await _runtime.prepare(executable: candidate, modelPath: modelPath,
          sessionId: 'default', threads: (Platform.numberOfProcessors ~/ 2).clamp(1, 8), device: device);
      RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_PREPARE] backend=vulkan status=ready elapsed_ms=${watch.elapsedMilliseconds}');
    } catch (_) {
      RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_PREPARE] status=failed action=normal_request_startup');
    }
  }

  Future<String?> _listGpuDevices(String executable) async {
    final injected = _gpuDeviceListing;
    if (injected != null) return injected(executable);
    Process? probe;
    try {
      probe = await Process.start(executable, ['--list-devices']);
      // llama.cpp builds can emit --list-devices to either stdout or stderr.
      // Drain both pipes concurrently to avoid blocking if either fills up.
      final stdout = probe.stdout.transform(utf8.decoder).join();
      final stderr = probe.stderr.transform(utf8.decoder).join();
      final code = await probe.exitCode.timeout(const Duration(seconds: 15));
      final listing = await stdout;
      final diagnosticListing = await stderr;
      RuntimeEventLog.instance.emit(
        '[ASSISTANT_LOCAL_GPU_PROBE] '
        'backend=${p.basename(p.dirname(executable))} '
        'exit_code=$code stdout_chars=${listing.length} '
        'stderr_chars=${diagnosticListing.length}',
      );
      return code == 0 ? '$listing\n$diagnosticListing' : null;
    } catch (error) {
      RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_GPU_PROBE] error_type=${error.runtimeType}');
      return null;
    } finally {
      probe?.kill();
    }
  }

  static String? _bundledServer({bool allowCudaQa = true}) {
    final appDir = p.dirname(Platform.resolvedExecutable);
    if (Platform.isWindows) {
      return bundledWindowsServerFor(
        appDir,
        modernWindows: WindowsLlamaRuntime.isModernWindows(
          Platform.operatingSystemVersion,
        ),
        cudaQaEnabled: allowCudaQa && _defaultCudaQaEnabled(),
      );
    }
    if (Platform.isMacOS || Platform.isLinux) {
      final file = p.join(appDir, 'llama-server');
      return File(file).existsSync() ? file : null;
    }
    return null;
  }

  /// Resolve the exact locally bundled resident server, without relying on
  /// PATH, the working directory or another locally installed application.
  /// The extra QA-only fallback is needed because the unsigned CUDA owner
  /// release intentionally ships runtime-cuda but not runtime-modern.
  @visibleForTesting
  static String? bundledWindowsServerFor(
    String appDir, {
    required bool modernWindows,
    required bool cudaQaEnabled,
    bool Function(String)? fileExists,
  }) {
    if (!modernWindows) return null;
    final exists = fileExists ?? (String file) => File(file).existsSync();
    final modern = p.join(appDir, 'runtime-modern', 'llama-server.exe');
    if (exists(modern)) return modern;
    if (cudaQaEnabled) {
      final cuda = p.join(appDir, 'runtime-cuda', 'llama-server.exe');
      if (exists(cuda)) return cuda;
    }
    return null;
  }

  /// Only the canonical Android FFI delegate can consume this one-shot permit.
  /// A desktop resident engine or another local provider is not eligible.
  bool get supportsAndroidVulkanExperiment =>
      !_isWindowsHost() && _delegate is AndroidFfiRuntimeProvider;

  @override
  bool supportsModel(AiModel model) => _delegate.supportsModel(model);
  @override
  Future<LocalRuntimeState> validateRuntime({AiModel? selectedModel}) =>
      _delegate.validateRuntime(selectedModel: selectedModel);
  @override
  bool isRuntimeVerified({String? modelPath}) => _delegate.isRuntimeVerified(modelPath: modelPath);
  @override
  void clearRuntimeVerification() => _delegate.clearRuntimeVerification();
  @override
  void markRuntimeVerified(String modelPath) => _delegate.markRuntimeVerified(modelPath);
  @override
  int get activeLifecycleTransitionId => _delegate.activeLifecycleTransitionId;
  @override
  String get lifecycleRuntimeStateName => _delegate.lifecycleRuntimeStateName;

  Future<void> dispose() async {
    _lifecycle?.dispose();
    _lifecycle = null;
    await _runtime.close();
  }

  /// Diagnostic communication check uses the same admitted backend and RAM
  /// guard, but observes raw synthetic output rather than chat answer quality.
  TokenStream streamVerificationInference({required InferenceRequest request,
      required CancellationToken cancellationToken}) =>
      _streamInference(request: request, cancellationToken: cancellationToken, verification: true);

  @override
  TokenStream streamInference({required InferenceRequest request,
      required CancellationToken cancellationToken}) =>
      _streamInference(request: request, cancellationToken: cancellationToken);

  /// Native modern Windows Live is local-only and never retries the legacy CLI.
  TokenStream streamWindowsLiveInference({required InferenceRequest request,
      required CancellationToken cancellationToken}) =>
      _streamInference(request: request, cancellationToken: cancellationToken,
          windowsLiveStrict: true);

  TokenStream _streamInference({required InferenceRequest request,
      required CancellationToken cancellationToken, bool verification = false,
      bool? cpuOnlyOverride, String? workshopRole, bool windowsLiveStrict = false,
      Set<String> failedLiveGpuBackends = const <String>{},
      WorkshopWindowsBackendPreference workshopWindowsBackend =
          WorkshopWindowsBackendPreference.inherit}) async* {
    final experiment = AndroidVulkanExperimentPermit.forToken(cancellationToken);
    if (experiment != null) {
      // The explicit Android trial must never enter a resident desktop probe
      // or fallback route. Forward the same request and token to the same FFI
      // provider; that provider still claims the permit and checks live RAM.
      if (!supportsAndroidVulkanExperiment || verification ||
          workshopRole != null || windowsLiveStrict ||
          !experiment.matches(request.sessionId, request.modelId, request.modelPath) ||
          request.routeDirective != InferenceRouteDirective.localOnly ||
          !request.isOffline || request.allowWebSearchTool ||
          request.allowCloudProviderFailover || cancellationToken.isCancelled) {
        yield InferenceResponse.error(
            'Esperimento Vulkan annullato: percorso locale o autorizzazione non validi.');
        return;
      }
      yield* _delegate.streamInference(
        request: request, cancellationToken: cancellationToken);
      return;
    }
    if (windowsLiveStrict && (!_isWindowsHost() || !_isModernWindowsHost() ||
        _runtime.windowsResources == null)) {
      yield InferenceResponse.error('Live Windows: runtime moderno o misure di memoria non disponibili. Il modello resta selezionato.');
      return;
    }
    // A strict Live startup failure can be specific to the current request
    // or overlay. Exclude that backend only during this bounded fallback
    // chain; do not poison the shared Chat/Workshop/preparation quarantine.
    // Previously established shared unavailability still applies.
    bool cudaUnavailable() => _cudaUnavailable || failedLiveGpuBackends.contains('cuda');
    bool gpuUnavailable() => _gpuUnavailable || failedLiveGpuBackends.contains('vulkan');
    final isWorkshop = workshopRole != null;
    final workshopWindows = isWorkshop && _isWindowsHost() && _isModernWindowsHost();
    final explicitWorkshopGpu = workshopWindows &&
        workshopWindowsBackend == WorkshopWindowsBackendPreference.allowGpu;
    // Keep the historical shared preference unless a Workshop-only choice
    // was explicitly made. Neither path changes the Assistant preference.
    final cpuOnly = cpuOnlyOverride ??
        (workshopWindows ? workshopWindowsBackend.cpuOnlyOverride : null) ??
        _useWindowsCpuOnly;
    if (workshopWindows) {
      RuntimeEventLog.instance.emit(
        '[WINDOWS_BACKEND_POLICY] scope=workshop requested=${workshopWindowsBackend.name} '
        'cpu_only=$cpuOnly',
      );
    }
    // The per-turn request session stays unchanged for diagnostics and raw
    // CLI fallback. Only native Windows Live may reuse an opaque overlay
    // process key; Workshop, verification and ordinary Chat keep their
    // existing session identities.
    final liveKey = !isWorkshop && !verification && _isWindowsHost() &&
            request.isOffline &&
            request.routeDirective != InferenceRouteDirective.cloudOnly &&
            request.sessionId.startsWith('voice_loop_')
        ? request.liveResidentSessionKey
        : null;
    bool liveScopeRevoked() => liveKey != null &&
        !liveKey.isValidFor(request.modelId, request.modelPath);
    InferenceResponse cancelledLiveScope() => InferenceResponse.error(
        'Live session no longer active.', state: InferenceTerminalState.cancelled);
    // Expired requests never revive the prior process identity or reroute.
    if (liveScopeRevoked()) {
      yield cancelledLiveScope();
      return;
    }
    final nativeSessionId = isWorkshop
        ? 'workshop-native:$workshopRole:${request.sessionId}'
        : liveKey?.nativeSessionId ?? request.sessionId;
    // Scope presentation telemetry to this attempt. A recursive fallback
    // obtains a newer id, so the outer finally cannot overwrite it.
    final metrics = Platform.isWindows ? WindowsGenerationMetrics.instance : null;
    final metricId = metrics?.begin();
    if (metrics != null && metricId == null) {
      yield InferenceResponse.error('Local inference is already running.');
      return;
    }
    try {
    // Use the ordinary resident CUDA/Vulkan/CPU route also for Qwen 2.5 3B.
    // Existing guarded CLI recovery remains available on actual failures.
    final candidateCpu = windowsLiveStrict ? _cpuExecutable() : null;
    // The CUDA-only QA bundle may provide a discovery anchor but is never a
    // CPU Modern executable. Keep the two identities separate.
    final strictCpu = candidateCpu != null &&
        p.basename(p.dirname(candidateCpu)).toLowerCase() == 'runtime-modern' &&
        p.basename(candidateCpu).toLowerCase() == 'llama-server.exe'
        ? candidateCpu : null;
    final strictCpuAvailable = strictCpu != null && (cpuOnly || !_unavailable);
    String? strictAnchor;
    if (windowsLiveStrict) {
      strictAnchor = cpuOnly ? strictCpu : (_executable() ?? strictCpu);
      // Allow the exact bundled Vulkan server to be discovered when it is
      // the only resident component installed; no PATH or external runtime.
      if (!cpuOnly && strictAnchor == null && Platform.isWindows) {
        final vulkan = p.join(p.dirname(Platform.resolvedExecutable),
            'runtime-vulkan', 'llama-server.exe');
        if (File(vulkan).existsSync()) strictAnchor = vulkan;
      }
    }
    final executable = windowsLiveStrict ? strictAnchor :
        (cpuOnly ? _cpuExecutable() : (_unavailable ? null : _executable()));
    var explicitWorkshopLarge = false;
    if (explicitWorkshopGpu) {
      // Classify before the legacy CLI handoff. Missing model metadata or
      // runtime resources cannot silently turn a protected request into an
      // unbudgeted CPU/99-layer launch.
      final path = request.modelPath;
      try {
        if (path == null) throw StateError('Missing model path');
        explicitWorkshopLarge =
            await File(path).length() > WindowsLargeModelAdmission.protectedFileBytes;
      } on Object {
        RuntimeEventLog.instance.emit(
            '[WINDOWS_MODEL_ADMISSION] result=warning reason=workshop_model_size_unknown action=defer_load');
        yield InferenceResponse.error('Dimensione del modello del Cantiere non verificabile. Il modello resta selezionato.');
        return;
      }
      if (explicitWorkshopLarge &&
          (executable == null || _runtime.windowsResources == null)) {
        RuntimeEventLog.instance.emit(
            '[WINDOWS_MODEL_ADMISSION] result=warning reason=workshop_resident_or_resources_unavailable action=defer_load');
        yield InferenceResponse.error(
            'Runtime o misure di memoria del Cantiere non disponibili. '
            'Il modello resta selezionato; nessun avvio alternativo.');
        return;
      }
    }
    if (executable == null) {
      if (windowsLiveStrict) {
        yield InferenceResponse.error('Live Windows: nessun motore locale moderno disponibile. Verifica CUDA/Vulkan o CPU Modern; il modello resta selezionato.');
        return;
      }
      if (metricId != null) metrics?.selectRoute(metricId, 'process_cli');
      RuntimeEventLog.instance.emit(
        '[ASSISTANT_LOCAL_ROUTE] backend=process_cli reason=resident_server_missing_or_unavailable',
      );
      await for (final response in _delegate.streamInference(
          request: request, cancellationToken: cancellationToken)) {
        if (metricId != null) {
          if (!response.isFinal && !response.isError && response.text.isNotEmpty) {
            metrics?.firstText(metricId);
          }
          if (response.isFinal) {
            metrics?.finish(metricId, success: !response.isError &&
                response.terminalState == InferenceTerminalState.success);
          }
        }
        yield response;
      }
      return;
    }
    final preparing = _preparation;
    if (preparing != null) {
      final cancelled = Completer<void>();
      cancellationToken.onCancel(() {
        if (!cancelled.isCompleted) cancelled.complete();
      });
      await Future.any<void>([preparing, cancelled.future]);
    }
    if (cancellationToken.isCancelled) {
      yield InferenceResponse.error('Inference cancelled.', state: InferenceTerminalState.cancelled);
      return;
    }
    _lifecycle ??= AppLifecycleListener(
      onDetach: () => unawaited(_runtime.close()),
      onExitRequested: () async {
        await _runtime.close();
        return AppExitResponse.exit;
      },
    );
    final model = request.modelPath;
    if (model == null || request.modelId == null || request.maxTokens <= 0) {
      yield InferenceResponse.error('Missing model or invalid generation limit.');
      return;
    }
    final file = File(model);
    final bytes = await file.open();
    try {
      if ((await bytes.read(4)).join(',') != '71,71,85,70') {
        yield InferenceResponse.error('Invalid GGUF model.');
        return;
      }
    } finally { await bytes.close(); }
    String? gpuExecutable;
    String? gpuDevice;
    String? gpuBackend;
    int? gpuLayers;
    final measuredFileBytes = await file.length();
    if (explicitWorkshopGpu &&
        measuredFileBytes > WindowsLargeModelAdmission.protectedFileBytes &&
        _runtime.windowsResources == null) {
      RuntimeEventLog.instance.emit(
          '[WINDOWS_MODEL_ADMISSION] result=warning reason=workshop_resident_or_resources_unavailable action=defer_load');
      yield InferenceResponse.error(
          'Misure di memoria del Cantiere non disponibili. Il modello resta selezionato.');
      return;
    }
    if (liveScopeRevoked()) {
      yield cancelledLiveScope();
      return;
    }
    final largeAdmission = _isWindowsHost() && _isModernWindowsHost() &&
        _runtime.windowsResources != null &&
        measuredFileBytes > WindowsLargeModelAdmission.protectedFileBytes;
    WindowsLargeModelAdmission? largePlan;
    var confirmedReducedReserve = false;
    var reducedSettings = false;
    bool? explicitWorkshopCommitAvailable;
    if (largeAdmission) {
      final previous = _largeRoute;
      // A same-PID observation is not an atomic guarantee that the server
      // survives until generate() reaches its actual startup boundary.
      // Explicit Workshop GPU protected requests always re-admit cold.
      if (!explicitWorkshopGpu && previous != null &&
          previous.pid == _runtime.processId &&
          previous.model == model && previous.session == nativeSessionId &&
          previous.cpuOnly == cpuOnly &&
          previous.explicitWorkshopGpu == explicitWorkshopGpu) {
        largePlan = previous.plan;
      } else {
        _largeRoute = null;
        try {
          await _runtime.releaseForAdmission();
        } on ResidentRuntimeBusy {
          yield InferenceResponse.error('Local inference is already running.');
          return;
        } on ResidentRuntimeShutdownPending {
          yield InferenceResponse.error('Previous local engine has not exited. Retry after shutdown completes.');
          return;
        }
        final modelBytes = await file.length();
        final layoutResult = await WindowsGgufBlockSizes.readDetailed(model);
        final layout = layoutResult.layout;
        final measuredBlocks = layout?.modelBytes == modelBytes ? layout?.blockBytes : null;
        RuntimeEventLog.instance.emit(
          '[WINDOWS_MODEL_LAYOUT] model_id=${request.modelId} model_bytes=$modelBytes '
          'reason=${layoutResult.reason} '
          'layout_verified=${measuredBlocks != null} '
          'blocks=${measuredBlocks?.length ?? -1} '
          'block_bytes=${measuredBlocks?.fold<int>(0, (a, b) => a + b) ?? -1}');
        Future<({WindowsLargeModelAdmission? normal, WindowsLargeModelAdmission? relaxed,
            int? ram, int? vram, int? commit})> assess() async {
          WindowsLargeModelAdmission? normal;
          WindowsLargeModelAdmission? relaxed;
          int? availableVram;
          final readings = <String, List<WindowsGpuDeviceCapacity>>{};
          for (final backend in cpuOnly ? const <String>[] : const ['cuda', 'vulkan']) {
            if (cancellationToken.isCancelled) break;
            if (backend == 'cuda' && (!_cudaQaEnabled() || cudaUnavailable())) continue;
            if (backend == 'vulkan' && gpuUnavailable()) continue;
            final candidate = p.join(p.dirname(executable), '..', 'runtime-$backend', 'llama-server.exe');
            if (!File(candidate).existsSync()) continue;
            final listing = await _listGpuDevices(candidate);
            final devices = WindowsGpuDeviceCapacity.parse(listing ?? '', cuda: backend == 'cuda');
            readings[backend] = devices;
            RuntimeEventLog.instance.emit('[WINDOWS_GPU_CAPACITY] backend=$backend parsed_devices=${devices.length} nvidia_devices=${devices.where((d) => d.isNvidia).length}');
            for (final device in devices.where((d) => d.isNvidia)) {
              RuntimeEventLog.instance.emit('[WINDOWS_GPU_CAPACITY] backend=$backend device=${device.device} total_mib=${device.totalMiB} free_mib=${device.freeMiB}');
            }
            for (final device in devices.where((d) => d.isNvidia)) {
              if (availableVram == null || device.freeBytes > availableVram) {
                availableVram = device.freeBytes;
              }
            }
          }
          // Evaluate all candidates against the same final RAM reading.
          final ram = (explicitWorkshopGpu || windowsLiveStrict)
              ? await _runtime.windowsResources!.sampleAfterPending()
              : await _runtime.windowsResources!.sample();
          final availableRam = ram?.windowsSample == true ? ram?.availableBytes : null;
          // An explicit Workshop GPU permission is not permission to load
          // a large model with unknown/exhausted Windows commit headroom.
          // Inherited/legacy behavior and small models remain unchanged.
          final commit = ram?.windowsSample == true ? ram?.windowsCommitAvailableBytes : null;
          final commitKnown = (!explicitWorkshopGpu && !windowsLiveStrict) ||
              (commit != null && commit > 0);
          final gpuEvidenceKnown = !explicitWorkshopGpu ||
              (availableVram != null && measuredBlocks != null);
          if (!cancellationToken.isCancelled && ram?.critical == false &&
              availableRam != null && commitKnown && gpuEvidenceKnown) {
            for (final entry in readings.entries) {
              normal ??= WindowsLargeModelAdmission.gpu(
                backend: entry.key, devices: entry.value, modelBytes: modelBytes,
                blockBytes: measuredBlocks, freeRamBytes: availableRam,
              );
              relaxed ??= WindowsLargeModelAdmission.gpu(
                backend: entry.key, devices: entry.value, modelBytes: modelBytes,
                blockBytes: measuredBlocks, freeRamBytes: availableRam, reduced: true,
              );
            }
            if ((!windowsLiveStrict || (strictCpuAvailable && commit != null &&
                  WindowsLargeModelAdmission.cpuFits(modelBytes, commit))) &&
                WindowsLargeModelAdmission.cpuFits(modelBytes, availableRam)) {
              normal ??= const WindowsLargeModelAdmission('resident_cpu', null, 0);
            }
            if (!windowsLiveStrict &&
                WindowsLargeModelAdmission.cpuFits(modelBytes, availableRam, reduced: true)) {
              relaxed ??= const WindowsLargeModelAdmission('resident_cpu', null, 0);
            }
          }
          RuntimeEventLog.instance.emit(
            '[WINDOWS_MODEL_BUDGET] model_bytes=$modelBytes '
            'ram_bytes=${availableRam ?? -1} vram_bytes=${availableVram ?? -1} '
            'commit_bytes=${commit ?? -1} cpu_only=$cpuOnly '
            'ram_critical=${ram?.critical} layout_verified=${measuredBlocks != null} '
            'normal_backend=${normal?.backend ?? 'none'} normal_layers=${normal?.layers ?? -1} '
            'reduced_backend=${relaxed?.backend ?? 'none'} reduced_layers=${relaxed?.layers ?? -1}');
          return (normal: normal, relaxed: relaxed, ram: availableRam,
              vram: availableVram, commit: commit);
        }

        final initial = await assess();
        explicitWorkshopCommitAvailable = initial.commit != null && initial.commit! > 0;
        largePlan = initial.normal;
        if (largePlan == null && !cancellationToken.isCancelled && _memoryReview != null && !verification && !isWorkshop) {
          final choice = await _memoryReview!(request.sessionId,
              WindowsMemoryReview(modelBytes: modelBytes,
                availableRamBytes: initial.ram, availableVramBytes: initial.vram,
                canAttempt: initial.relaxed != null,
                layoutVerified: measuredBlocks != null),
              cancellationToken);
          if (!cancellationToken.isCancelled && choice != WindowsMemoryChoice.cancel) {
            // Confirmation is request-scoped. Re-measure after the dialog,
            // never authorize a load from the pre-dialog memory snapshot.
            final refreshed = await assess();
            largePlan = refreshed.normal;
            final allowRelaxed = initial.relaxed != null &&
                (choice == WindowsMemoryChoice.tryAnyway || choice == WindowsMemoryChoice.reduced);
            if (largePlan == null && allowRelaxed) {
              largePlan = refreshed.relaxed;
              confirmedReducedReserve = largePlan != null;
            }
            reducedSettings = largePlan != null && choice == WindowsMemoryChoice.reduced;
            RuntimeEventLog.instance.emit('[WINDOWS_MODEL_ADMISSION] user_choice=${choice.name} reduced_reserve=$confirmedReducedReserve reduced_settings=$reducedSettings');
          } else {
            RuntimeEventLog.instance.emit(
              '[WINDOWS_MODEL_ADMISSION] result=cancelled choice=${choice.name} '
              'request_cancelled=${cancellationToken.isCancelled} can_attempt=${initial.relaxed != null}');
            yield InferenceResponse.error('Caricamento annullato. Il modello resta selezionato.',
                state: InferenceTerminalState.cancelled);
            return;
          }
        }
      }
      if (cancellationToken.isCancelled) {
        yield InferenceResponse.error('Inference cancelled.', state: InferenceTerminalState.cancelled);
        return;
      }
      final plan = largePlan;
      if (plan == null) {
        final reason = workshopWindows && cpuOnly
            ? 'workshop_cpu_only_insufficient_or_unknown_ram'
            : explicitWorkshopGpu && explicitWorkshopCommitAvailable != true
                ? 'workshop_commit_unknown_or_exhausted'
                : 'insufficient_or_unknown_memory';
        RuntimeEventLog.instance.emit(
            '[WINDOWS_MODEL_ADMISSION] result=warning reason=$reason action=defer_load');
        final warning = workshopWindows && cpuOnly
            ? 'Avviso: Cantiere in modalità Solo CPU; RAM insufficiente o non verificabile. '
                'Il modello resta selezionato. Libera RAM, scegli un modello più leggero '
                'o consenti esplicitamente la GPU locale nei Modelli AI del Cantiere.'
            : explicitWorkshopGpu && explicitWorkshopCommitAvailable != true
                ? 'Avviso: memoria virtuale Windows (commit) esaurita o non verificabile. '
                    'Il modello resta selezionato. Libera memoria e riprova.'
                : 'Avviso: RAM/VRAM disponibile insufficiente o non verificabile. '
                    'Il modello resta selezionato. Libera memoria e riprova.';
        // A temporary resource warning is not an incompatible model or a
        // request to switch automatically to another model/backend.
        yield InferenceResponse.notice(warning);
        yield InferenceResponse.error(warning);
        return;
      }
      if (plan.device != null) {
        gpuBackend = plan.backend;
        gpuDevice = plan.device;
        gpuLayers = plan.layers;
        gpuExecutable = p.join(p.dirname(executable), '..', 'runtime-${plan.backend}', 'llama-server.exe');
      }
      RuntimeEventLog.instance.emit('[WINDOWS_MODEL_ADMISSION] result=allowed backend=${plan.backend} requested_gpu_layers=${plan.layers}');
    } else if (!cpuOnly && _isWindowsHost() && _cudaQaEnabled() && !cudaUnavailable() &&
        _isModernWindowsHost() &&
        AssistantWindowsGpuPolicy.supports(request.modelId!)) {
      final candidate = p.join(p.dirname(executable), '..', 'runtime-cuda', 'llama-server.exe');
      if (File(candidate).existsSync()) {
        final listing = await _cudaDevices.get(() => _listGpuDevices(candidate),
            usable: (value) => WindowsCudaDevice.select(value, modelBytes: file.lengthSync()) != null);
        if (cancellationToken.isCancelled) {
          yield InferenceResponse.error('Inference cancelled.', state: InferenceTerminalState.cancelled);
          return;
        }
        gpuDevice = WindowsCudaDevice.select(listing ?? '', modelBytes: await file.length());
        if (gpuDevice != null) {
          gpuExecutable = candidate;
          gpuBackend = 'cuda';
        } else {
          RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_GPU] backend=cuda stage=request reason=no_eligible_device_or_headroom retry_after_s=30');
        }
      }
    }
    if (!cpuOnly && !largeAdmission && gpuDevice == null && _isWindowsHost() && !gpuUnavailable() &&
        _isModernWindowsHost() &&
        AssistantWindowsGpuPolicy.supports(request.modelId!)) {
      final candidate = p.join(p.dirname(executable), '..', 'runtime-vulkan', 'llama-server.exe');
      if (File(candidate).existsSync()) {
        final listing = await _gpuDevices.get(() => _listGpuDevices(candidate),
            usable: (value) => WindowsVulkanDevice.select(value, modelBytes: file.lengthSync()) != null);
        if (cancellationToken.isCancelled) {
          yield InferenceResponse.error('Inference cancelled.', state: InferenceTerminalState.cancelled);
          return;
        }
        gpuDevice = WindowsVulkanDevice.select(listing ?? '', modelBytes: await file.length());
        if (gpuDevice != null) {
          gpuExecutable = candidate;
          gpuBackend = 'vulkan';
        } else {
          RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_GPU] backend=vulkan stage=request reason=no_eligible_device_or_headroom retry_after_s=30');
        }
      }
    }
    if (windowsLiveStrict && gpuExecutable == null && !strictCpuAvailable) {
      yield InferenceResponse.error('Live Windows: GPU non idonea o non disponibile e CPU Modern non disponibile. Il modello resta selezionato; nessun avvio CLI alternativo.');
      return;
    }
    final selectedExecutable = gpuExecutable ?? (windowsLiveStrict ? strictCpu! : executable);
    final prompt = LocalPromptTemplates.compose(modelId: request.modelId!,
        prompt: request.prompt, systemPrompt: request.systemPrompt, context: request.context,
        preserveHistoryPrefix: !isWorkshop && Platform.isWindows,
        assistantModelCompatibility: !isWorkshop && Platform.isWindows);
    final metadata = SamplingMetadata.fromPrompt(prompt);
    final text = StringBuffer();
    var chunks = 0;
    try {
      RuntimeEventLog.instance.emit(
        '[ASSISTANT_LOCAL_ROUTE] backend=${gpuBackend ?? 'resident_cpu'} '
        'engine=${p.basename(p.dirname(selectedExecutable))} '
        'device=${gpuDevice ?? 'none'} requested_gpu_layers=${gpuLayers ?? (gpuDevice == null ? 0 : 99)} '
        'scope=${windowsLiveStrict ? 'live' : (isWorkshop ? 'workshop' : 'assistant')}',
      );
      if (metricId != null) metrics?.selectRoute(metricId, gpuBackend ?? 'resident_cpu');
      // Admission/probing may have awaited while the overlay was closed,
      // interrupted or changed models. Never dispatch a revoked identity.
      if (liveScopeRevoked()) {
        yield cancelledLiveScope();
        return;
      }
      final output = _runtime.generate(executable: selectedExecutable, modelPath: model,
        sessionId: nativeSessionId, prompt: metadata.stripFrom(prompt),
        maxTokens: request.maxTokens, temperature: metadata.temperature ?? request.temperature,
        topP: metadata.topP ?? request.topP,
        repeatPenalty: metadata.repeatPenalty ?? request.repeatPenalty,
        threads: (Platform.numberOfProcessors ~/ 2).clamp(1, 8), cancellation: cancellationToken,
        device: gpuDevice,
        gpuLayers: cpuOnly ? 0 : gpuLayers,
        requireFreshCpuAdmission: windowsLiveStrict && gpuExecutable == null,
        rejectTokenLimit: Platform.isWindows && !verification,
        batchSize: reducedSettings ? 128 : gpuBackend == 'cuda'
            ? 512
            : (gpuDevice == null && Platform.isWindows &&
                    LocalInferenceModelIds.resolveTemplate(request.modelId!) ==
                        LocalInferenceModelIds.templateNemotron
                ? 128
                : null),
        ubatchSize: reducedSettings ? 64 : gpuBackend == 'cuda' ? 256 : null,
        flashAttention: gpuBackend == 'cuda',
        onPromptUsage: (cached, evaluated) => RuntimeEventLog.instance.emit(
          '[ASSISTANT_LOCAL_CACHE] cached_tokens=$cached evaluated_tokens=$evaluated'),
      );
      final Stream<String> answer;
      if (verification || isWorkshop) {
        // Like the Workshop CLI, preserve the complete structured payload.
        // Assistant-only reasoning removal must not rewrite JSON or code.
        answer = output;
      } else if (Platform.isWindows &&
          LocalPromptTemplates.usesDeepSeekR1AssistantOutput(request.modelId!)) {
        answer = AssistantReasoningOutput.answerAfterInitialReasoning(output);
      } else if (_isWindowsHost() &&
          LocalInferenceModelIds.resolveTemplate(request.modelId!) ==
              LocalInferenceModelIds.templateQwen &&
          !AssistantReasoningOutput.requestsLiteralThinkTags(request.prompt)) {
        answer = AssistantReasoningOutput.answerAfterOptionalInitialReasoning(output);
      } else {
        answer = output;
      }
      await for (final chunk in CompletionOutput.visible(answer)) {
        if (liveScopeRevoked()) {
          yield cancelledLiveScope();
          return;
        }
        if (chunk.isEmpty) continue;
        if (chunks == 0 && metricId != null) metrics?.firstText(metricId);
        text.write(chunk);
        chunks++;
        yield InferenceResponse.token(text: chunk, model: request.modelId);
      }
      if (liveScopeRevoked()) {
        yield cancelledLiveScope();
        return;
      }
      if (cancellationToken.isCancelled) throw StateError('Inference cancelled.');
      if (text.toString().trim().isEmpty) throw StateError('No generated text.');
      markRuntimeVerified(model);
      final pid = _runtime.processId;
      if (largePlan != null && pid != null && !explicitWorkshopGpu &&
          !confirmedReducedReserve && !reducedSettings && !verification) {
        _largeRoute = (model: model, session: nativeSessionId, pid: pid,
            cpuOnly: cpuOnly, explicitWorkshopGpu: explicitWorkshopGpu, plan: largePlan);
      } else if (confirmedReducedReserve || reducedSettings || verification) {
        _largeRoute = null;
        await _runtime.close();
      }
      if (liveScopeRevoked()) {
        yield cancelledLiveScope();
        return;
      }
      if (metricId != null) metrics?.finish(metricId, success: true, stats: _runtime.lastGenerationMetrics);
      yield InferenceResponse.finalChunk(text: text.toString(),
          tokensGenerated: (text.length / 4).ceil(), model: request.modelId);
    } catch (error) {
      if (liveScopeRevoked()) {
        yield cancelledLiveScope();
        return;
      }
      clearRuntimeVerification();
      if (error is ResidentRuntimeShutdownPending) {
        RuntimeEventLog.instance.emit('[ASSISTANT_RESIDENT_CLOSE] status=pending action=stop_no_fallback');
        yield InferenceResponse.error('Previous local engine has not exited. Retry after shutdown completes.');
      } else if (error is WindowsMemoryPressure) {
        RuntimeEventLog.instance.emit('[WINDOWS_MEMORY_GUARD] stage=generation action=stop_no_fallback');
        yield InferenceResponse.error(error.toString());
      } else if (cancellationToken.isCancelled) {
        yield InferenceResponse.error('Inference cancelled.', state: InferenceTerminalState.cancelled);
      } else if (error is ResidentRuntimeBusy) {
        yield InferenceResponse.error('Local inference is already running.');
      } else if (error is ResidentGenerationLimitReached) {
        // A token cap is not an unavailable model or GPU. Preserve the backend.
        yield InferenceResponse.error('The response reached its generation limit before completion.');
      } else if (error is AssistantReasoningIncomplete) {
        // A reasoning budget/format failure is not an unavailable GPU/model.
        // Do not silently retry another backend or rank thoughts as an answer.
        yield InferenceResponse.error('The response ended before a final answer. The reasoning budget may be insufficient.');
      } else if (largeAdmission) {
        _largeRoute = null;
        RuntimeEventLog.instance.emit('[WINDOWS_MODEL_ADMISSION] result=failed action=stop_no_unsafe_fallback');
        yield InferenceResponse.error('Large model inference failed. No unbudgeted fallback was attempted.');
      } else if (chunks == 0) {
        if (gpuExecutable != null) {
          final failedBackend = gpuBackend == 'cuda' ? 'cuda' : 'vulkan';
          if (!windowsLiveStrict) {
            if (failedBackend == 'cuda') {
              _cudaUnavailable = true;
            } else {
              _gpuUnavailable = true;
            }
          }
          RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_GPU] backend=$failedBackend status=unavailable action=resident_fallback scope=${windowsLiveStrict ? 'live_request' : 'shared'}');
          if (metricId != null) metrics?.finish(metricId, success: false);
          yield* _streamInference(request: request, cancellationToken: cancellationToken,
              verification: verification, cpuOnlyOverride: cpuOnly, workshopRole: workshopRole,
              workshopWindowsBackend: workshopWindowsBackend,
              windowsLiveStrict: windowsLiveStrict,
              failedLiveGpuBackends: windowsLiveStrict
                  ? {...failedLiveGpuBackends, failedBackend}
                  : const <String>{});
          return;
        }
        if (windowsLiveStrict) {
          yield InferenceResponse.error('Live Windows: avvio CPU Modern non riuscito. Il modello resta selezionato; nessun avvio CLI alternativo.');
          return;
        }
        if (!cpuOnly) _unavailable = true;
        if (metricId != null) metrics?.selectRoute(metricId, 'process_cli');
        RuntimeEventLog.instance.emit('[ASSISTANT_LOCAL_CACHE] status=unavailable action=cli_fallback');
        await for (final response in _delegate.streamInference(
          request: request, cancellationToken: cancellationToken)) {
        if (metricId != null) {
          if (!response.isFinal && !response.isError && response.text.isNotEmpty) {
            metrics?.firstText(metricId);
          }
          if (response.isFinal) {
            metrics?.finish(metricId, success: !response.isError &&
                response.terminalState == InferenceTerminalState.success);
          }
        }
        yield response;
      }
      } else {
        yield InferenceResponse.error('Local inference interrupted before completion.');
      }
    }
    } finally {
      if (metricId != null) metrics?.finish(metricId, success: false);
    }
  }
}


/// Explicit Workshop role facade over the same admitted desktop resident.
/// It owns no model, process, web/tool policy or Assistant conversation state.
/// The native session namespace includes the role and original request session,
/// so the single resident slot cannot be reused by an unrelated chat or role.
final class WorkshopResidentLocalRuntimeProvider extends LocalRuntimeProvider {
  WorkshopResidentLocalRuntimeProvider({
    required AssistantResidentLocalRuntimeProvider resident,
    required String role,
    WorkshopWindowsBackendPreference Function()? windowsBackendPreference,
  }) : _resident = resident, _role = role,
       _windowsBackendPreference = windowsBackendPreference;

  final AssistantResidentLocalRuntimeProvider _resident;
  final String _role;
  final WorkshopWindowsBackendPreference Function()? _windowsBackendPreference;

  @override
  bool supportsModel(AiModel model) => _resident.supportsModel(model);
  @override
  Future<LocalRuntimeState> validateRuntime({AiModel? selectedModel}) =>
      _resident.validateRuntime(selectedModel: selectedModel);
  @override
  bool isRuntimeVerified({String? modelPath}) =>
      _resident.isRuntimeVerified(modelPath: modelPath);
  @override
  int get activeLifecycleTransitionId => _resident.activeLifecycleTransitionId;
  @override
  String get lifecycleRuntimeStateName => _resident.lifecycleRuntimeStateName;

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) => _resident._streamInference(
    request: request,
    cancellationToken: cancellationToken,
    workshopRole: _role,
    workshopWindowsBackend: _windowsBackendPreference?.call() ??
        WorkshopWindowsBackendPreference.inherit,
  );
}
