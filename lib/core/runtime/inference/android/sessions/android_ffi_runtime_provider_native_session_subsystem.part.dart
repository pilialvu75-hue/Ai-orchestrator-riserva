part of '../../runtime_core.dart';


class _AndroidFfiNativeSessionSubsystem {
  _AndroidFfiNativeSessionSubsystem(this._owner);

  final AndroidFfiRuntimeProvider _owner;
  static const int _maxSessionTerminationBackoffMs = 16;
  static const int _sessionActiveState = 1;
  static const int _sessionInactiveState = 0;
  final Map<int, String> _pendingShutdowns = {};


  Future<int> ensureNativeSession(
    LlamaBridgeBindings bindings,
    String modelPath, {
    String? modelId,
    CancellationToken? cancellationToken,
    AndroidVulkanExperimentPermit? experiment,
  }) async {
    try {
      final isolateHash = AndroidFfiRuntimeProvider._currentThreadId();
      final cacheSizeBeforeLookup = _owner._nativeSessionsByModel.length;
      _log(
        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1952 | Function: _ensureNativeSession() | BEFORE entry',
      );
      _log(
        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1955 | Function: _ensureNativeSession() | BEFORE reuse check',
      );
      _log(
        '[NATIVE_SESSION_CACHE_LOOKUP] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
        ' isolateHash=$isolateHash session_cache_size=$cacheSizeBeforeLookup'
        ' active_inference_sessions=${_owner._activeInferenceSessions.length}',
      );
      if (_owner._activeInferenceSessions.length > 1) {
        _log(
          '[NATIVE_SESSION_CONCURRENT_ACCESS] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
          ' active_inference_sessions=${_owner._activeInferenceSessions.length}'
          ' isolateHash=$isolateHash',
        );
      }
      // Retry incomplete shutdowns before either reuse or new allocation.
      for (final entry in _pendingShutdowns.entries.toList()) {
        await shutdownNativeSessionGracefully(bindings, entry.key,
            reason: 'retry_pending_shutdown', modelPath: entry.value);
      }
      final resources = ResourceMonitor.instance;
      final sample = await resources.sample();
      final desiredGpuLayers = _owner.requestedGpuLayers;
      final backend = bindings.gpuBackendName();
      bool scopedVulkan(ResourceSample? reading) =>
          AndroidVulkanMemoryAdmission.applies(reading,
              requestedGpuLayers: desiredGpuLayers, backend: backend);
      var existingSessionId = _owner._nativeSessionsByModel[modelPath];
      if (experiment != null && existingSessionId != null) {
        throw StateError('Esperimento Vulkan richiede un modello non residente.');
      }
      if (scopedVulkan(sample) && existingSessionId != null &&
          bindings.sessionIsActive(existingSessionId) == 1 &&
          bindings.sessionMetrics(existingSessionId)['gpu_layers'] != 0) {
        final resident = existingSessionId;
        await AndroidVulkanMemoryAdmission.ensureResident(sample, release: () async {
          _log('[RESOURCE_GUARD] action=release reason=vulkan_resident_headroom');
          resources.recordModelPressure(modelId ?? modelPath);
          resources.readNative = null;
          await shutdownNativeSessionGracefully(bindings, resident,
              reason: 'vulkan_resident_headroom', modelPath: modelPath);
        });
      }
      // Scoped critical pressure must also release a cached Vulkan handle
      // before refusal. The ordinary critical policy remains unchanged.
      if (sample?.critical == true) {
        _log('[RESOURCE_GUARD] action=defer reason=critical_memory');
        if (scopedVulkan(sample)) {
          throw AndroidVulkanMemoryAdmission.coldRefusal(sample,
              modelBytes: File(modelPath).lengthSync(),
              requestedGpuLayers: desiredGpuLayers, backend: backend)!;
        }
        throw StateError('Memoria insufficiente: attendi prima di avviare il modello locale.');
      }
      final profile = ResourceProfile.select(
        sample,
        phi: modelId == 'phi3_5_mini' ||
            modelPath.toLowerCase().contains('phi-3.5'),
        requestedGpuLayers: desiredGpuLayers,
        memoryConstrained: resources.isMemoryConstrained(modelId ?? modelPath),
      );
      if (existingSessionId != null &&
          (sample?.pressured == true ||
              resources.isMemoryConstrained(modelId ?? modelPath)) &&
          (bindings.sessionMetrics(existingSessionId)['context']! > profile.context ||
           bindings.sessionMetrics(existingSessionId)['micro_batch']! > profile.microBatch)) {
        // This runs inside the serial inference queue, before startGeneration.
        await shutdownNativeSessionGracefully(bindings, existingSessionId,
            reason: 'memory_pressure', modelPath: modelPath);
        if (_owner._nativeSessionsByModel.containsKey(modelPath)) {
          throw StateError('Previous local session has not stopped safely.');
        }
        existingSessionId = null;
      }
      if (existingSessionId != null &&
          bindings.sessionIsActive(existingSessionId) == 1) {
        final reusedPointerHex =
            '0x${existingSessionId.toUnsigned(64).toRadixString(16)}';
        final reusedPointerAddress = existingSessionId > 0
            ? Pointer<Void>.fromAddress(existingSessionId).address
            : 0;
        final monitoredSession = existingSessionId;
        resources.readNative = () => bindings.sessionMetrics(monitoredSession);
        markSessionAsMostRecentlyUsed(modelPath);
        _owner._nativeSessionId = existingSessionId;
        _log(
          '[NATIVE_SESSION_CACHE_HIT] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
          ' nativeSessionId=$existingSessionId pointer_hex=$reusedPointerHex'
          ' pointer_address=$reusedPointerAddress session_active=1'
          ' isolateHash=$isolateHash session_cache_size=${_owner._nativeSessionsByModel.length}',
        );
        _log(
          '[NATIVE_SESSION_REUSE] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
          ' nativeSessionId=$existingSessionId pointer_hex=$reusedPointerHex'
          ' pointer_address=$reusedPointerAddress session_active=1'
          ' isolateHash=$isolateHash session_cache_size=${_owner._nativeSessionsByModel.length}',
        );
        _log('[SESSION_CREATE_OK] reusing session=$existingSessionId path=$modelPath');
        _log(
            '[FFI_CREATE_SESSION_OK] reusing=true session=$existingSessionId path=$modelPath');
        _log(
          '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1963 | Function: _ensureNativeSession() | AFTER reuse return',
        );
        return existingSessionId;
      }

      if (existingSessionId != null) {
        final stalePointerHex =
            '0x${existingSessionId.toUnsigned(64).toRadixString(16)}';
        final stalePointerAddress = existingSessionId > 0
            ? Pointer<Void>.fromAddress(existingSessionId).address
            : 0;
        final staleActiveState = bindings.sessionIsActive(existingSessionId);
        _log(
          '[NATIVE_SESSION_CACHE_MISS] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
          ' reason=inactive_cached_session nativeSessionId=$existingSessionId'
          ' pointer_hex=$stalePointerHex pointer_address=$stalePointerAddress'
          ' session_active=$staleActiveState isolateHash=$isolateHash'
          ' session_cache_size=${_owner._nativeSessionsByModel.length}',
        );
        _log(
          '[NATIVE_SESSION_STALE_POINTER] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
          ' nativeSessionId=$existingSessionId pointer_hex=$stalePointerHex'
          ' pointer_address=$stalePointerAddress session_active=$staleActiveState'
          ' isolateHash=$isolateHash',
        );
        releaseNativeSessionByModelPath(
          bindings,
          modelPath,
          reason: 'inactive_existing_session',
        );
      } else {
        _log(
          '[NATIVE_SESSION_CACHE_MISS] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
          ' reason=not_cached nativeSessionId=null pointer_hex=0x0 pointer_address=0'
          ' session_active=0 isolateHash=$isolateHash'
          ' session_cache_size=${_owner._nativeSessionsByModel.length}',
        );
      }

      _log(
        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1969 | Function: _ensureNativeSession() | BEFORE LRU eviction check',
      );
      await evictLeastRecentlyUsedSessionIfNeeded(bindings);
      _log(
        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1973 | Function: _ensureNativeSession() | AFTER LRU eviction check',
      );

      resources.readNative = null;
      // Eviction may have restored RAM. Do not decide cold admission from
      // the sample taken before eviction, and do not infer weight usage from RSS.
      final admissionSample = scopedVulkan(sample)
          ? await resources.sampleAfterPending() : sample;
      final modelBytes = scopedVulkan(admissionSample)
          ? File(modelPath).lengthSync() : 0;
      _log('[RESOURCE_PROFILE] reason=${profile.reason} '
          'n_ctx=${profile.context} n_batch=${profile.batch} n_ubatch=${profile.microBatch}');
      _log('[GPU_INIT] path=$modelPath requested_gpu_layers=$desiredGpuLayers');
      _log(
        '[LOCAL_EXECUTION_CONFIG] mode=${desiredGpuLayers > 0 ? 'vulkan' : 'cpu_baseline'} '
        'gpu_layers=$desiredGpuLayers n_ctx=${profile.context} '
        'n_batch=${profile.batch}',
      );
      int created = await AndroidVulkanMemoryAdmission.admitCold(
        admissionSample, modelBytes: modelBytes,
        requestedGpuLayers: desiredGpuLayers, backend: backend,
        isCancelled: () => cancellationToken?.isCancelled == true,
        experiment: experiment, modelId: modelId, modelPath: modelPath,
        create: () {
          _log('[FFI_CREATE_SESSION] entering off-ui createSession path=$modelPath');
          _log(
            '[FORENSIC_BEFORE_LLB_CREATE_SESSION] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
            ' nativeSessionId=0 pointer_hex=0x0 pointer_address=0'
            ' session_active=0 isolateHash=$isolateHash'
            ' thread_id=$isolateHash session_cache_size=${_owner._nativeSessionsByModel.length}',
          );
          _log(
            '[NATIVE_SESSION_LOAD_OFF_UI_BEGIN] modelId=${modelId ?? 'unknown'} model_path=$modelPath',
          );
          return createNativeSessionOffUi(
            modelPath,
            nGpuLayers: desiredGpuLayers,
            requireVulkan: experiment != null,
            nCtx: profile.context,
            nBatch: profile.batch,
            nMicroBatch: profile.microBatch,
          );
        },
      );
      if (experiment != null && created > 0) {
        // Track the exact allocation before any later startup failure.
        experiment.nativeSessionId = created;
        _owner._nativeSessionId = created;
        _owner._nativeSessionsByModel[modelPath] = created;
        if ((bindings.sessionMetrics(created)['gpu_layers'] ?? 0) <= 0) {
          throw StateError('Esperimento Vulkan: nessun offload GPU effettivo.');
        }
      }
      _log(
        '[NATIVE_SESSION_LOAD_OFF_UI_END] modelId=${modelId ?? 'unknown'} model_path=$modelPath session=$created gpu_layers=$desiredGpuLayers',
      );
      final createdPointerHex = '0x${created.toUnsigned(64).toRadixString(16)}';
      final createdPointerAddress =
          created > 0 ? Pointer<Void>.fromAddress(created).address : 0;
      final createdActiveState =
          created > 0 ? bindings.sessionIsActive(created) : 0;
      _log(
        '[FORENSIC_AFTER_LLB_CREATE_SESSION] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
        ' nativeSessionId=$created pointer_hex=$createdPointerHex'
        ' pointer_address=$createdPointerAddress session_active=$createdActiveState'
        ' isolateHash=$isolateHash thread_id=$isolateHash'
        ' session_cache_size=${_owner._nativeSessionsByModel.length}',
      );
      _log(
          '[FFI_CREATE_SESSION_RETURN] returned_session_id=$created path=$modelPath gpu_layers=$desiredGpuLayers');

      if (created <= 0 && desiredGpuLayers > 0 && experiment == null) {
        if (scopedVulkan(admissionSample) && cancellationToken?.isCancelled == true) {
          throw const AndroidVulkanAdmissionCancelled();
        }
        _log('[LOCAL_EXECUTION_CONFIG] mode=cpu_baseline gpu_layers=0 '
            'n_ctx=${profile.context} n_batch=${profile.batch}');
        _log(
          '[GPU_FALLBACK] path=$modelPath gpu_layers=$desiredGpuLayers failed=$created reason=session_create_error retrying_with_cpu',
        );
        _log(
          '[FORENSIC_BEFORE_LLB_CREATE_SESSION] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
          ' nativeSessionId=0 pointer_hex=0x0 pointer_address=0'
          ' session_active=0 isolateHash=$isolateHash'
          ' thread_id=$isolateHash session_cache_size=${_owner._nativeSessionsByModel.length}'
          ' fallback=cpu',
        );
        created = await createNativeSessionOffUi(
          modelPath,
          nGpuLayers: 0,
          nCtx: profile.context,
          nBatch: profile.batch,
          nMicroBatch: profile.microBatch,
        );
        final fallbackPointerHex = '0x${created.toUnsigned(64).toRadixString(16)}';
        final fallbackPointerAddress =
            created > 0 ? Pointer<Void>.fromAddress(created).address : 0;
        final fallbackActiveState =
            created > 0 ? bindings.sessionIsActive(created) : 0;
        _log(
          '[FORENSIC_AFTER_LLB_CREATE_SESSION] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
          ' nativeSessionId=$created pointer_hex=$fallbackPointerHex'
          ' pointer_address=$fallbackPointerAddress session_active=$fallbackActiveState'
          ' isolateHash=$isolateHash thread_id=$isolateHash'
          ' session_cache_size=${_owner._nativeSessionsByModel.length}'
          ' fallback=cpu',
        );
        _log(
          '[FFI_CREATE_SESSION_RETURN] returned_session_id=$created path=$modelPath gpu_layers=0 fallback=cpu',
        );
      }
      if (created <= 0) {
        _log('[SESSION_CREATE_FAIL] path=$modelPath session=$created');
        final err = AndroidFfiRuntimeProvider._safeLastError(bindings, created);
        throw StateError('Native session creation failed: $err');
      }
      if (bindings.sessionIsActive(created) != 1) {
        _log(
            '[SESSION_CREATE_FAIL] path=$modelPath session=$created inactive_after_create');
        final err = AndroidFfiRuntimeProvider._safeLastError(bindings, created);
        throw StateError('Native session inactive after create: $err');
      }

      final monitoredSession = created;
      resources.readNative = () => bindings.sessionMetrics(monitoredSession);
      // Track the handle before sampling so cancellation/failed shutdown
      // cannot lose an allocation. Never deliver a pressured Vulkan session.
      final protectResident = scopedVulkan(admissionSample) &&
          bindings.sessionMetrics(created)['gpu_layers'] != 0;
      if (protectResident) {
        _owner._nativeSessionId = created;
        _owner._nativeSessionsByModel[modelPath] = created;
        markSessionAsMostRecentlyUsed(modelPath);
      }
      final postLoad = protectResident
          ? await resources.sampleAfterPending() : await resources.sample();
      if (protectResident) {
        await AndroidVulkanMemoryAdmission.ensureResident(postLoad,
            experiment: experiment != null, release: () async {
          _log('[RESOURCE_GUARD] action=release reason=vulkan_post_load_headroom');
          resources.recordModelPressure(modelId ?? modelPath);
          resources.readNative = null;
          await shutdownNativeSessionGracefully(bindings, created,
              reason: 'vulkan_post_load_headroom', modelPath: modelPath);
        });
      }
      _owner._nativeSessionId = created;
      _owner._nativeSessionsByModel[modelPath] = created;
      markSessionAsMostRecentlyUsed(modelPath);
      final storedPointerHex = '0x${created.toUnsigned(64).toRadixString(16)}';
      final storedPointerAddress =
          created > 0 ? Pointer<Void>.fromAddress(created).address : 0;
      _log(
        '[NATIVE_SESSION_CACHE_STORE] modelId=${modelId ?? 'unknown'} model_path=$modelPath'
        ' nativeSessionId=$created pointer_hex=$storedPointerHex'
        ' pointer_address=$storedPointerAddress session_active=1'
        ' isolateHash=$isolateHash session_cache_size=${_owner._nativeSessionsByModel.length}',
      );
      _log('[SESSION_CREATE_OK] path=$modelPath session=$created');
      _log('[FFI_CREATE_SESSION_OK] path=$modelPath session=$created');
      _log(
        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 2001 | Function: _ensureNativeSession() | AFTER exit',
      );
      return created;
    } catch (e, stackTrace) {
      _log(
        '[AI_RUNTIME_MONITOR] FORENSIC_EXCEPTION - File: android_ffi_runtime_provider.dart | Line: 2006 | Function: _ensureNativeSession() | BEFORE rethrow after exception: $e \n $stackTrace',
      );
      rethrow;
    }
  }

