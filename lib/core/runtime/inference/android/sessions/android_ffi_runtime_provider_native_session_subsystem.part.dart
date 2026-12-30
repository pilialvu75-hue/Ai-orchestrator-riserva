part of '../../runtime_core.dart';


/// Best-effort path identity around bounded off-isolate GGUF inspection.
class _AdaptiveModelIdentity {
  const _AdaptiveModelIdentity(this.canonicalPath, this.stat);
  final String canonicalPath;
  final FileStat stat;

  static Future<_AdaptiveModelIdentity?> observe(String path) async {
    try {
      final canonical = await File(path).resolveSymbolicLinks();
      final stat = await File(canonical).stat();
      if (stat.type != FileSystemEntityType.file || stat.size <= 0) return null;
      if (canonical != await File(path).resolveSymbolicLinks()) return null;
      return _AdaptiveModelIdentity(canonical, stat);
    } on Object {
      return null;
    }
  }

  bool matches(_AdaptiveModelIdentity? other) => other != null &&
      canonicalPath == other.canonicalPath && stat.type == other.stat.type &&
      stat.size == other.stat.size && stat.modified == other.stat.modified &&
      stat.changed == other.stat.changed;
}

class _AndroidFfiNativeSessionSubsystem {
  _AndroidFfiNativeSessionSubsystem(this._owner);

  final AndroidFfiRuntimeProvider _owner;
  static const int _maxSessionTerminationBackoffMs = 16;
  static const int _sessionActiveState = 1;
  static const int _sessionInactiveState = 0;
  final Map<int, String> _pendingShutdowns = {};
  // Exact native handle provenance: warm normal chat can reuse partial
  // geometry, but diagnostics, verification and benchmarks must not.
  final Map<int, _AdaptiveModelIdentity?> _adaptiveSessions = {};

  bool isAdaptiveSession(int sessionId) => _adaptiveSessions.containsKey(sessionId);


