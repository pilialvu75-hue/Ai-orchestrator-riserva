import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const workerPath =
      'lib/core/runtime/inference/ffi/native_session_worker.dart';
  const sessionSubsystemPath =
      'lib/core/runtime/inference/android/sessions/'
      'android_ffi_runtime_provider_native_session_subsystem.part.dart';
  const startupPath =
      'lib/core/runtime/inference/android/streaming/'
      'android_ffi_runtime_provider_generation_startup.part.dart';
  const verificationPath =
      'lib/core/runtime/inference/android/streaming/'
      'android_ffi_runtime_provider_stream_verification.part.dart';
  const warmupPath =
      'lib/core/runtime/inference/android/warmup/'
      'android_ffi_runtime_provider_warmup_subsystem.part.dart';
  const runtimeCorePath = 'lib/core/runtime/inference/runtime_core.dart';

  String readSource(String path) {
    final file = File(path);
    expect(file.existsSync(), isTrue, reason: '$path must exist');
    return file.readAsStringSync();
  }

  group('native session off-UI contract', () {
    test('GGUF session creation runs inside a worker isolate', () {
      final source = readSource(workerPath);

      expect(source, contains('Future<int> createNativeSessionOffUi('));
      expect(source, contains('return Isolate.run(() {'));
      expect(source, contains("'llb_create_session_ex'"));
      expect(
        source,
        isNot(contains('.timeout(')),
        reason: 'A Dart timeout cannot interrupt synchronous llb_create_session.',
      );
    });

    test('native session subsystem awaits worker creation for GPU and CPU', () {
      final source = readSource(sessionSubsystemPath);

      expect(source, contains('Future<int> ensureNativeSession('));
      expect(
        RegExp(r'createNativeSessionOffUi\(')
            .allMatches(source)
            .length,
        2,
        reason: 'GPU creation and CPU fallback must both stay off the caller isolate',
      );
      final admission = source.indexOf('int created = await AndroidVulkanMemoryAdmission.admitCold(');
      final guardedWorker = source.indexOf('return createNativeSessionOffUi(', admission);
      final cpuWorker = source.indexOf('created = await createNativeSessionOffUi(', guardedWorker);
      expect(admission, greaterThanOrEqualTo(0));
      expect(guardedWorker, greaterThan(admission),
          reason: 'Cold admission must await the off-UI creation callback.');
      expect(cpuWorker, greaterThan(guardedWorker));
      expect(source.substring(admission, guardedWorker), contains('create: () {'));
      expect(
        source,
        isNot(contains('bindings.createSession(modelPath')),
      );
    });

    test('adaptive partial creation is selected inside the same production gate', () {
      final source = readSource(sessionSubsystemPath);
      final read = source.indexOf('WindowsGgufBlockSizes.readDetailed(before.canonicalPath)');
      final resample = source.indexOf('admissionSample = await resources.sampleAfterPending()', read);
      final gate = source.indexOf('int created = await AndroidVulkanMemoryAdmission.admitCold(', resample);
      final select = source.indexOf('selectPartial: (plan)', gate);
      final create = source.indexOf('return createNativeSessionOffUi(', select);
      final failed = source.indexOf('if (adaptivePartial && created <= 0)', create);
      final fallback = source.indexOf('if (created <= 0 && desiredGpuLayers > 0', failed);
      expect(read, greaterThanOrEqualTo(0));
      expect(resample, greaterThan(read));
      expect(gate, greaterThan(resample));
      expect(select, greaterThan(gate));
      expect(create, greaterThan(select));
      expect(failed, greaterThan(create));
      expect(fallback, greaterThan(failed));
      expect(source.substring(create, failed), contains('nGpuLayers: selectedGpuLayers'));
      expect(source.substring(create, failed), contains('requireVulkan: experiment != null || adaptivePartial'));
      expect(source.substring(failed, fallback), contains("AndroidVulkanMemoryRefusal('partial_create_failed'"));
      final startup = readSource(startupPath);
      expect(startup, contains('ordinaryProductionRequest: !isForensicSelfTest && !_inVerificationScope'));
      expect(source, contains('final allowAdaptive = AndroidVulkanAdaptiveScope.allows('));
      expect(source, contains("'adaptive_geometry_scope_change'"));
      expect(source, contains('_adaptiveSessions[created] = adaptiveIdentity'));
      expect(source, contains("'adaptive_model_identity_changed_during_load'"));
      expect(source, contains('_adaptiveSessions.remove(sessionId)'));
      expect(source, contains('before.matches(after)'));
      expect(source, contains("AndroidVulkanMemoryRefusal('partial_runtime_failed'"));
      expect(startup, contains('flowState.protectVulkanResident = AndroidVulkanMemoryAdmission.applies('));
      expect(startup, contains("bindings.sessionMetrics(nativeSessionId)['gpu_layers'] != 0"));
    });

    test('adaptive startup handshake uses exact handle and typed memory-admission boundary', () {
      final startup = readSource(startupPath);
      final acquire = startup.indexOf('nativeSessionId = await _ensureNativeSession(');
      final check = startup.indexOf('_nativeSessionSubsystem.isAdaptiveSession(nativeSessionId)', acquire);
      final verify = startup.indexOf('AndroidVulkanAdaptiveHandshake.verify(', check);
      final safeRelease = startup.indexOf("reason: 'adaptive_startup_handshake'", verify);
      final typed = startup.indexOf('on AndroidVulkanMemoryRefusal catch (refusal)', safeRelease);
      final stage = startup.indexOf("stage: 'memory_admission'", typed);
      final ordinary = startup.indexOf('final activeAfterCreate = adaptiveHandshake == null', stage);
      expect(acquire, greaterThanOrEqualTo(0));
      expect(check, greaterThan(acquire));
      expect(verify, greaterThan(check));
      expect(safeRelease, greaterThan(verify));
      expect(typed, greaterThan(safeRelease));
      expect(stage, greaterThan(typed));
      expect(ordinary, greaterThan(stage));
      expect(startup, contains('final actualContext = adaptiveHandshake?.context ??'));
      expect(startup, contains('flowState.protectVulkanResident = true;'));
      final source = readSource(sessionSubsystemPath);
      expect(source, contains('bool isAdaptiveSession(int sessionId) => _adaptiveSessions.containsKey(sessionId)'));
    });

    test('production startup awaits real session completion without fake load timeout', () {
      final source = readSource(startupPath);

      expect(source, contains('nativeSessionId = await _ensureNativeSession('));
      expect(
        source,
        isNot(contains("stage: 'session_create',\n        timeout:")),
      );
      expect(source, contains('cancelled_after_session_create'));
      expect(source, contains('cancellationToken: cancellationToken,'));
      final preStart = source.indexOf('await ResourceMonitor.instance.sampleAfterPending();');
      expect(preStart, greaterThanOrEqualTo(0));
      final cancelled = source.indexOf('if (cancellationToken.isCancelled)', preStart);
      expect(cancelled, greaterThan(preStart));
      final start = source.indexOf('call: () => bindings.startGeneration(', cancelled);
      expect(start, greaterThan(cancelled));
    });

    test('isolated verification also creates its GGUF session off-UI', () {
      final source = readSource(verificationPath);

      expect(
        source,
        contains('verificationSessionId = await AndroidVulkanMemoryAdmission.admitCold('),
      );
      expect(
        source,
        contains('create: () => createNativeSessionOffUi('),
      );
      expect(
        source,
        isNot(contains('bindings.createSession(modelPath)')),
      );
      expect(
        source,
        contains("reason: 'verification_scope_cleanup'"),
        reason: 'Verification must keep ownership of and release its isolated session.',
      );
    });

    test('isolated verification waits for resident cleanup and samples RAM again', () {
      final source = readSource(verificationPath);
      final admission = source.indexOf(
        'await _nativeSessionSubsystem.prepareIsolatedVerification(',
      );
      expect(admission, greaterThanOrEqualTo(0));
      final sample = source.indexOf('final initialSample = await resources.sample();', admission);
      expect(sample, greaterThan(admission));
      final fresh = source.indexOf('await resources.sampleAfterPending()', sample);
      expect(fresh, greaterThan(sample));
      final guard = source.indexOf('sample?.critical == true || cancellationToken.isCancelled', fresh);
      expect(guard, greaterThan(fresh));
      final create = source.indexOf('verificationSessionId = await AndroidVulkanMemoryAdmission.admitCold(', guard);
      expect(admission, greaterThanOrEqualTo(0));
      expect(sample, greaterThan(admission));
      expect(guard, greaterThan(sample));
      expect(create, greaterThan(guard));
      final worker = source.indexOf('create: () => createNativeSessionOffUi(', create);
      expect(worker, greaterThan(create));
      final postLoad = source.indexOf('final loaded = await resources.sampleAfterPending();', worker);
      expect(postLoad, greaterThan(worker));
      final residentGuard = source.indexOf('AndroidVulkanMemoryAdmission.residentRefusal(loaded)', postLoad);
      expect(residentGuard, greaterThan(postLoad));
      final start = source.indexOf('final startResult = bindings.startGeneration(', residentGuard);
      expect(start, greaterThan(residentGuard));
      expect(source, contains('memoryConstrained: resources.isMemoryConstrained(modelId)'));
    });

    test('scoped cached Vulkan critical eviction occurs before legacy critical refusal', () {
      final source = readSource(sessionSubsystemPath);
      final cached = source.indexOf('if (scopedVulkan(sample) && existingSessionId != null');
      expect(cached, greaterThanOrEqualTo(0));
      final residentGuard = source.indexOf('await AndroidVulkanMemoryAdmission.ensureResident(sample', cached);
      expect(residentGuard, greaterThan(cached));
      final release = source.indexOf('await shutdownNativeSessionGracefully(bindings, resident', residentGuard);
      expect(release, greaterThan(residentGuard));
      final critical = source.indexOf('if (sample?.critical == true)', release);
      expect(critical, greaterThan(release));
      final typed = source.indexOf('throw AndroidVulkanMemoryAdmission.coldRefusal(sample', critical);
      expect(typed, greaterThan(critical));
    });

    test('cold GPU post-load guard tracks and safely releases before returning handle', () {
      final source = readSource(sessionSubsystemPath);
      final admission = source.indexOf('int created = await AndroidVulkanMemoryAdmission.admitCold(');
      expect(admission, greaterThanOrEqualTo(0));
      final track = source.indexOf('_owner._nativeSessionsByModel[modelPath] = created;', admission);
      expect(track, greaterThan(admission));
      final guard = source.indexOf('await AndroidVulkanMemoryAdmission.ensureResident(postLoad', track);
      expect(guard, greaterThan(track));
      final release = source.indexOf('await shutdownNativeSessionGracefully(bindings, created', guard);
      expect(release, greaterThan(guard));
      final returned = source.indexOf('return created;', release);
      expect(returned, greaterThan(release));
    });

    test('critical watcher chooses scoped typed refusal even before backend initialization', () {
      final source = readSource(
        'lib/core/runtime/inference/android/streaming/'
        'android_ffi_runtime_provider_streaming.part.dart',
      );
      final handler = source.indexOf('void handleCriticalMemory() {');
      expect(handler, greaterThanOrEqualTo(0));
      final scope = source.indexOf('AndroidVulkanMemoryAdmission.scopedCritical(', handler);
      expect(scope, greaterThan(handler));
      final typed = source.indexOf("handleMemoryPressure('vulkan_memory_headroom'", scope);
      expect(typed, greaterThan(scope));
      final legacy = source.indexOf("handleMemoryPressure('critical_memory')", typed);
      expect(legacy, greaterThan(typed));
      expect(source.substring(scope, typed), contains('verifiedBackend: verifiedBackend'));
      expect(source.substring(scope, typed), contains('nativeRouteKnown: flowState.nativeSessionRouteKnown'));
    });

    test('completed scoped generation releases on unknown resident evidence without new terminal', () {
      final source = readSource(
        'lib/core/runtime/inference/android/streaming/'
        'android_ffi_runtime_provider_streaming.part.dart',
      );
      final polling = source.indexOf('await _runTokenPollingLoop(');
      expect(polling, greaterThanOrEqualTo(0));
      final sample = source.indexOf('final postGenerationSample = flowState.protectVulkanResident', polling);
      expect(sample, greaterThan(polling));
      final guard = source.indexOf('AndroidVulkanMemoryAdmission.releaseAfterGeneration(', sample);
      expect(guard, greaterThan(sample));
      final release = source.indexOf('await _shutdownNativeSessionGracefully(', guard);
      expect(release, greaterThan(guard));
      final end = source.indexOf('[FFI_FLOW_EXIT]', release);
      expect(end, greaterThan(release));
      final cleanup = source.substring(sample, end);
      expect(cleanup, contains('await resources.sampleAfterPending()'));
      expect(cleanup, contains('scopedResident: flowState.protectVulkanResident'));
      expect(cleanup, contains('resources.readNative = null;'));
      expect(cleanup, isNot(contains('finishWithRuntimeError')));
      expect(cleanup, isNot(contains('cancellationToken.cancel()')));
    });

    test('verification admission retries pending shutdowns before releasing cached sessions', () {
      final source = readSource(sessionSubsystemPath);
      final start = source.indexOf('Future<void> prepareIsolatedVerification(');
      final end = source.indexOf('Future<void> releaseAllNativeSessions(', start);
      expect(start, greaterThanOrEqualTo(0));
      expect(end, greaterThan(start));
      final admission = source.substring(start, end);
      expect(admission, contains('await shutdownNativeSessionGracefully('));
      expect(admission, contains("reason: 'verification_pending_shutdown'"));
      expect(admission, contains("await releaseAllNativeSessions(bindings, reason: 'verification_admission')"));
      expect(admission, contains('_owner._nativeSessionsByModel.isNotEmpty || _pendingShutdowns.isNotEmpty'));
      expect(admission, contains("throw StateError('Previous local session has not stopped safely.')"));
      expect(admission.indexOf('await shutdownNativeSessionGracefully('),
          lessThan(admission.indexOf('await releaseAllNativeSessions(')));
    });

    test('real requests do not load a throwaway synthetic generation first', () {
      final source = readSource(startupPath);
      expect(source, isNot(contains('await _ensureWarmup(')));
      expect(source, contains('if (!_ensureLibraryLoaded())'));
      expect(source, contains('_validateModelFileForRuntime(resolvedModelPath)'));
    });

    test('warmup also awaits the same asynchronous session boundary', () {
      final source = readSource(warmupPath);

      expect(
        source,
        contains('await _owner._ensureNativeSession(bindings, modelPath)'),
      );
    });

    test('background model release uses the serial inference boundary', () {
      final source = readSource(runtimeCorePath);
      final lifecycle = source.substring(
        source.indexOf('Future<void> setAppBackgrounded('),
        source.indexOf('int? _benchmarkGpuLayersOverride;'),
      );
      expect(lifecycle, contains('await _concurrencyManager.runInferenceSerially('));
      expect(lifecycle, contains('if (!_appBackgrounded) return;'));
      expect(lifecycle, contains('await _nativeSessionSubsystem.releaseAllNativeSessions('));
      expect(lifecycle, contains("reason: 'app_background_idle'"));
      final shell = readSource('lib/app/app_shell.dart');
      expect(shell, contains('provider.setAppBackgrounded(true)'));
      expect(shell, contains('provider.setAppBackgrounded(false)'));
      expect(shell, contains('AppLifecycleState.hidden'));
      final streaming = readSource(
        'lib/core/runtime/inference/android/streaming/'
        'android_ffi_runtime_provider_streaming.part.dart',
      );
      expect(streaming, contains('await _releaseBackgroundNativeSessions();'));
    });

    test('output uses spare context after fitting history', () {
      final startup = readSource(startupPath);
      final warmFit = startup.indexOf('final warmBudget = warmPrefix == null ? null : StockQwenWarmPrefixBudget.tryFit(');
      expect(warmFit, greaterThanOrEqualTo(0));
      final fit = startup.indexOf('final tokenBudget = warmBudget != null', warmFit);
      expect(fit, greaterThan(warmFit));
      expect(startup.substring(warmFit, fit), contains('bindings.countTokens(nativeSessionId, candidate)'));
      final reserve = startup.indexOf('final maxTokens = NativeGenerationBudget.generationReserve(', fit);
      expect(reserve, greaterThan(fit));
      final fitBranch = startup.substring(fit, reserve);
      expect(fitBranch, contains('promptTokens: warmBudget.fullTokens, trimmedTurns: 0, fitsRequestedBudget: true'));
      expect(fitBranch, contains(': NativeTokenContextBudget.fit('));
      expect(fitBranch, contains('bindings.countTokens(nativeSessionId, candidatePrompt)'));
      final start = startup.indexOf('call: () => bindings.startGeneration(', reserve);
      expect(start, greaterThan(reserve));
      expect(startup.substring(reserve, start), contains('promptTokens: tokenBudget.promptTokens'));
      expect(startup.substring(reserve, start), contains('safetyMargin: LlamaNativeDefaults.promptTokenSafetyMargin'));
    });

    test('first-token timeout receipt reuses one existing watchdog snapshot', () {
      final source = readSource(
        'lib/core/runtime/inference/android/streaming/'
        'android_ffi_runtime_provider_polling.part.dart',
      );
      final start = source.indexOf('final firstTokenWaitElapsed =');
      expect(start, greaterThanOrEqualTo(0));
      final end = source.indexOf('// WATCHDOG 3:', start);
      expect(end, greaterThan(start));
      final watchdog = source.substring(start, end);
      expect(RegExp(r'bindings.sessionMetrics\(').allMatches(watchdog).length, 1);
      expect(RegExp(r'\[NATIVE_PREFILL_TIMEOUT\]').allMatches(source).length, 1);
      final extension = watchdog.indexOf('continue;');
      final receipt = watchdog.indexOf('[NATIVE_PREFILL_TIMEOUT]');
      final cancellation = watchdog.indexOf('await _handleFirstTokenWatchdogTimeout(');
      expect(extension, greaterThanOrEqualTo(0));
      expect(receipt, greaterThan(extension));
      expect(cancellation, greaterThan(receipt));
      expect(watchdog.substring(receipt, cancellation), contains('metrics: watchdogMetrics'));
      expect(watchdog.substring(receipt, cancellation), contains('promptTokens: startup.promptTokens'));
      expect(watchdog.substring(receipt, cancellation), contains('on Object'));
      expect(watchdog.substring(cancellation), contains('break;'));
    });

    test('runtime core exposes asynchronous session acquisition only', () {
      final source = readSource(runtimeCorePath);

      expect(source, contains('Future<int> _ensureNativeSession('));
      expect(source, isNot(contains('_modelLoadTimeout')));
    });
  });
}