  void releaseNativeSessionByModelPath(
    LlamaBridgeBindings bindings,
    String modelPath, {
    required String reason,
  }) {
    final sessionId = _owner._nativeSessionsByModel.remove(modelPath);
    if (sessionId == null) {
      _log(
        '[NATIVE_SESSION_DOUBLE_RELEASE_SUSPECT] model_path=$modelPath reason=$reason'
        ' nativeSessionId=null pointer_hex=0x0 pointer_address=0'
        ' session_active=0 isolateHash=${AndroidFfiRuntimeProvider._currentThreadId()}'
        ' session_cache_size=${_owner._nativeSessionsByModel.length}',
      );
      return;
    }
    try {
      final pointerHex = '0x${sessionId.toUnsigned(64).toRadixString(16)}';
      final pointerAddress =
          sessionId > 0 ? Pointer<Void>.fromAddress(sessionId).address : 0;
      final activeState = bindings.sessionIsActive(sessionId);
      _log(
        '[NATIVE_SESSION_RELEASE_BEGIN] model_path=$modelPath reason=$reason'
        ' nativeSessionId=$sessionId pointer_hex=$pointerHex'
        ' pointer_address=$pointerAddress session_active=$activeState'
        ' isolateHash=${AndroidFfiRuntimeProvider._currentThreadId()}'
        ' session_cache_size=${_owner._nativeSessionsByModel.length}',
      );
      _log('[FFI_RELEASE] session=$sessionId path=$modelPath reason=$reason');
      bindings.releaseSession(sessionId);
    } catch (error) {
      _log(
          '[FFI_RELEASE] session=$sessionId path=$modelPath reason=$reason failed: $error');
    } finally {
      if (_owner._nativeSessionId == sessionId) {
        _owner._nativeSessionId = null;
      }
    }
  }

