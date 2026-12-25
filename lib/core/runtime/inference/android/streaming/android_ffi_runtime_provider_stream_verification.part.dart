part of '../../runtime_core.dart';

extension AndroidFfiRuntimeStreamingVerificationExtension on AndroidFfiRuntimeProvider {
  TokenStream streamVerificationInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) {
    final effectiveGpuLayers = requestedGpuLayers;
    try {
      AndroidFfiRuntimeProvider._log(
        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1683 | Function: streamVerificationInference() | BEFORE entry',
      );
      final controller = StreamController<InferenceResponse>();
      
      // Utilizzo di runZonedGuarded speculare per bloccare i leak asincroni a livello di macro-task
      runZonedGuarded(() async {
        AndroidFfiRuntimeProvider._log(
          '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1688 | Function: streamVerificationInference() | BEFORE calling _runInferenceSerially()',
        );
        try {
          await _concurrencyManager.runInferenceSerially(() async {
            final resources = ResourceMonitor.instance;
            resources.retain();
            resources.addCriticalListener(cancellationToken.cancel);
            var protectVulkan = false;
            AndroidVulkanMemoryRefusal? memoryRefusal;
            final removeVulkanWatcher = resources.watchVulkanHeadroom(
              enabled: () => protectVulkan && !cancellationToken.isCancelled,
              onRefusal: (refusal) {
                memoryRefusal = refusal;
                cancellationToken.cancel();
              },
            );
            try {
            AndroidFfiRuntimeProvider._log(
              '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1693 | Function: streamVerificationInference() | BEFORE calling _runInVerificationScope()',
            );
            final verificationRawModelPath = request.modelPath;
            final verificationModelPath =
                verificationRawModelPath == null ||
                        verificationRawModelPath.trim().isEmpty
                    ? verificationRawModelPath
                    : await _resolveHybridModelPath(verificationRawModelPath);
            await _runInVerificationScope(
              modelPath: verificationModelPath,
              action: () async {
                // BLOCCO DI CONTENIMENTO CORE E TELEMETRIA FORENSE
                try {
                  final modelPath = verificationModelPath;
                  final modelId = request.modelId;
                  if (modelPath == null ||
                      modelPath.trim().isEmpty ||
                      modelId == null ||
                      modelId.trim().isEmpty) {
                    AndroidFfiRuntimeProvider._finishWithRuntimeError(
                      controller,
                      stage: 'verification_request_validation',
                      message: 'Missing local model path.',
                    );
                    verificationMonitor.update(
                      RuntimeVerificationPhase.failed,
                      message: 'Verification request missing model metadata.',
                    );
                    return;
                  }
                  if (!_ensureLibraryLoaded()) {
                    AndroidFfiRuntimeProvider._finishWithRuntimeError(
                      controller,
                      stage: 'verification_library_load',
                      message: 'Local AI runtime library (libllama_bridge.so) not found.',
                    );
                    verificationMonitor.update(
                      RuntimeVerificationPhase.failed,
                      message: 'libllama_bridge.so missing for current build.',
                    );
                    return;
                  }
                  final bindings = _bindings!;
                  verificationMonitor.update(
                    RuntimeVerificationPhase.loading,
                    message: 'Creating isolated verification session.',
                  );
                  // Verification deliberately owns a separate native session,
                  // but the synchronous GGUF load must still stay off the
                  // caller isolate. Do not route this through the production
                  // cache: this session is released in the verification
                  // finally block below.
                  // Serial execution does not release an idle cached model.
                  // Keep verification isolated without allocating a second
                  // native session alongside this provider's resident model.
                  if (!cancellationToken.isCancelled) {
                    await _nativeSessionSubsystem.prepareIsolatedVerification(
                      bindings,
                    );
                  }
                  final backend = bindings.gpuBackendName();
                  final initialSample = await resources.sample();
                  final sample = AndroidVulkanMemoryAdmission.applies(initialSample,
                          requestedGpuLayers: effectiveGpuLayers, backend: backend)
                      ? await resources.sampleAfterPending() : initialSample;
                  if (sample?.critical == true || cancellationToken.isCancelled) {
                    AndroidFfiRuntimeProvider._log('[RESOURCE_GUARD] action=defer reason=critical_memory');
                    AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
                        stage: 'verification_memory_guard', message: 'Verification deferred: memory pressure or cancellation.');
                    return;
                  }
                  final profile = ResourceProfile.select(
                    sample,
                    phi: modelId == 'phi3_5_mini' ||
                        modelPath.toLowerCase().contains('phi-3.5'),
                    requestedGpuLayers: effectiveGpuLayers,
                    memoryConstrained: resources.isMemoryConstrained(modelId),
                  );
                  final scopedVulkan = AndroidVulkanMemoryAdmission.applies(sample,
                      requestedGpuLayers: effectiveGpuLayers, backend: backend);
                  final int verificationSessionId;
                  try {
                    verificationSessionId = await AndroidVulkanMemoryAdmission.admitCold(
                      sample, modelBytes: scopedVulkan ? File(modelPath).lengthSync() : 0,
                      requestedGpuLayers: effectiveGpuLayers, backend: backend,
                      isCancelled: () => cancellationToken.isCancelled,
                      create: () => createNativeSessionOffUi(
                        modelPath,
                        nGpuLayers: effectiveGpuLayers,
                        nCtx: profile.context,
                        nBatch: profile.batch,
                        nMicroBatch: profile.microBatch,
                      ),
                    );
                  } on AndroidVulkanAdmissionCancelled {
                    AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
                        stage: 'verification_cancelled',
                        message: 'Verification cancelled before Vulkan allocation.',
                        state: InferenceTerminalState.cancelled);
                    verificationMonitor.update(RuntimeVerificationPhase.failed,
                        message: 'Verification cancelled.');
                    return;
                  } on AndroidVulkanMemoryRefusal catch (refusal) {
                    AndroidFfiRuntimeProvider._log(
                        '[RESOURCE_GUARD] action=defer reason=${refusal.reason}');
                    AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
                        stage: 'verification_memory_guard', message: refusal.message);
                    verificationMonitor.update(RuntimeVerificationPhase.failed,
                        message: refusal.message);
                    return;
                  }
                  if (verificationSessionId <= 0) {
                    final err = AndroidFfiRuntimeProvider._safeLastError(bindings, verificationSessionId);
                    AndroidFfiRuntimeProvider._finishWithRuntimeError(
                      controller,
                      stage: 'verification_session_create',
                      message: 'Verification session create failed.',
                      details: err,
                    );
                    verificationMonitor.update(
                      RuntimeVerificationPhase.failed,
                      message: 'Verification session create failed: $err',
                    );
                    clearRuntimeVerification();
                    return;
                  }
                  resources.readNative = () => bindings.sessionMetrics(verificationSessionId);
                  final tokenBufRaw = calloc<Uint8>(LlamaNativeDefaults.tokenBufferSize);
                  final tokenBuf = tokenBufRaw.cast<Utf8>();
                  var emittedTokens = 0;
                  final fullText = StringBuffer();
                  
                  final verificationPromptPtr =
                      request.prompt.toNativeUtf8(allocator: calloc);
                  Pointer<Utf8>? verificationPromptPtrOrNull = verificationPromptPtr;
                  void freeVerificationPromptPtr() {
                    final ptr = verificationPromptPtrOrNull;
                    if (ptr != null) {
                      calloc.free(ptr);
                      verificationPromptPtrOrNull = null;
                    }
                  }
                  try {
                    protectVulkan = scopedVulkan &&
                        bindings.sessionMetrics(verificationSessionId)['gpu_layers'] != 0;
                    if (protectVulkan) {
                      final loaded = await resources.sampleAfterPending();
                      final refusal = AndroidVulkanMemoryAdmission.residentRefusal(loaded);
                      if (refusal != null) {
                        AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
                            stage: 'verification_memory_guard', message: refusal.message);
                        verificationMonitor.update(RuntimeVerificationPhase.failed,
                            message: refusal.message);
                        return; // the existing finally releases the exact session
                      }
                    }
                    if (cancellationToken.isCancelled) {
                      AndroidFfiRuntimeProvider._finishWithRuntimeError(controller,
                          stage: 'verification_cancelled', message: 'Verification cancelled before generation.');
                      return;
                    }
                    final startResult = bindings.startGeneration(
                      verificationSessionId,
                      verificationPromptPtr,
                      request.maxTokens.clamp(1, AndroidFfiRuntimeProvider._safeMaxTokens),
                      request.temperature,
                    );
                    if (startResult != 0) {
                      freeVerificationPromptPtr();
                      final err = AndroidFfiRuntimeProvider._safeLastError(bindings, verificationSessionId);
                      AndroidFfiRuntimeProvider._finishWithRuntimeError(
                        controller,
                        stage: 'verification_start_generation',
                        message: 'Failed to start isolated runtime verification.',
                        details: err,
                      );
                      verificationMonitor.update(
                        RuntimeVerificationPhase.failed,
                        message: 'Verification start_generation failed: $err',
                      );
                      clearRuntimeVerification();
                      return;
                    }
                    verificationMonitor.update(
                      RuntimeVerificationPhase.running,
                      message: 'Verification inference running.',
                    );
                    final lifecycleClock = InferenceLifecycleClock();
                    var verificationFirstTokenReceived = false;
                    while (true) {
                      if (cancellationToken.isCancelled || controller.isClosed) {
                        freeVerificationPromptPtr();
                        _safeCancel(bindings, verificationSessionId);
                        if (!controller.isClosed) {
                          final refusal = memoryRefusal;
                          AndroidFfiRuntimeProvider._finishWithRuntimeError(
                            controller,
                            stage: refusal != null ? 'verification_memory_guard' : 'verification_cancelled',
                            message: refusal?.message ?? 'Verification cancelled.',
                            state: refusal == null ? InferenceTerminalState.cancelled : InferenceTerminalState.failed,
                          );
                        }
                        verificationMonitor.update(
                          RuntimeVerificationPhase.failed,
                          message: 'Verification cancelled.',
                        );
                        return;
                      }
                      if (!verificationFirstTokenReceived &&
                          lifecycleClock.firstContentTimedOut(
                            AndroidFfiRuntimeProvider._verificationFirstTokenTimeout,
                          )) {
                        freeVerificationPromptPtr();
                        _setPhase(RuntimePhase.stalled);
                        _safeCancel(bindings, verificationSessionId);
                        AndroidFfiRuntimeProvider._log(
                          '[TERMINAL_STATE] state=timedOut '
                          'reason=${InferenceLifecycleTerminalReason.firstTokenTimeout.wireName} '
                          'scope=verification elapsed_ms=${lifecycleClock.elapsed.inMilliseconds}',
                        );
                        AndroidFfiRuntimeProvider._finishWithRuntimeError(
                          controller,
                          stage: 'verification_first_token_timeout',
                          message: 'Runtime verification produced no first token.',
                          state: InferenceTerminalState.timeout,
                        );
                        verificationMonitor.update(
                          RuntimeVerificationPhase.failed,
                          message: 'Verification first-token deadline exceeded.',
                        );
                        clearRuntimeVerification();
                        return;
                      }

                      if (verificationFirstTokenReceived &&
                          lifecycleClock.progressTimedOut(
                            AndroidFfiRuntimeProvider._noTokenProgressTimeout,
                          )) {
                        freeVerificationPromptPtr();
                        _setPhase(RuntimePhase.stalled);
                        _safeCancel(bindings, verificationSessionId);
                        AndroidFfiRuntimeProvider._log(
                          '[TERMINAL_STATE] state=stalled '
                          'reason=${InferenceLifecycleTerminalReason.noProgressTimeout.wireName} '
                          'scope=verification idle_ms=${lifecycleClock.sinceLastProgress.inMilliseconds}',
                        );
                        AndroidFfiRuntimeProvider._finishWithRuntimeError(
                          controller,
                          stage: 'verification_no_progress_timeout',
                          message: 'Runtime verification token stream stalled.',
                          state: InferenceTerminalState.timeout,
                        );
                        verificationMonitor.update(
                          RuntimeVerificationPhase.failed,
                          message: 'Verification token progress stalled.',
                        );
                        clearRuntimeVerification();
                        return;
                      }
                      AndroidFfiRuntimeProvider._log(
                        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1813 | Function: streamVerificationInference() | BEFORE verification pollToken loop iteration',
                      );
                      final status = bindings.pollToken(verificationSessionId, tokenBuf);
                      AndroidFfiRuntimeProvider._log(
                        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1817 | Function: streamVerificationInference() | AFTER verification pollToken loop iteration status=$status',
                      );
                      if (status == 1) {
                        lifecycleClock.markProgress();
                        final piece = tokenBuf.toDartString();
                        final trimmedPiece = piece.trim();
                        if (_shouldIgnoreToken(trimmedPiece)) {
                          continue;
                        }
                        final sanitizedPiece = _sanitizeStructuralTemplateOutput(piece);
                        if (sanitizedPiece.trim().isEmpty) {
                          continue;
                        }
                        lifecycleClock.markProgress(content: true);
                        if (_isDeveloperMode) {
                          AndroidFfiRuntimeProvider._log('RAW_TOKEN: "${piece.replaceAll('\n', r'\n')}"');
                          AndroidFfiRuntimeProvider._log('SANITIZED_TOKEN: "${sanitizedPiece.replaceAll('\n', r'\n')}"');
                        }

                        if (!verificationFirstTokenReceived) {
                          freeVerificationPromptPtr();
                          verificationFirstTokenReceived = true;
                          _setPhase(RuntimePhase.streaming);
                        }
                        emittedTokens++;
                        fullText.write(sanitizedPiece);
                        _AndroidFfiRuntimeExecutionBoundary.emitTokenChunk(
                          controller,
                          text: sanitizedPiece,
                          model: modelId,
                        );
                        continue;
                      }
                      if (status == 2) {
                        freeVerificationPromptPtr();
                        _setPhase(RuntimePhase.completed);
                        break;
                      }
                      if (status == -1) {
                        freeVerificationPromptPtr();
                        _setPhase(RuntimePhase.failed);
                        final err = AndroidFfiRuntimeProvider._safeLastError(bindings, verificationSessionId);
                        AndroidFfiRuntimeProvider._finishWithRuntimeError(
                          controller,
                          stage: 'verification_poll_token',
                          message: 'Verification poll_token failed.',
                          details: err,
                        );
                        verificationMonitor.update(
                          RuntimeVerificationPhase.failed,
                          message: 'Verification poll_token failed: $err',
                        );
                        clearRuntimeVerification();
                        return;
                      }
                      if (status == -99) {
                        freeVerificationPromptPtr();
                        _setPhase(RuntimePhase.cancelled);
                        AndroidFfiRuntimeProvider._finishWithRuntimeError(
                          controller,
                          stage: 'verification_cancelled_native',
                          message: 'Verification cancelled by native runtime.',
                          state: InferenceTerminalState.cancelled,
                        );
                        verificationMonitor.update(
                          RuntimeVerificationPhase.failed,
                          message: 'Verification cancelled by native runtime.',
                        );
                        return;
                      }
                      await Future<void>.delayed(const Duration(milliseconds: 24));
                    }

                    recordVerificationSuccess(
                      modelPath: modelPath,
                      source: 'verification_scope',
                    );
                    verificationMonitor.update(
                      RuntimeVerificationPhase.passed,
                      message: 'Runtime verification passed.',
                    );
                    if (!controller.isClosed) {
                      final finalText = _flushStructuralTemplateOutput(fullText);
                      _AndroidFfiRuntimeExecutionBoundary.emitFinalChunk(
                        controller,
                        text: finalText.isEmpty ? '\u200B' : finalText,
                        tokensGenerated: emittedTokens,
                        model: modelId,
                      );
                      await controller.close();
                    }
                  } finally {
                    protectVulkan = false;
                    freeVerificationPromptPtr();
                    _discardStructuralTemplateOutput();
                    calloc.free(tokenBufRaw);
                    await _shutdownNativeSessionGracefully(
                      bindings,
                      verificationSessionId,
                      reason: 'verification_scope_cleanup',
                      modelPath: modelPath,
                    );
                    resources.readNative = null;
                  }
                } catch (e, st) {
                  // TERMINAL SINK INTERNO DI VERIFICA: Cattura, deidratazione e rimozione del leak degli oggetti
                  final verificationTrace = _dehydrateAndTraceError(e, st);
                  stderr.writeln('[VERIFICATION_SCOPE_FAULT_TERMINAL_SINK] Eccezione intercettata nel modulo di verifica.\n$verificationTrace');
                  
                  try {
                    if (!controller.isClosed) {
                      controller.addError('Verification runtime critical boundary suspension.');
                      scheduleMicrotask(() {
                        if (!controller.isClosed) {
                          controller.close();
                        }
                      });
                    }
                  } catch (sinkError) {
                    stderr.writeln('[VERIFICATION_SINK_FAIL] Fallimento definitivo nel controller di verifica: $sinkError');
                  }
                  
                  verificationMonitor.update(
                    RuntimeVerificationPhase.failed,
                    message: 'Verification scope exception sanitized.',
                  );
                }
              },
            );
            AndroidFfiRuntimeProvider._log(
              '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1922 | Function: streamVerificationInference() | AFTER calling _runInVerificationScope()',
            );
            } finally {
              resources.removeCriticalListener(cancellationToken.cancel);
              removeVulkanWatcher();
              resources.release();
            }
          });
          AndroidFfiRuntimeProvider._log(
            '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1926 | Function: streamVerificationInference() | AFTER calling _runInferenceSerially()',
          );
        } catch (e, st) {
          final trace = _dehydrateAndTraceError(e, st);
          stderr.writeln('[VERIFICATION_QUEUE_FAULT_TERMINAL_SINK] Eccezione intercettata a livello di coda di verifica.\n$trace');
        }
      }, (error, stack) {
        // TERMINAL SINK ESTERNO DI VERIFICA (ZONE BOUNDARY)
        final trace = _dehydrateAndTraceError(error, stack);
        stderr.writeln('[VERIFICATION_ZONE_FATAL_TERMINAL_SINK] Eccezione asincrona non gestita catturata nella zona di verifica.\n$trace');
        
        try {
          if (!controller.isClosed) {
            controller.addError('Verification zone execution critical failure.');
            scheduleMicrotask(() {
              if (!controller.isClosed) {
                controller.close();
              }
            });
          }
        } catch (sinkError) {
          stderr.writeln('[VERIFICATION_ZONE_SINK_FAIL] Fallimento nel sink della zona di verifica: $sinkError');
        }
      });

      AndroidFfiRuntimeProvider._log(
        '[AI_RUNTIME_MONITOR] FORENSIC - File: android_ffi_runtime_provider.dart | Line: 1936 | Function: streamVerificationInference() | AFTER exit',
      );
      return controller.stream;
    } catch (_) {
      rethrow;
    }
  }
}