  Future<int> ensureNativeSession(
    LlamaBridgeBindings bindings,
    String modelPath, {
    String? modelId,
    CancellationToken? cancellationToken,
    AndroidVulkanExperimentPermit? experiment,
    bool ordinaryProductionRequest = false,
  }) async {
    var adaptivePath = false;
    int? adaptiveHandle;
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
      final matchedFourThread = experiment?.matchedFourThreadProbe == true;
      if (matchedFourThread && (_pendingShutdowns.isNotEmpty ||
          experiment?.boundedPartialProbe != true || LlamaNativeDefaults.nThreads != 6)) {
        throw const AndroidVulkanMemoryRefusal('matched_probe_scope_refused',
            'Confronto 4 thread non disponibile: chiusura precedente in sospeso o profilo di partenza diverso.');
      }
      // Retry incomplete shutdowns before either reuse or new allocation.
      for (final entry in _pendingShutdowns.entries.toList()) {
        try {
          await shutdownNativeSessionGracefully(bindings, entry.key,
              reason: 'retry_pending_shutdown', modelPath: entry.value);
        } on Object {
          if (_adaptiveSessions.containsKey(entry.key)) {
            throw const AndroidVulkanMemoryRefusal('partial_cleanup_pending',
                'Sessione Vulkan parziale precedente non chiusa in sicurezza.');
          }
          rethrow;
        }
      }
      final resources = ResourceMonitor.instance;
      final sample = await resources.sample();
      final desiredGpuLayers = _owner.requestedGpuLayers;
      final backend = bindings.gpuBackendName();
      bool scopedVulkan(ResourceSample? reading) =>
          AndroidVulkanMemoryAdmission.applies(reading,
              requestedGpuLayers: desiredGpuLayers, backend: backend);
      var existingSessionId = _owner._nativeSessionsByModel[modelPath];
      final boundedPartialProbe = experiment?.boundedPartialProbe == true;
      if (boundedPartialProbe && (_owner._nativeSessionsByModel.isNotEmpty ||
          _owner._appBackgrounded || _owner._inVerificationScope ||
          _owner.benchmarkGpuLayersOverride != null || !ordinaryProductionRequest)) {
        throw const AndroidVulkanMemoryRefusal('probe_scope_refused',
            'Prova Vulkan adattativa richiede un avvio a freddo senza sessioni residenti, in primo piano.');
      }
      if (experiment != null && existingSessionId != null) {
        throw StateError('Esperimento Vulkan richiede un modello non residente.');
      }
      final allowAdaptive = AndroidVulkanAdaptiveScope.allows(
        ordinaryProductionRequest: ordinaryProductionRequest,
        verification: _owner._inVerificationScope,
        experiment: experiment != null,
        benchmark: _owner.benchmarkGpuLayersOverride != null,
        backgrounded: _owner._appBackgrounded,
      );
      if (existingSessionId != null && _adaptiveSessions.containsKey(existingSessionId)) {
        adaptivePath = true;
        adaptiveHandle = existingSessionId;
        final compatible = AndroidVulkanAdaptiveScope.canReuse(
            adaptiveSession: true, allowed: allowAdaptive);
        final currentIdentity = compatible
            ? await _AdaptiveModelIdentity.observe(modelPath) : null;
        final identityMatches = _adaptiveSessions[existingSessionId]?.matches(currentIdentity) == true;
        if (!compatible || !identityMatches) {
          resources.readNative = null;
          await shutdownNativeSessionGracefully(bindings, existingSessionId,
              reason: compatible ? 'adaptive_model_identity_change' :
                  'adaptive_geometry_scope_change', modelPath: modelPath);
          existingSessionId = null;
          adaptiveHandle = null;
          adaptivePath = false;
        }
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
      var profile = ResourceProfile.select(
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
        adaptiveHandle = null;
        adaptivePath = false;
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
        if (_adaptiveSessions.containsKey(existingSessionId)) {
          await shutdownNativeSessionGracefully(bindings, existingSessionId,
              reason: 'inactive_adaptive_session', modelPath: modelPath);
          adaptiveHandle = null;
          adaptivePath = false;
        } else {
          releaseNativeSessionByModelPath(
            bindings,
            modelPath,
            reason: 'inactive_existing_session',
          );
        }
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
      // The matched probe never triggers eviction of any cached handle.
      if (!matchedFourThread) await evictLeastRecentlyUsedSessionIfNeeded(bindings);
      _log(
        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1973 | Function: _ensureNativeSession() | AFTER LRU eviction check',
      );

      resources.readNative = null;
      // Eviction may have restored RAM. Do not decide cold admission from
      // the sample taken before eviction, and do not infer weight usage from RSS.
      var admissionSample = scopedVulkan(sample)
          ? await resources.sampleAfterPending() : sample;
      final modelBytes = scopedVulkan(admissionSample)
          ? File(modelPath).lengthSync() : 0;
      var selectedGpuLayers = desiredGpuLayers;
      var adaptivePartial = false;
      List<int>? adaptiveBlockBytes;
      _AdaptiveModelIdentity? adaptiveIdentity;
      // Ordinary requests keep the production partial cap. An explicitly
      // consented bounded cold probe uses the same verified block budget.
      // Raw experiments, warmup and benchmark profiles stay independent.
      final coldRefusal = AndroidVulkanMemoryAdmission.coldRefusal(admissionSample,
          modelBytes: modelBytes, requestedGpuLayers: desiredGpuLayers,
          backend: backend);
      final mayAdapt = cancellationToken != null &&
          ((allowAdaptive && coldRefusal?.reason == 'cold_headroom' &&
              AndroidVulkanMemoryAdmission.freshForegroundRefusal(admissionSample) == null) ||
          (boundedPartialProbe && scopedVulkan(admissionSample) &&
              (coldRefusal == null || coldRefusal.reason == 'cold_headroom') &&
              AndroidVulkanMemoryAdmission.boundedProbeResidentRefusal(admissionSample) == null));
      if (mayAdapt && cancellationToken?.isCancelled != true) {
        final before = await _AdaptiveModelIdentity.observe(modelPath);
        final layout = before == null ? null :
            await WindowsGgufBlockSizes.readDetailed(before.canonicalPath);
        // Reading metadata may take time and RAM can change during that wait.
        admissionSample = await resources.sampleAfterPending();
        final after = await _AdaptiveModelIdentity.observe(modelPath);
        // Check canonical path, timestamps and size. This detects ordinary
        // replacement during the parse; it is not an OS descriptor lease.
        final identityStable = before != null && before.matches(after);
        _log('[RESOURCE_ADAPTIVE_VULKAN] layout=${layout?.reason ?? 'identity_unknown'} '
            'identity_stable=$identityStable '
            'available_bytes=${admissionSample?.availableBytes ?? -1}');
        if (!identityStable) {
          throw const AndroidVulkanMemoryRefusal('partial_identity_changed',
              'Il file modello è cambiato durante la preparazione Vulkan.');
        }
        if (boundedPartialProbe && (_owner._appBackgrounded ||
            _owner._inVerificationScope || _owner.benchmarkGpuLayersOverride != null)) {
          throw const AndroidVulkanMemoryRefusal('probe_scope_refused',
              'Prova Vulkan adattativa non più in primo piano.');
        }
        if (layout?.layout?.modelBytes == modelBytes &&
            !_owner._appBackgrounded) {
          adaptiveBlockBytes = layout!.layout!.blockBytes;
          adaptiveIdentity = after;
        }
      }
      int created = await AndroidVulkanMemoryAdmission.admitCold(
        admissionSample, modelBytes: modelBytes,
        requestedGpuLayers: desiredGpuLayers, backend: backend,
        isCancelled: () => cancellationToken?.isCancelled == true,
        experiment: experiment, modelId: modelId, modelPath: modelPath,
        ordinaryProductionRequest: allowAdaptive,
        adaptiveBlockBytes: adaptiveBlockBytes,
        selectPartial: (plan) {
          adaptivePartial = true;
          adaptivePath = true;
          selectedGpuLayers = plan.layers;
          profile = plan.selectedProfile;
          _log('[RESOURCE_ADAPTIVE_VULKAN] action=${boundedPartialProbe ? 'probe' : 'partial'} '
              'requested_layers=$desiredGpuLayers selected_layers=$selectedGpuLayers '
              'weight_bytes=${plan.weightBytes} '
              'estimated_additional_bytes=${plan.estimatedAdditionalBytes}');
        },
        create: () {
          if (matchedFourThread && (_pendingShutdowns.isNotEmpty ||
              _owner._nativeSessionsByModel.isNotEmpty || _owner._appBackgrounded ||
              _owner._inVerificationScope || _owner.benchmarkGpuLayersOverride != null ||
              cancellationToken?.isCancelled == true)) {
            throw const AndroidVulkanMemoryRefusal('matched_probe_scope_refused',
                'Confronto 4 thread non più isolato. Nessuna prova eseguita.');
          }
          _log('[RESOURCE_PROFILE] reason=${profile.reason} '
              'n_ctx=${profile.context} n_batch=${profile.batch} n_ubatch=${profile.microBatch}');
          _log('[GPU_INIT] path=$modelPath requested_gpu_layers=$desiredGpuLayers');
          _log('[LOCAL_EXECUTION_CONFIG] mode=${selectedGpuLayers > 0 ? 'vulkan' : 'cpu_baseline'} '
              'gpu_layers=$selectedGpuLayers n_ctx=${profile.context} n_batch=${profile.batch}');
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
            nGpuLayers: selectedGpuLayers,
            nThreads: matchedFourThread ? 4 : null,
            requireVulkan: experiment != null || adaptivePartial,
            nCtx: profile.context,
            nBatch: profile.batch,
            nMicroBatch: profile.microBatch,
          ).catchError((Object error, StackTrace stackTrace) {
            if (adaptivePartial) {
              _log('[RESOURCE_ADAPTIVE_VULKAN] action=create_failed');
              throw const AndroidVulkanMemoryRefusal('partial_create_failed',
                  'Impossibile inizializzare Vulkan parziale.');
            }
            Error.throwWithStackTrace(error, stackTrace);
          });
        },
      );
      if (adaptivePartial && created <= 0) {
        // A failed bounded GPU attempt is not evidence that a different
        // engine fits the same memory budget. Do not silently retry CPU/cloud.
        throw const AndroidVulkanMemoryRefusal('partial_create_failed',
            'Impossibile inizializzare Vulkan parziale. '
            'Riprova o scegli un modello più leggero.');
      }
      if (adaptivePartial && created > 0) {
        // Strict native creation verifies a real GPU weight buffer; retain
        // the exact handle before validating reported layers and cleaning up.
        _owner._nativeSessionId = created;
        _owner._nativeSessionsByModel[modelPath] = created;
        _adaptiveSessions[created] = adaptiveIdentity;
        adaptiveHandle = created;
        final loadedIdentity = await _AdaptiveModelIdentity.observe(modelPath);
        if (adaptiveIdentity?.matches(loadedIdentity) != true) {
          await shutdownNativeSessionGracefully(bindings, created,
              reason: 'adaptive_model_identity_changed_during_load', modelPath: modelPath);
          throw const AndroidVulkanMemoryRefusal('partial_identity_changed',
              'Il file modello è cambiato durante il caricamento Vulkan.');
        }
        final actualLayers = bindings.sessionMetrics(created)['gpu_layers'] ?? -1;
        if (actualLayers <= 0 || actualLayers > selectedGpuLayers) {
          await shutdownNativeSessionGracefully(bindings, created,
              reason: 'adaptive_vulkan_offload_unverified', modelPath: modelPath);
          throw const AndroidVulkanMemoryRefusal('partial_offload_unverified',
              'Offload Vulkan parziale non verificabile.');
        }
        if (matchedFourThread) {
          final geometry = bindings.sessionMetrics(created);
          final threads = bindings.probeThreadMetrics(created);
          if (actualLayers != 5 || !AndroidVulkanExperimentPermit.matchesFourThreadGeometry(geometry, threads)) {
            await shutdownNativeSessionGracefully(bindings, created,
                reason: 'matched_probe_geometry_mismatch', modelPath: modelPath);
            throw const AndroidVulkanMemoryRefusal('matched_probe_geometry_refused',
                'La geometria effettiva non corrisponde al confronto. Nessuna generazione avviata.');
          }
          _log('[NATIVE_MATCHED_PREFILL_GEOMETRY] requested_gpu_layers=$desiredGpuLayers '
              'selected_gpu_layers=$selectedGpuLayers actual_gpu_layers=$actualLayers '
              'threads=${threads['threads']} batch_threads=${threads['batch_threads']} '
              'n_ctx=1536 n_batch=128 n_ubatch=16');
        }
        if (boundedPartialProbe) experiment!.actualGpuLayers = actualLayers;
        _log('[RESOURCE_ADAPTIVE_VULKAN] action=loaded '
            'selected_layers=$selectedGpuLayers actual_layers=$actualLayers '
            'actual_context=${bindings.sessionMetrics(created)['context']}');
      }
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
        '[NATIVE_SESSION_LOAD_OFF_UI_END] modelId=${modelId ?? 'unknown'} model_path=$modelPath session=$created gpu_layers=$selectedGpuLayers',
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
          '[FFI_CREATE_SESSION_RETURN] returned_session_id=$created path=$modelPath gpu_layers=$selectedGpuLayers');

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
        experiment?.observeProbeSample(postLoad);
        await AndroidVulkanMemoryAdmission.ensureResident(postLoad,
            experiment: experiment != null, boundedPartialProbe: boundedPartialProbe,
            release: () async {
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
      if (adaptivePath && e is! AndroidVulkanMemoryRefusal &&
          e is! AndroidVulkanAdmissionCancelled) {
        // Never translate a metrics/cleanup failure after partial allocation
        // into a generic provider error which might start another engine.
        final handle = adaptiveHandle;
        if (handle != null && _adaptiveSessions.containsKey(handle)) {
          ResourceMonitor.instance.readNative = null;
          try {
            await shutdownNativeSessionGracefully(bindings, handle,
                reason: 'adaptive_runtime_error', modelPath: modelPath);
          } on Object {
            // Graceful shutdown records pending ownership before releasing.
            _log('[RESOURCE_ADAPTIVE_VULKAN] action=cleanup_pending');
          }
        }
        throw const AndroidVulkanMemoryRefusal('partial_runtime_failed',
            'Sessione Vulkan parziale non verificabile o non chiusa in sicurezza.');
      }
      rethrow;
    }
  }

  void releaseNativeSessionByModelPath(
    LlamaBridgeBindings bindings,
    String modelPath, {
    required String reason,
  }) {
    _owner._sessionStateIsolator.invalidateWarmPrefix();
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

    final evictedWasAdaptive = _adaptiveSessions.containsKey(evictedSessionId);
    try {
      await shutdownNativeSessionGracefully(
        bindings,
        evictedSessionId,
        reason: 'lru_model_switch',
        modelPath: evictedModelPath,
      );
    } on Object {
      if (evictedWasAdaptive) {
        throw const AndroidVulkanMemoryRefusal('partial_cleanup_pending',
            'Sessione Vulkan parziale precedente non chiusa in sicurezza.');
      }
      rethrow;
    }

    final cachedAfterShutdown = _owner._nativeSessionsByModel[evictedModelPath];
    if (cachedAfterShutdown == evictedSessionId) {
      if (evictedWasAdaptive) {
        throw const AndroidVulkanMemoryRefusal('partial_cleanup_pending',
            'Sessione Vulkan parziale precedente non chiusa in sicurezza.');
      }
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
    _owner._sessionStateIsolator.invalidateWarmPrefix();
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
      _adaptiveSessions.remove(sessionId);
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