  Future<void> evictLeastRecentlyUsedSessionIfNeeded(
    LlamaBridgeBindings bindings,
  ) async {
    if (_owner._nativeSessionsByModel.length < _owner._maxActiveNativeSessions) {
      return;
    }

    final evictedModelPath = _owner._nativeSessionsByModel.keys.first;
    final evictedSessionId = _owner._nativeSessionsByModel[evictedModelPath];
    if (evictedSessionId == null) {
      return;
    }

    _log(
      '[SESSION_EVICT] strategy=lru path=$evictedModelPath session=$evictedSessionId '
      'max_active=${_owner._maxActiveNativeSessions} phase=shutdown_begin',
    );

    await shutdownNativeSessionGracefully(
      bindings,
      evictedSessionId,
      reason: 'lru_model_switch',
      modelPath: evictedModelPath,
    );

    final cachedAfterShutdown = _owner._nativeSessionsByModel[evictedModelPath];
    if (cachedAfterShutdown == evictedSessionId) {
      _log(
        '[SESSION_EVICT_BLOCKED] strategy=lru path=$evictedModelPath '
        'session=$evictedSessionId reason=shutdown_incomplete',
      );
      throw StateError(
        'Previous local model session did not shut down safely; '
        'refusing concurrent model switch.',
      );
    }

    _log(
      '[SESSION_EVICT] strategy=lru path=$evictedModelPath session=$evictedSessionId '
      'max_active=${_owner._maxActiveNativeSessions} phase=shutdown_complete',
    );
  }

