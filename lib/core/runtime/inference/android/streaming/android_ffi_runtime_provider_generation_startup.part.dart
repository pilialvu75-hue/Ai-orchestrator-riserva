part of '../../runtime_core.dart';

class _StreamFlowControlState {
  final nativeCancellation = AndroidNativeStreamCancellation();
  static const memoryPressureMessage =
      'Generazione fermata per pressione sulla memoria. Riprova quando la RAM è disponibile.';
  bool memoryCancellationSent = false;
  String memoryCancellationReason = 'critical_memory';
  String memoryCancellationMessage = memoryPressureMessage;
  bool protectVulkanResident = false;
  bool nativeSessionRouteKnown = false;
  bool firstFfiInvocationAttempted = false;
  bool firstFfiInvocationCompleted = false;
  AndroidVulkanExperimentPermit? experiment;
  StockQwenWarmPrefixPlan? warmPrefixPlan;
  StockQwenWarmPrefixMemo? completedWarmPrefix;
  int? warmPrefixEpoch;
}

class _GenerationStartupState {
  _GenerationStartupState({
    required this.controller,
    required this.cancellationToken,
    required this.bindings,
    required this.sessionId,
    required this.modelId,
    required this.modelPath,
    required this.isForensicSelfTest,
    required this.dartThreadId,
    required this.firstTokenDeadline,
    required this.maxTokens,
    required this.promptTokens,
    required this.nativeSessionId,
    required this.prompt,
    required this.promptNativePtr,
    required this.freePromptNativePtr,
  });