  Future<void> shutdownNativeSessionGracefully(
    LlamaBridgeBindings bindings,
    int sessionId, {
    required String reason,
    String? modelPath,
  }) async {
    if (sessionId <= 0) {
      return;
    }
    final effectiveModelPath = modelPath ?? 'unknown';
    _pendingShutdowns[sessionId] = effectiveModelPath;
    final activeState = bindings.sessionIsActive(sessionId);
    _log(
      '[NATIVE_SESSION_SHUTDOWN_BEGIN] model_path=$effectiveModelPath reason=$reason'
      ' nativeSessionId=$sessionId session_active=$activeState'
      ' isolateHash=${AndroidFfiRuntimeProvider._currentThreadId()}',
    );
    try {
      _log('[FFI_CANCEL] session=$sessionId path=$effectiveModelPath reason=$reason');
      bindings.cancelSession(sessionId);
    } catch (error) {
      _log(
        '[FFI_CANCEL] session=$sessionId path=$effectiveModelPath reason=$reason failed: $error',
      );
    }
    await _awaitSessionTermination(bindings, sessionId, reason: reason);
    final cachedSessionId = _owner._nativeSessionsByModel[effectiveModelPath];
    try {
      _log('[FFI_RELEASE] session=$sessionId path=$effectiveModelPath reason=$reason');
      await releaseNativeSessionOffUi(sessionId);
    } catch (error) {
      _log(
        '[FFI_RELEASE] session=$sessionId path=$effectiveModelPath reason=$reason failed: $error',
      );
    } finally {
      final stillActive = bindings.sessionIsActive(sessionId);
      if (!_isSessionInactive(stillActive)) {
        throw StateError('Previous local session has not stopped safely.');
      }
      _pendingShutdowns.remove(sessionId);
      if (cachedSessionId == sessionId) {
        _owner._nativeSessionsByModel.remove(effectiveModelPath);
      }
      if (_owner._nativeSessionId == sessionId) {
        _owner._nativeSessionId = null;
      }
      _owner._flushPendingRuntimeVerificationClear();
      _log(
        '[NATIVE_SESSION_SHUTDOWN_END] model_path=$effectiveModelPath reason=$reason'
        ' nativeSessionId=$sessionId isolateHash=${AndroidFfiRuntimeProvider._currentThreadId()}',
      );
    }
  }

  void markSessionAsMostRecentlyUsed(String modelPath) {
    final lastModelPath = _owner._nativeSessionsByModel.isEmpty
        ? null
        : _owner._nativeSessionsByModel.keys.last;
    if (lastModelPath == modelPath) return;
    final sessionId = _owner._nativeSessionsByModel.remove(modelPath);
    if (sessionId == null) return;
    _owner._nativeSessionsByModel[modelPath] = sessionId;
  }

  /// Called from the serial inference queue before an isolated verification.
  /// A pending shutdown is still a native allocation, even outside the LRU.
  Future<void> prepareIsolatedVerification(LlamaBridgeBindings bindings) async {
    if (_owner._nativeSessionsByModel.isNotEmpty || _pendingShutdowns.isNotEmpty) {
      ResourceMonitor.instance.readNative = null;
    }
    for (final entry in _pendingShutdowns.entries.toList()) {
      await shutdownNativeSessionGracefully(bindings, entry.key,
          reason: 'verification_pending_shutdown', modelPath: entry.value);
    }
    await releaseAllNativeSessions(bindings, reason: 'verification_admission');
    if (_owner._nativeSessionsByModel.isNotEmpty || _pendingShutdowns.isNotEmpty) {
      throw StateError('Previous local session has not stopped safely.');
    }
  }