  final StreamController<InferenceResponse> controller;
  final CancellationToken cancellationToken;
  final LlamaBridgeBindings bindings;
  final String sessionId;
  final String modelId;
  final String modelPath;
  final bool isForensicSelfTest;
  final int dartThreadId;
  final Duration firstTokenDeadline;
  final int maxTokens;
  final int promptTokens;
  final int nativeSessionId;
  final String prompt;
  final Pointer<Utf8> promptNativePtr;
  final void Function() freePromptNativePtr;
}
extension AndroidFfiRuntimeGenerationStartupExtension on AndroidFfiRuntimeProvider {
  Future<_GenerationStartupState?> _prepareGenerationStartup({
    required StreamController<InferenceResponse> controller,
    required InferenceRequest request,
    required CancellationToken cancellationToken,
    required _StreamFlowControlState flowState,
    required String sessionId,
    required String? modelId,
    required String? modelPath,
    required bool isForensicSelfTest,
    required int dartThreadId,
  }) async {
    // This arm is consumed before any asynchronous model validation. Other
    // sessions (including Live) cannot claim it.
    final stockFourThreadArm = request.stockLocalWarmPrefix &&
        request.routeDirective == InferenceRouteDirective.localOnly &&
        !isForensicSelfTest && !_inVerificationScope && flowState.experiment == null
        ? StockLocalChatOrigin.takeFourThread(sessionId)
        : null;
    final stockFourThreadPilot = stockFourThreadArm != null;
    final priorWarmPrefix = _sessionStateIsolator.takeWarmPrefix();
    final warmPrefixEpoch = _sessionStateIsolator.warmPrefixEpoch;
    final resolvedModelPath = modelPath == null || modelPath.trim().isEmpty
        ? modelPath
        : await _resolveHybridModelPath(modelPath);
    AndroidFfiRuntimeProvider._log(
      '[CONTEXT] session=$sessionId lines=${request.context.length}'
      ' system_prompt=${(request.systemPrompt ?? '').trim().isNotEmpty}',
    );
    AndroidFfiRuntimeProvider._log(
      '[MODEL_PATH] modelId=$modelId path=${resolvedModelPath ?? "(null)"}'
      ' runtimeMode=android_ffi',
    );
    if (modelPath != null &&
        resolvedModelPath != null &&
        modelPath.trim() != resolvedModelPath.trim()) {
      AndroidFfiRuntimeProvider._log( '[MODEL_PATH_RESOLVED] original=${_normalizePathForLogs(modelPath)} resolved=${_normalizePathForLogs(resolvedModelPath)}', );
    }
    if (resolvedModelPath == null ||
        resolvedModelPath.isEmpty || modelId == null ||
        modelId.trim().isEmpty) {
      _classifyFirstTokenTermination(
        flowState: flowState,
        reason: 'request_validation_missing_path_or_id',
        boundary: 'request_validation',
      );
      AndroidFfiRuntimeProvider._log('[FFI_BRANCH] session=$sessionId name=request_validation_missing_path_or_id');
      AndroidFfiRuntimeProvider._log('[MODEL_PATH] ABORT: path or modelId is null/empty');
      AndroidFfiRuntimeProvider._log('[TERMINAL_STATE] state=modelMissing reason=missing_path_or_id');
      _updateRuntimeStatus(
        LocalRuntimeStatus.modelMissing,
        message: 'No validated local model is selected.',
      );
      await _fatalEarlyExit(
        flowState: flowState,
        controller: controller,
        sessionId: sessionId,
        branch: 'request_validation_missing_path_or_id',
        reason: 'Missing local model path.',
        stage: 'request_validation',
      );
      return null;
    }
    final modelFile = File(resolvedModelPath);
    final modelExists = modelFile.existsSync();
    int observedFileBytes = -1;
    AndroidFfiRuntimeProvider._log('[MODEL_EXISTS] path=$resolvedModelPath exists=$modelExists');
    if (modelExists) {
      int modelSizeBytes = -1;
      bool modelReadable = false;
      try {
        modelSizeBytes = modelFile.lengthSync();
        observedFileBytes = modelSizeBytes;
        modelReadable = modelSizeBytes > 0;
      } catch (e) {
        modelReadable = false;
      }
      AndroidFfiRuntimeProvider._log('[MODEL_SIZE] path=$resolvedModelPath size_bytes=$modelSizeBytes');
      AndroidFfiRuntimeProvider._log('[MODEL_READABLE] path=$resolvedModelPath readable=$modelReadable');
    } else {
      AndroidFfiRuntimeProvider._log('[MODEL_SIZE] path=$resolvedModelPath size_bytes=N/A (file not found)');
      AndroidFfiRuntimeProvider._log('[MODEL_READABLE] path=$resolvedModelPath readable=false (file not found)');
    }
    if (!_androidSafeModelIds.contains(modelId) && !_isImportedModelSafeForAndroid(modelId)) {
      if (_isDeveloperMode) {
        AndroidFfiRuntimeProvider._log(
          '[VALIDATION] developer_mode=true: modelId=$modelId is not in the '
          'validated set – unsupported quantization or architecture possible. '
          'Proceeding with experimental inference.',
        );
        _updateRuntimeStatus(
          LocalRuntimeStatus.runtimeUnavailable,
          message: '[DEVELOPER MODE] $modelId is experimental – compatibility not guaranteed.',
        );
        AndroidFfiRuntimeProvider._log('[FFI_RUNTIME_UNAVAILABLE_REASON] session=$sessionId reason=developer_mode_unvalidated_model modelId=$modelId');
      } else {
        _classifyFirstTokenTermination(
          flowState: flowState,
          reason: 'unsupported_model_guard',
          boundary: 'model_guard',
        );
        AndroidFfiRuntimeProvider._log('[FFI_BRANCH] session=$sessionId name=unsupported_model_guard');
        const unsupportedAndroidModelMessage =
            'Selected model is not enabled for Android local runtime. '
            'Use a supported GGUF model (Llama, DeepSeek, Qwen, Gemma, Phi-3, Mistral) '
            'or enable Developer Mode in Settings.';
        AndroidFfiRuntimeProvider._log('[TERMINAL_STATE] state=failed reason=unsupported_model modelId=$modelId');
        _updateRuntimeStatus(
          LocalRuntimeStatus.failed,
          message: unsupportedAndroidModelMessage,
        );
        await _fatalEarlyExit(
          flowState: flowState,
          controller: controller,
          sessionId: sessionId,
          branch: 'unsupported_model_guard',
          reason: unsupportedAndroidModelMessage,
          stage: 'model_guard',
          details: 'modelId=$modelId',
        );
        return null;
      }
    }
    AndroidFfiRuntimeProvider._log('[MODEL_VALIDATION_BEGIN] session=$sessionId task=model_validation');
    String? modelValidationError;
    try {
      modelValidationError =
          AndroidFfiRuntimeProvider._validateModelFileForRuntime(resolvedModelPath);
      AndroidFfiRuntimeProvider._log('[MODEL_VALIDATION_OK] session=$sessionId task=model_validation');
    } catch (error, stackTrace) {
      _classifyFirstTokenTermination( flowState: flowState, reason: 'model_validation_failed_unexpected', boundary: 'model_validation', exception: true, );
      AndroidFfiRuntimeProvider._log('[MODEL_VALIDATION_FAIL] session=$sessionId task=model_validation error=$error');
      AndroidFfiRuntimeProvider._log('[FFI_EXCEPTION] session=$sessionId stage=model_validation stack=$stackTrace');
      await _fatalEarlyExit( flowState: flowState, controller: controller, sessionId: sessionId, branch: 'model_validation_failed_unexpected', reason: 'Model validation threw unexpectedly before first FFI call: $error', stage: 'model_validation', details: '$stackTrace', );
      return null;
    }
    if (modelValidationError != null) {
      _classifyFirstTokenTermination( flowState: flowState, reason: 'model_validation_failed', boundary: 'model_validation', );
      AndroidFfiRuntimeProvider._log('[FFI_BRANCH] session=$sessionId name=model_validation_failed');
      AndroidFfiRuntimeProvider._log('[GGUF] validation=failed path=$resolvedModelPath reason=$modelValidationError');
      AndroidFfiRuntimeProvider._log('[TERMINAL_STATE] state=failed reason=model_validation' ' path=$resolvedModelPath error=$modelValidationError');
      clearRuntimeVerification();
      _updateRuntimeStatus( LocalRuntimeStatus.failed, message: modelValidationError, );
      await _fatalEarlyExit( flowState: flowState, controller: controller, sessionId: sessionId, branch: 'model_validation_failed', reason: modelValidationError, stage: 'model_validation', );
      return null;
    }
    AndroidFfiRuntimeProvider._log('[GGUF] validation=ok path=$resolvedModelPath');
    // The first real generation already loads and validates the native session.
    // Do not run and tear down a synthetic generation before the user's request.
    // Explicit runtime self-tests continue through streamVerificationInference.
    AndroidFfiRuntimeProvider._log(
      '[WARMUP] skip session=$sessionId reason=real_request_owns_first_generation',
    );
    if (!_ensureLibraryLoaded()) {
      _classifyFirstTokenTermination( flowState: flowState, reason: 'library_load_failed', boundary: 'library_load', );
      AndroidFfiRuntimeProvider._log('[FFI_BRANCH] session=$sessionId name=library_load_failed');
      AndroidFfiRuntimeProvider._log('[TERMINAL_STATE] state=ffiMissing reason=library_load_failed');
      clearRuntimeVerification();
      _updateRuntimeStatus( LocalRuntimeStatus.ffiMissing, message: 'libllama_bridge.so is missing for this Android build.', );
      await _fatalEarlyExit( flowState: flowState, controller: controller, sessionId: sessionId, branch: 'library_load_failed', reason: 'Local AI runtime library (libllama_bridge.so) not found.', stage: 'library_load', );
      return null;
    }
    final bindings = _bindings!;
    final requestedGpuLayers = this.requestedGpuLayers;
    final gpuBackendName = bindings.gpuBackendName();
    final gpuBackendReason = bindings.gpuBackendReason();
    if (stockFourThreadPilot &&
        (stockFourThreadArm?.matchesRequest(request, modelId, resolvedModelPath,
            StockLocalChatOrigin.historyRevision) != true ||
         isForensicSelfTest || _inVerificationScope || _appBackgrounded ||
         benchmarkGpuLayersOverride != null || flowState.experiment != null ||
         gpuBackendName != 'VULKAN' || requestedGpuLayers != 50 ||
         !bindings.supportsStockFourThreadPilot)) {
      AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
          stage: 'memory_admission',
          // Explicit pilot refusal is local-only; never retry/fall back.
          message: 'Prova 4 thread non applicabile a questa richiesta. Nessuna generazione avviata; puoi inviarla di nuovo normalmente.');
      return null;
    }
    AndroidFfiRuntimeProvider._log(
      '[GPU_BEGIN] session=$sessionId requested_layers=${requestedGpuLayers} modelId=$modelId',
    );
    AndroidFfiRuntimeProvider._log(
      '[GPU_DEVICE_FOUND] backend=$gpuBackendName',
    );
    AndroidFfiRuntimeProvider._log(
      '[GPU_BACKEND] type=$gpuBackendName $gpuBackendReason',
    );
    AndroidFfiRuntimeProvider._log(
      '[GPU_SELECTED] backend=$gpuBackendName requested_layers=${requestedGpuLayers}',
    );
    AndroidFfiRuntimeProvider._log(
      '[GPU_MEMORY] backend=$gpuBackendName model_path=$resolvedModelPath',
    );
    AndroidFfiRuntimeProvider._log(
      '[GPU_THREADS] backend=$gpuBackendName n_threads=${LlamaNativeDefaults.nThreads}',
    );
    if (gpuBackendName == 'CPU_FALLBACK') {
      AndroidFfiRuntimeProvider._log(
        '[GPU_CPU_FALLBACK] backend=$gpuBackendName ${gpuBackendReason.trim()}',
      );
    }
    _updateRuntimeStatus( LocalRuntimeStatus.loading, message: 'Loading model: $modelId', resetProgress: true, );
    await Future<void>.delayed(Duration.zero);
    AndroidFfiRuntimeProvider._logAi('creating native session...');
    AndroidFfiRuntimeProvider._log('[NATIVE_MODEL_LOAD_BEGIN] path=$resolvedModelPath modelId=$modelId' ' n_ctx=${LlamaNativeDefaults.nCtx} n_threads=${LlamaNativeDefaults.nThreads}' ' gpu_layers=${requestedGpuLayers}');
    int nativeSessionId;
    AndroidVulkanAdaptiveHandshake? adaptiveHandshake;
    try {
      _setPhase(RuntimePhase.tokenizing);
      AndroidFfiRuntimeProvider._log('[FIRST_FFI_CALL_BEGIN] stage=session_create phase=$_currentFfiPhase');
      AndroidFfiRuntimeProvider._log('[FFI_PRE_CREATE_SESSION] session=$sessionId path=$resolvedModelPath');
      AndroidFfiRuntimeProvider._log( '[FORENSIC_BEFORE_CREATE_SESSION] sessionId=$sessionId modelId=$modelId modelPath=$resolvedModelPath', );
      AndroidFfiRuntimeProvider._log( '[FIRST_TOKEN_SESSION_CREATE_BEGIN] attemptId=${_currentFirstTokenAttemptId ?? 'unknown'}' ' sessionId=$sessionId modelId=$modelId', );
      flowState.firstFfiInvocationAttempted = true;
      AndroidFfiRuntimeProvider._log('[FFI_CREATE_SESSION] path=$resolvedModelPath execution=worker_isolate');
      nativeSessionId = await _ensureNativeSession(
        bindings,
        resolvedModelPath,
        modelId: modelId,
        cancellationToken: cancellationToken,
        experiment: flowState.experiment,
        ordinaryProductionRequest: !isForensicSelfTest && !_inVerificationScope,
      );
      flowState.firstFfiInvocationCompleted = true;
      AndroidFfiRuntimeProvider._log( '[FORENSIC_AFTER_CREATE_SESSION] nativeSessionId=$nativeSessionId', );
      AndroidFfiRuntimeProvider._log( '[FIRST_TOKEN_SESSION_CREATE_END] attemptId=${_currentFirstTokenAttemptId ?? 'unknown'}' ' sessionId=$sessionId nativeSessionId=$nativeSessionId', );
      AndroidFfiRuntimeProvider._log('[FFI_POST_CREATE_SESSION] session=$sessionId native_session=$nativeSessionId');
      // Acquisition has already tracked this exact adaptive handle. An
      // immediate inactive/invalid/throwing metric receipt must be classified
      // by the memory-admission catch below, never as generic session_create.
      // Keep ordinary full, verification and benchmark handshakes unchanged.
      if (_nativeSessionSubsystem.isAdaptiveSession(nativeSessionId) &&
          !cancellationToken.isCancelled) {
        adaptiveHandshake = await AndroidVulkanAdaptiveHandshake.verify(
          active: () => bindings.sessionIsActive(nativeSessionId),
          metrics: () => bindings.sessionMetrics(nativeSessionId),
          minimumContext: LlamaNativeDefaults.promptTokenSafetyMargin,
          release: () async {
            ResourceMonitor.instance.readNative = null;
            await _nativeSessionSubsystem.shutdownNativeSessionGracefully(
              bindings, nativeSessionId, reason: 'adaptive_startup_handshake',
              modelPath: resolvedModelPath,
            );
          },
        );
      }
    } on AndroidVulkanAdmissionCancelled {
      _classifyFirstTokenTermination(flowState: flowState,
          reason: 'cancelled_before_memory_admission', boundary: 'memory_admission');
      _updateRuntimeStatus(flowState.memoryCancellationSent
          ? LocalRuntimeStatus.failed : LocalRuntimeStatus.ready,
          message: flowState.memoryCancellationSent ? flowState.memoryCancellationMessage
              : 'Richiesta annullata prima della preparazione Vulkan.');
      if (!controller.isClosed) await controller.close();
      return null;
    } on AndroidVulkanMemoryRefusal catch (refusal) {
      _classifyFirstTokenTermination(flowState: flowState,
          reason: refusal.reason, boundary: 'memory_admission');
      AndroidFfiRuntimeProvider._log(
          '[RESOURCE_GUARD] action=defer reason=${refusal.reason}');
      _setPhase(RuntimePhase.failed);
      _updateRuntimeStatus(LocalRuntimeStatus.failed, message: refusal.message);
      if (!controller.isClosed) {
        AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
            stage: 'memory_admission', message: refusal.message);
      }
      return null;
    } catch (error) {
      _classifyFirstTokenTermination( flowState: flowState, reason: 'session_create_exception', boundary: 'session_create', exception: true, );
      AndroidFfiRuntimeProvider._log('[FFI_EXCEPTION] session=$sessionId stage=session_create error=$error');
      AndroidFfiRuntimeProvider._log('[SESSION_CREATE_FAIL] path=$resolvedModelPath exception=$error');
      AndroidFfiRuntimeProvider._log('[TERMINAL_STATE] state=failed reason=session_create_exception');
      _setPhase(RuntimePhase.failed);
      _updateRuntimeStatus( LocalRuntimeStatus.failed, message: 'Session create failed: $error', );
      AndroidFfiRuntimeProvider._finishWithRuntimeError( controller, stage: 'session_create', message: 'Session create failed.', details: error.toString(), );
      return null;
    }
    if (cancellationToken.isCancelled) {
      _classifyFirstTokenTermination(
        flowState: flowState,
        reason: 'cancelled_after_session_create',
        boundary: 'session_create',
      );
      AndroidFfiRuntimeProvider._log(
        '[FFI_BRANCH] session=$sessionId name=cancelled_after_session_create native_session=$nativeSessionId',
      );
      _updateRuntimeStatus(
        flowState.memoryCancellationSent
            ? LocalRuntimeStatus.failed : LocalRuntimeStatus.ready,
        message: flowState.memoryCancellationSent
            ? flowState.memoryCancellationMessage
            : 'Model loaded; request cancelled before generation.',
      );
      if (!controller.isClosed) {
        await controller.close();
      }
      return null;
    }
    AndroidFfiRuntimeProvider._log('[SESSION_CREATE_OK] session=$nativeSessionId path=$resolvedModelPath');
    AndroidFfiRuntimeProvider._log('[FFI_CREATE_SESSION_OK] session=$nativeSessionId path=$resolvedModelPath');
    final activeAfterCreate = adaptiveHandshake == null
        ? bindings.sessionIsActive(nativeSessionId) : 1;
    AndroidFfiRuntimeProvider._log('[NATIVE_MODEL_LOAD_RESULT] llb_session_is_active after create: $activeAfterCreate');
    if (nativeSessionId <= 0 || activeAfterCreate != 1) {
      _classifyFirstTokenTermination( flowState: flowState, reason: 'session_create_invalid_or_inactive', boundary: 'session_create', );
      AndroidFfiRuntimeProvider._log('[FFI_BRANCH] session=$sessionId name=session_create_invalid_or_inactive');
      final errMsg = AndroidFfiRuntimeProvider._safeLastError(bindings, nativeSessionId);
      AndroidFfiRuntimeProvider._log('[SESSION_CREATE_FAIL] code=$nativeSessionId error=$errMsg path=$resolvedModelPath');
      AndroidFfiRuntimeProvider._log('[TERMINAL_STATE] state=failed reason=session_create_error code=$nativeSessionId');
      _updateRuntimeStatus(LocalRuntimeStatus.failed, message: errMsg);
      AndroidFfiRuntimeProvider._finishWithRuntimeError( controller, stage: 'session_create', message: 'Failed to create runtime session.', details: 'Create failed with code $nativeSessionId: $errMsg', );
      return null;
    }
    if (adaptiveHandshake != null) {
      // The exact partial GPU receipt has been checked and remains scoped
      // even if the latest sample is delayed or temporarily unavailable.
      flowState.protectVulkanResident = true;
    } else {
      flowState.protectVulkanResident = AndroidVulkanMemoryAdmission.applies(
            ResourceMonitor.instance.latest, requestedGpuLayers: requestedGpuLayers,
            backend: gpuBackendName) &&
          bindings.sessionMetrics(nativeSessionId)['gpu_layers'] != 0;
    }
    flowState.nativeSessionRouteKnown = true;
    AndroidFfiRuntimeProvider._log('[NATIVE_MODEL_LOAD_SUCCESS] path=$resolvedModelPath modelId=$modelId' ' session=$nativeSessionId');
    // Private pathless evidence from the existing successful native-session
    // boundary, using the size already read above (no additional file I/O).
    if (observedFileBytes > 0) {
      AndroidFfiRuntimeProvider._log(LocalModelIdentityReceipt.nativeFile(
        runtimeAlias: modelId,
        fileName: p.basename(resolvedModelPath),
        observedBytes: observedFileBytes,
      ));
    }
    AndroidFfiRuntimeProvider._log('[NATIVE_CONTEXT_CREATE] path=$resolvedModelPath status=ok');
    AndroidFfiRuntimeProvider._logAi('native session ready');

    final actualContext = adaptiveHandshake?.context ??
        bindings.sessionMetrics(nativeSessionId)['context']!;
    if (actualContext <= LlamaNativeDefaults.promptTokenSafetyMargin) {
      throw StateError('Invalid native context capacity.');
    }
    final budgetRequestedMaxTokens = isForensicSelfTest
        ? 4
        : (request.maxTokens > 0
            ? request.maxTokens
            : AndroidFfiRuntimeProvider._defaultMaxTokens);
    final budgetGenerationReserve = budgetRequestedMaxTokens
        .clamp(1, minResourceGenerationLimit(actualContext))
        .toInt();
    var effectiveRequest = request;
    String composePromptForBudget(List<ChatTurn> contextTurns, {
      InferenceRequest? candidateRequest,
    }) {
      final composed = _composePrompt(
        candidateRequest ?? effectiveRequest,
        modelId: modelId,
        bypassNonessentialLayers: isForensicSelfTest,
        contextOverride: contextTurns,
        enforceLegacyContextBound: false,
        emitDiagnostics: false,
      );
      return SamplingMetadata.fromPrompt(composed).stripFrom(composed);
    }

    final systemPrompt = request.systemPrompt;
    if (!isForensicSelfTest && systemPrompt != null &&
        systemPrompt.contains('[WEB SEARCH RESULTS]\n')) {
      // Preserve a useful reply budget without increasing native context or
      // GPU memory. Fit the evidence against the actual loaded context.
      final minimumReply = budgetGenerationReserve.clamp(1, 256).toInt();
      final maxEvidencePrompt = actualContext - minimumReply -
          LlamaNativeDefaults.promptTokenSafetyMargin;
      final compacted = NativeWebEvidenceBudget.fit(
        systemPrompt: systemPrompt,
        maxPromptTokens: maxEvidencePrompt,
        countTokens: (candidate) => bindings.countTokens(
          nativeSessionId,
          composePromptForBudget(const <ChatTurn>[],
            candidateRequest: request.copyWith(systemPrompt: candidate)),
        ),
      );
      if (compacted != systemPrompt) {
        effectiveRequest = request.copyWith(systemPrompt: compacted);
        AndroidFfiRuntimeProvider._log(
          '[WEB_EVIDENCE_BUDGET] session=$sessionId action=compact'
          ' original_chars=${systemPrompt.length}'
          ' selected_chars=${compacted.length}'
          ' max_prompt_tokens=$maxEvidencePrompt',
        );
      }
    }
    StockQwenWarmPrefixPlan? warmPrefix;
    try {
      warmPrefix = StockQwenWarmPrefixPlan.prepare(
      eligible: request.stockLocalWarmPrefix &&
          request.stockLocalWarmPrefixRevision == StockLocalChatOrigin.historyRevision &&
          request.routeDirective == InferenceRouteDirective.localOnly &&
          !isForensicSelfTest && !_inVerificationScope &&
          !_appBackgrounded && benchmarkGpuLayersOverride == null &&
          flowState.experiment == null && !request.preserveMaxTokens &&
          request.liveResidentSessionKey == null &&
          request.trustedDocumentWebQuery == null && request.trustedCloudSourceEvidence == null &&
          request.projectId == null && request.taskId == null &&
          warmPrefixEpoch == _sessionStateIsolator.warmPrefixEpoch,
      nativeHandle: nativeSessionId, historyRevision: request.stockLocalWarmPrefixRevision ?? -1,
      sessionId: sessionId, modelId: modelId,
      modelPath: resolvedModelPath, rawPrompt: request.prompt,
      systemPrompt: request.systemPrompt ?? '', history: request.context,
      previous: priorWarmPrefix,
      );
    } on Object {
      warmPrefix = null;
    }
    final warmBudget = warmPrefix == null ? null : StockQwenWarmPrefixBudget.tryFit(
      warmPrefix, context: actualContext, requested: budgetGenerationReserve,
      safetyMargin: LlamaNativeDefaults.promptTokenSafetyMargin,
      countTokens: (candidate) => bindings.countTokens(nativeSessionId, candidate),
    );
    if (warmBudget != null) {
      flowState.warmPrefixPlan = warmPrefix;
      flowState.warmPrefixEpoch = warmPrefixEpoch;
    }
    final basePromptTokens = warmBudget?.baseTokens ?? bindings.countTokens(
      nativeSessionId, composePromptForBudget(const <ChatTurn>[]));
    final effectiveGenerationReserve = warmBudget?.reserve ?? NativeGenerationBudget.generationReserve(
      context: actualContext, promptTokens: basePromptTokens,
      requested: budgetGenerationReserve,
      safetyMargin: LlamaNativeDefaults.promptTokenSafetyMargin,
    );
    if (effectiveGenerationReserve == 0) {
      AndroidFfiRuntimeProvider._log(
        '[RUNTIME_FAILURE_DIAGNOSTIC] stage=prompt_budget'
        ' reason=base_prompt_exceeds_context runtime=android_ffi'
        ' context_capacity=$actualContext'
        ' prompt_tokens=$basePromptTokens'
        ' requested_max_tokens=$budgetRequestedMaxTokens'
        ' generation_reserve=$effectiveGenerationReserve'
        ' safety_margin=${LlamaNativeDefaults.promptTokenSafetyMargin}'
        ' trimmed_turns=0',
      );
      _updateRuntimeStatus(LocalRuntimeStatus.failed,
        message: 'Prompt exceeds the local context capacity.');
      AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
        stage: 'prompt_budget', message: 'Prompt exceeds the local context capacity.');
      return null;
    }
    final maxPromptTokens = actualContext - effectiveGenerationReserve -
        LlamaNativeDefaults.promptTokenSafetyMargin;

    final tokenBudget = warmBudget != null
        ? NativeTokenContextBudgetResult(contextTurns: request.context,
            promptTokens: warmBudget.fullTokens, trimmedTurns: 0, fitsRequestedBudget: true)
        : NativeTokenContextBudget.fit(
      contextTurns: request.context,
      maxPromptTokens: maxPromptTokens,
      composePrompt: composePromptForBudget,
      countTokens: (candidatePrompt) =>
          bindings.countTokens(nativeSessionId, candidatePrompt),
    );

    AndroidFfiRuntimeProvider._log(
      '[TOKEN_CONTEXT_BUDGET] session=$sessionId'
      ' prompt_tokens=${tokenBudget.promptTokens}'
      ' max_prompt_tokens=$maxPromptTokens'
      ' original_turns=${request.context.length}'
      ' selected_turns=${tokenBudget.contextTurns.length}'
      ' trimmed_turns=${tokenBudget.trimmedTurns}'
      ' generation_reserve=$effectiveGenerationReserve'
      ' safety_margin=${LlamaNativeDefaults.promptTokenSafetyMargin}'
      ' fits=${tokenBudget.fitsRequestedBudget}',
    );

    // Same loaded-tokenizer selection; the warm prefix bypasses the normal
    // template composer, so label it rather than inventing a rendered count.
    // This receipt has no raw session/model/path/handle or prompt data.
    AndroidFfiRuntimeProvider._log(tokenBudget.contextReceipt(
      originalTurns: request.context.length,
      maxPromptTokens: maxPromptTokens,
      generationReserve: effectiveGenerationReserve,
      safetyMargin: LlamaNativeDefaults.promptTokenSafetyMargin,
      stockWarmPrefix: warmBudget != null,
    ));

    if (!tokenBudget.fitsRequestedBudget || tokenBudget.promptTokens < 0) {
      AndroidFfiRuntimeProvider._log(
        '[RUNTIME_FAILURE_DIAGNOSTIC] stage=prompt_budget'
        ' reason=context_trim_exhausted runtime=android_ffi'
        ' context_capacity=$actualContext'
        ' prompt_tokens=${tokenBudget.promptTokens}'
        ' max_prompt_tokens=$maxPromptTokens'
        ' requested_max_tokens=$budgetRequestedMaxTokens'
        ' generation_reserve=$effectiveGenerationReserve'
        ' safety_margin=${LlamaNativeDefaults.promptTokenSafetyMargin}'
        ' trimmed_turns=${tokenBudget.trimmedTurns}',
      );
      _updateRuntimeStatus(LocalRuntimeStatus.failed,
        message: 'Prompt exceeds the local context capacity.');
      AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
        stage: 'prompt_budget', message: 'Prompt exceeds the local context capacity.');
      return null;
    }
    final composedPrompt = warmBudget?.renderedPrompt ?? _composePrompt(
      effectiveRequest,
      modelId: modelId,
      bypassNonessentialLayers: isForensicSelfTest,
      contextOverride: tokenBudget.contextTurns,
      enforceLegacyContextBound: false,
    );
    final samplingMetadata = SamplingMetadata.fromPrompt(composedPrompt);
    final prompt = samplingMetadata.stripFrom(composedPrompt);
    if (flowState.experiment?.matchedFourThreadProbe == true && !cancellationToken.isCancelled) {
      // The Dart budget counts the stripped template including its final
      // newline, while native generation trims ASCII whitespace at both ends.
      // Recount only this explicit comparison at the actual native boundary;
      // retain the original token budget and all normal capacity checks.
      final nativePrompt = AndroidVulkanExperimentPermit.matchedFourThreadNativePrompt(prompt);
      final nativeTokens = prompt.length == 424 && nativePrompt.length == 423 &&
          !cancellationToken.isCancelled
          ? bindings.countTokens(nativeSessionId, nativePrompt) : -1;
      if (!cancellationToken.isCancelled &&
          (!AndroidVulkanExperimentPermit.matchesFourThreadEffectivePrompt(
              prompt, nativePrompt, nativeTokens) ||
           request.context.isNotEmpty || (request.systemPrompt?.isNotEmpty ?? false))) {
        AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
            stage: 'matched_probe_incomparable',
            message: 'Confronto non compatibile: budget=${tokenBudget.promptTokens}, '
                'token effettivi=$nativeTokens, caratteri=${prompt.length}/${nativePrompt.length}. '
                'Nessuna generazione avviata.');
        return null;
      }
    }
    if (kDebugMode) {
      AndroidFfiRuntimeProvider._log(
        describeUtf8PayloadForensics(
          label: 'FORENSIC_DART_PROMPT',
          payload: prompt,
        ),
      );
    }
    AndroidFfiRuntimeProvider._log(
      '[SAMPLING_META] session=$sessionId'
      ' temp=${samplingMetadata.temperature ?? request.temperature}'
      ' top_p=${samplingMetadata.topP ?? LlamaNativeDefaults.topP}'
      ' repeat_penalty=${samplingMetadata.repeatPenalty ?? request.repeatPenalty}',
    );
    final promptWordEstimate = prompt
        .trim()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .length;
    if (promptWordEstimate <= 0) {
      _classifyFirstTokenTermination( flowState: flowState, reason: 'tokenizer_readiness_failed', boundary: 'tokenizer_readiness', );
      AndroidFfiRuntimeProvider._log('[FFI_BRANCH] session=$sessionId name=tokenizer_readiness_failed');
      _updateRuntimeStatus( LocalRuntimeStatus.failed, message: 'Tokenizer readiness check failed: prompt has no tokens.', );
      AndroidFfiRuntimeProvider._finishWithRuntimeError( controller, stage: 'tokenizer_readiness', message: 'Tokenizer readiness check failed before inference.', );
      return null;
    }
    _updateRuntimeStatus( LocalRuntimeStatus.tokenizing, message: 'Tokenizing...', resetProgress: true, );
    AndroidFfiRuntimeProvider._log('[TOKENIZER] status=begin prompt_chars=${prompt.length}');
    AndroidFfiRuntimeProvider._log( '[TOKEN_COUNT] prompt_word_estimate=$promptWordEstimate prompt_chars=${prompt.length}', );
    AndroidFfiRuntimeProvider._log('[TOKENIZER_OK] prompt_word_estimate=$promptWordEstimate');
    AndroidFfiRuntimeProvider._log( '[MODEL_EXECUTION] tokenization start prompt_chars=${prompt.length} prompt_word_estimate=$promptWordEstimate', );
    AndroidFfiRuntimeProvider._log( '[CONTEXT_SIZE] session=$sessionId context_lines=${request.context.length} system_chars=${(request.systemPrompt ?? '').length} prompt_chars=${request.prompt.length} composed_prompt_chars=${prompt.length}', );
    AndroidFfiRuntimeProvider._log('[KV_CACHE] layer=native status=managed_by_llama_bridge');
    AndroidFfiRuntimeProvider._log( '[PROMPT_EVAL] stage=start prompt_chars=${prompt.length} prompt_word_estimate=$promptWordEstimate', );
    final requestedMaxTokens = budgetRequestedMaxTokens;
    // The half-context target protects history during fitting; it is not a
    // hard output cap. Reuse remaining capacity without enlarging the KV cache
    // or discarding additional history. The native context guard stays active.
    final maxTokens = NativeGenerationBudget.generationReserve(
      context: actualContext,
      promptTokens: tokenBudget.promptTokens,
      requested: budgetRequestedMaxTokens.clamp(1, AndroidFfiRuntimeProvider._safeMaxTokens).toInt(),
      safetyMargin: LlamaNativeDefaults.promptTokenSafetyMargin,
    );
    final effectiveTemperature = isForensicSelfTest
        ? 0.1
        : (samplingMetadata.temperature ?? request.temperature);
    final effectiveTopK = isForensicSelfTest ? 1 : LlamaNativeDefaults.topK;
    final effectiveTopP = isForensicSelfTest
        ? 0.1
        : (samplingMetadata.topP ?? LlamaNativeDefaults.topP);
    final firstTokenDeadline = isForensicSelfTest
        ? AndroidFfiRuntimeProvider._verificationFirstTokenTimeout
        : InferenceLifecyclePolicy.androidFirstTokenTimeout(
            requestedOverride: request.firstTokenTimeoutOverride,
          );
    if (request.maxTokens > AndroidFfiRuntimeProvider._safeMaxTokens) {
      AndroidFfiRuntimeProvider._log(
        '[MODEL_EXECUTION] requested max_tokens=${request.maxTokens} exceeds safe limit, clamped to $maxTokens',
      );
    }
    // The active pressure listener checks this fresh sample before native
    // startGeneration. Do not start a prefill after cancellation during
    // prompt construction, or when shared Vulkan headroom is no longer safe.
    if (flowState.protectVulkanResident) {
      await ResourceMonitor.instance.sampleAfterPending();
      if (cancellationToken.isCancelled) {
        _classifyFirstTokenTermination(flowState: flowState,
            reason: flowState.memoryCancellationSent
                ? flowState.memoryCancellationReason : 'cancelled_before_start',
            boundary: 'start_generation_preflight');
        if (!controller.isClosed) await controller.close();
        return null;
      }
    }
    if (stockFourThreadPilot) {
      final reading = ResourceMonitor.instance.latest;
      final total = reading?.totalBytes;
      if (cancellationToken.isCancelled || _appBackgrounded || _inVerificationScope ||
          stockFourThreadArm?.matchesRequest(request, modelId, resolvedModelPath,
              StockLocalChatOrigin.historyRevision) != true ||
          total == null || total < 6 * 1024 * 1024 * 1024 ||
          total > AndroidVulkanMemoryAdmission.maxDeviceBytes ||
          !_nativeSessionSubsystem.isAdaptiveSession(nativeSessionId) ||
          !StockLocalFourThreadArm.matchesGeometry(bindings.sessionMetrics(nativeSessionId),
              bindings.probeThreadMetrics(nativeSessionId))) {
        AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
            stage: 'memory_admission',
            message: 'Prova 4 thread: il profilo reale non è 5 layer/1536/64/16. Nessuna generazione avviata; puoi inviarla di nuovo normalmente.');
        return null;
      }
    }
    final loadedCheck = bindings.sessionIsActive(nativeSessionId);
    AndroidFfiRuntimeProvider._log('[MODEL_EXECUTION] llb_session_is_active before start_generation: $loadedCheck');
    if (loadedCheck != 1) {
      _classifyFirstTokenTermination( flowState: flowState, reason: 'session_inactive_before_start', boundary: 'start_generation_preflight', );
      AndroidFfiRuntimeProvider._log('[FFI_BRANCH] session=$sessionId name=session_inactive_before_start');
      final nativeErr = AndroidFfiRuntimeProvider._safeLastError(bindings, nativeSessionId);
      _updateRuntimeStatus( LocalRuntimeStatus.failed, message: 'Session inactive (llb_session_is_active=$loadedCheck).', );
      AndroidFfiRuntimeProvider._finishWithRuntimeError( controller, stage: 'start_generation', message: 'Session is not active in the native runtime (llb_session_is_active=$loadedCheck).', details: nativeErr.isNotEmpty ? nativeErr : null, );
      return null;
    }
    AndroidFfiRuntimeProvider._log(
      '[FFI_START_GEN] entering startGeneration session=$nativeSessionId '
      'prompt_chars=${prompt.length} max_tokens=$maxTokens '
      'temperature=$effectiveTemperature',
    );
    AndroidFfiRuntimeProvider._log(
      '[GENERATION_START] session=$sessionId prompt_chars=${prompt.length}'
      ' max_tokens=$maxTokens temperature=$effectiveTemperature'
      ' n_threads=${LlamaNativeDefaults.nThreads}'
      ' n_threads_batch=${LlamaNativeDefaults.nThreadsBatch}'
      '${stockFourThreadPilot ? " requested_pilot_threads=4 requested_pilot_batch_threads=4" : ""}'
      " n_batch=${bindings.sessionMetrics(nativeSessionId)['batch']}"
      ' n_ctx=$actualContext'
      ' top_k=$effectiveTopK'
      ' top_p=$effectiveTopP',
    );
    if (stockFourThreadPilot && !controller.isClosed) {
      controller.add(InferenceResponse.notice(
        'Profilo compatibile: avvio della prova monouso 4 thread.', providerId: 'local'));
    }
    AndroidFfiRuntimeProvider._logAi('starting inference...');
    final promptNativePtr = prompt.toNativeUtf8(allocator: calloc);
    Pointer<Utf8>? promptNativePtrOrNull = promptNativePtr;
    void freePromptNativePtr() {
      final ptr = promptNativePtrOrNull;
      if (ptr != null) {
        calloc.free(ptr);
        promptNativePtrOrNull = null;
      }
    }
    int startResult;
    final startupWatch = Stopwatch()..start();
    try {
      _setPhase(RuntimePhase.startingGeneration);
      final nativeHandleHex = '0x${nativeSessionId.toUnsigned(64).toRadixString(16)}';
      final nativeHandleAddress =
          nativeSessionId > 0 ? Pointer<Void>.fromAddress(nativeSessionId).address : 0;
      final activeBeforeStart = bindings.sessionIsActive(nativeSessionId);
      AndroidFfiRuntimeProvider._log(
        '[FORENSIC_BEFORE_LLB_SESSION_START_GEN] modelId=$modelId modelPath=$resolvedModelPath'
        ' sessionId=$sessionId nativeSessionId=$nativeSessionId phase=$_currentFfiPhase'
        ' pointer_hex=$nativeHandleHex pointer_address=$nativeHandleAddress'
        ' session_active=$activeBeforeStart isolateHash=${AndroidFfiRuntimeProvider._currentThreadId()}'
        ' thread_id=$dartThreadId session_cache_size=${_nativeSessionsByModel.length}'
        ' prompt_pointer_hex=0x${promptNativePtr.address.toUnsigned(64).toRadixString(16)}'
        ' prompt_pointer_address=${promptNativePtr.address}',
      );
      AndroidFfiRuntimeProvider._log('[FFI_PRE_START] session=$sessionId native_session=$nativeSessionId');
      AndroidFfiRuntimeProvider._log('[FORENSIC_BEFORE_START_GENERATION] sessionId=$sessionId nativeSessionId=$nativeSessionId');
      AndroidFfiRuntimeProvider._log(
        '[FIRST_TOKEN_START_GENERATION_BEGIN] attemptId=${_currentFirstTokenAttemptId ?? 'unknown'}'
        ' sessionId=$sessionId nativeSessionId=$nativeSessionId',
      );
      startResult = await _runNativeCallWithTimeout<int>(
        stage: 'start_generation',
        timeout: AndroidFfiRuntimeProvider._startGenerationTimeout,
        call: () => bindings.startGeneration(
          nativeSessionId,
          promptNativePtr,
          maxTokens,
          effectiveTemperature,
          cacheScope: sessionId,
          stockFourThreadPilot: stockFourThreadPilot,
        ),
      );
      AndroidFfiRuntimeProvider._log('[FORENSIC_AFTER_START_GENERATION] sessionId=$sessionId nativeSessionId=$nativeSessionId startResult=$startResult');
      final activeAfterStart = bindings.sessionIsActive(nativeSessionId);
      AndroidFfiRuntimeProvider._log(
        '[FORENSIC_AFTER_LLB_SESSION_START_GEN] modelId=$modelId modelPath=$resolvedModelPath'
        ' sessionId=$sessionId nativeSessionId=$nativeSessionId startResult=$startResult'
        ' pointer_hex=$nativeHandleHex pointer_address=$nativeHandleAddress'
        ' session_active=$activeAfterStart isolateHash=${AndroidFfiRuntimeProvider._currentThreadId()}'
        ' thread_id=$dartThreadId session_cache_size=${_nativeSessionsByModel.length}'
        ' prompt_pointer_hex=0x${promptNativePtr.address.toUnsigned(64).toRadixString(16)}'
        ' prompt_pointer_address=${promptNativePtr.address}',
      );
      AndroidFfiRuntimeProvider._log(
        '[FIRST_TOKEN_START_GENERATION_END] attemptId=${_currentFirstTokenAttemptId ?? 'unknown'}'
        ' sessionId=$sessionId nativeSessionId=$nativeSessionId startResult=$startResult',
      );
      AndroidFfiRuntimeProvider._log(
        '[FFI_POST_START] session=$sessionId native_session=$nativeSessionId result=$startResult'
        ' elapsed_ms=${startupWatch.elapsedMilliseconds}',
      );
    } catch (error) {
      startupWatch.stop();
      freePromptNativePtr();
      _classifyFirstTokenTermination( flowState: flowState, reason: error is TimeoutException
          ? InferenceLifecycleTerminalReason.startGenerationTimeout.wireName
          : 'start_generation_exception', boundary: 'start_generation', exception: true, runtimeReset: true, );
      AndroidFfiRuntimeProvider._log('[FFI_EXCEPTION] session=$sessionId stage=start_generation error=$error');
      _setPhase(RuntimePhase.failed);
      final terminalReason = error is TimeoutException
          ? InferenceLifecycleTerminalReason.startGenerationTimeout.wireName
          : 'start_generation_exception';
      await _safeResetRuntime(bindings, reason: terminalReason);
      _updateRuntimeStatus(
        error is TimeoutException
            ? LocalRuntimeStatus.timedOut
            : LocalRuntimeStatus.failed,
        message: error is TimeoutException
            ? 'Native start_generation timed out.'
            : 'Native start_generation failed: $error',
      );
      if (error is TimeoutException) {
        AndroidFfiRuntimeProvider._log(
          '[FFI_TIMEOUT] session=$sessionId stage=start_generation'
          ' timeout_ms=${AndroidFfiRuntimeProvider._startGenerationTimeout.inMilliseconds}',
        );
        AndroidFfiRuntimeProvider._log(
          '[TERMINAL_STATE] state=timedOut reason=$terminalReason'
          ' boundary=start_generation',
        );
      }
      AndroidFfiRuntimeProvider._finishWithRuntimeError( controller, stage: 'start_generation', message: error is TimeoutException ? 'Native generation start timed out.' : 'Native generation start failed.', details: error.toString(), );
      return null;
    }
    startupWatch.stop();
    AndroidFfiRuntimeProvider._log('[MODEL_EXECUTION] llb_session_start_gen returned: $startResult');
    if (startupWatch.elapsed > AndroidFfiRuntimeProvider._startGenerationTimeout) {
      _classifyFirstTokenTermination( flowState: flowState, reason: InferenceLifecycleTerminalReason.startGenerationTimeout.wireName, boundary: 'start_generation_postcheck', runtimeReset: true, );
      AndroidFfiRuntimeProvider._log( '[FFI_TIMEOUT] session=$sessionId stage=start_generation_postcheck' ' timeout_ms=${AndroidFfiRuntimeProvider._startGenerationTimeout.inMilliseconds}', );
      freePromptNativePtr();
      _safeCancel(bindings, nativeSessionId);
      _setPhase(RuntimePhase.stalled);
      await _safeResetRuntime(bindings, reason: InferenceLifecycleTerminalReason.startGenerationTimeout.wireName);
      _updateRuntimeStatus( LocalRuntimeStatus.timedOut, message: 'Inference startup timed out after ${AndroidFfiRuntimeProvider._startGenerationTimeout.inSeconds}s.', );
      AndroidFfiRuntimeProvider._logAi('inference timeout');
      AndroidFfiRuntimeProvider._finishWithRuntimeError( controller, stage: 'start_generation', message: 'Inference startup timed out after ${AndroidFfiRuntimeProvider._startGenerationTimeout.inSeconds}s.', );
      return null;
    }
    if (startResult != 0) {
      _classifyFirstTokenTermination( flowState: flowState, reason: 'start_generation_failed_code', boundary: 'start_generation', runtimeReset: true, );
      AndroidFfiRuntimeProvider._log('[FFI_BRANCH] session=$sessionId name=start_generation_failed_code');
      freePromptNativePtr();
      _setPhase(RuntimePhase.failed);
      final err = AndroidFfiRuntimeProvider._safeLastError(bindings, nativeSessionId);
      await _safeResetRuntime(bindings, reason: 'start_generation_failed');
      _updateRuntimeStatus(LocalRuntimeStatus.failed, message: err);
      AndroidFfiRuntimeProvider._finishWithRuntimeError( controller, stage: 'start_generation', message: 'Failed to start generation.', details: err, );
      return null;
    }
    AndroidFfiRuntimeProvider._log('[WARMUP] inference_startup_ok session=$sessionId' ' startup_ms=${startupWatch.elapsed.inMilliseconds}');
    AndroidFfiRuntimeProvider._log( '[PROMPT_EVAL] stage=ready startup_ms=${startupWatch.elapsed.inMilliseconds}', );
    AndroidFfiRuntimeProvider._log(
      '[GPU_EXIT] backend=$gpuBackendName status=ready elapsed_ms=${startupWatch.elapsed.inMilliseconds}',
    );
    return _GenerationStartupState( controller: controller, cancellationToken: cancellationToken, bindings: bindings, sessionId: sessionId, modelId: modelId, modelPath: resolvedModelPath, isForensicSelfTest: isForensicSelfTest, dartThreadId: dartThreadId, firstTokenDeadline: firstTokenDeadline, maxTokens: maxTokens, promptTokens: tokenBudget.promptTokens, nativeSessionId: nativeSessionId, prompt: prompt, promptNativePtr: promptNativePtr, freePromptNativePtr: freePromptNativePtr, );
  }
}