  Future<void> releaseAllNativeSessions(
    LlamaBridgeBindings bindings, {
    required String reason,
  }) async {
    final entries = _owner._nativeSessionsByModel.entries.toList(growable: false);
    for (final entry in entries) {
      try {
        _log(
          '[FFI_CANCEL] session=${entry.value} path=${entry.key} reason=$reason',
        );
        bindings.cancelSession(entry.value);
      } catch (error) {
        _log(
          '[FFI_CANCEL] session=${entry.value} path=${entry.key} reason=$reason failed: $error',
        );
      }
    }
    for (final entry in entries) {
      await shutdownNativeSessionGracefully(bindings, entry.value,
          reason: reason, modelPath: entry.key);
    }
  }

  void safeCancel(LlamaBridgeBindings bindings, int sessionId) {
    try {
      _log('[FFI_CANCEL] session=$sessionId');
      bindings.cancelSession(sessionId);
    } catch (error) {
      _log('[MODEL_EXECUTION] llb_session_cancel failed: $error');
    }
  }

  Future<void> safeResetRuntime(
    LlamaBridgeBindings bindings, {
    required String reason,
  }) async {
    try {
      _log('[MODEL_EXECUTION] resetting native runtime: $reason');
      await releaseAllNativeSessions(bindings, reason: reason);
      _owner._flushPendingRuntimeVerificationClear();
    } catch (error) {
      _log('[MODEL_EXECUTION] runtime reset failed: $error');
    }
  }

  Future<void> _awaitSessionTermination(
    LlamaBridgeBindings bindings,
    int sessionId, {
    required String reason,
  }) async {
    const timeout = AndroidFfiRuntimeProvider._sessionShutdownTimeout;
    final stopwatch = Stopwatch()..start();
    var backoffMs = 1;
    while (bindings.sessionIsGenerating(sessionId) == _sessionActiveState) {
      if (stopwatch.elapsed >= timeout) {
        _log(
          '[NATIVE_SESSION_SHUTDOWN_TIMEOUT] session=$sessionId reason=$reason'
          ' elapsed_ms=${stopwatch.elapsedMilliseconds}',
        );
        throw StateError('Previous local generation has not stopped safely.');
      }
      await Future<void>.delayed(Duration(milliseconds: backoffMs));
      backoffMs = backoffMs < _maxSessionTerminationBackoffMs
          ? backoffMs * 2
          : _maxSessionTerminationBackoffMs;
    }
  }

  bool _isSessionInactive(int state) => state == _sessionInactiveState;

  void _log(String message) {
    AndroidFfiRuntimeProvider._log(message);
  }
}