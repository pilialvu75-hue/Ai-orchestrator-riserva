import 'dart:ffi';

import 'package:ai_orchestrator/core/runtime/inference/ffi/llama_native_types.dart';
import 'package:ffi/ffi.dart';

class LlamaBridgeBindings {
  LlamaBridgeBindings(DynamicLibrary lib)
    : _initBackend = lib
          .lookupFunction<LlbInitBackendNative, LlbInitBackendDart>(
            'llb_init_backend',
          ),
      _gpuBackendName = lib
          .lookupFunction<LlbGpuBackendNameNative, LlbGpuBackendNameDart>(
            'llb_gpu_backend_name',
          ),
      _gpuBackendReason = lib
          .lookupFunction<LlbGpuBackendReasonNative, LlbGpuBackendReasonDart>(
            'llb_gpu_backend_reason',
          ),
      _createSession = lib
          .lookupFunction<LlbCreateSessionNative, LlbCreateSessionDart>(
            'llb_create_session',
          ),
      _sessionTokenCount = lib
          .lookupFunction<LlbSessionTokenCountNative, LlbSessionTokenCountDart>(
            'llb_session_token_count',
          ),
      _sessionStartGen = lib
          .lookupFunction<LlbSessionStartGenNative, LlbSessionStartGenDart>(
            'llb_session_start_gen',
          ),
      _sessionStartGenScoped = lib.lookupFunction<
          LlbSessionStartGenScopedNative,
          LlbSessionStartGenScopedDart>(
        'llb_session_start_gen_scoped',
      ),
      _sessionStartGenStockFourThread = lib.providesSymbol(
          'llb_session_start_gen_stock_four_thread')
          ? lib.lookupFunction<LlbSessionStartGenScopedNative,
              LlbSessionStartGenScopedDart>('llb_session_start_gen_stock_four_thread')
          : null,
      _sessionPollToken = lib
          .lookupFunction<LlbSessionPollTokenNative, LlbSessionPollTokenDart>(
            'llb_session_poll_token',
          ),
      _sessionCancel = lib
          .lookupFunction<LlbSessionCancelNative, LlbSessionCancelDart>(
            'llb_session_cancel',
          ),
      _releaseSession = lib
          .lookupFunction<LlbReleaseSessionNative, LlbReleaseSessionDart>(
            'llb_release_session',
          ),
      _sessionIsActive = lib
          .lookupFunction<LlbSessionIsActiveNative, LlbSessionIsActiveDart>(
            'llb_session_is_active',
          ),
      _sessionIsGenerating = lib
          .lookupFunction<LlbSessionIsActiveNative, LlbSessionIsActiveDart>(
            'llb_session_is_generating',
          ),
      _sessionLastError = lib
          .lookupFunction<LlbSessionLastErrorNative, LlbSessionLastErrorDart>(
            'llb_session_last_error',
          ),
      _sessionMetric = lib
          .lookupFunction<Int64 Function(Int64, Int32), int Function(int, int)>(
            'llb_session_metric',
          );

  final int Function(int, int) _sessionMetric;
  Map<String, int> sessionMetrics(int session) => {
    'context': _sessionMetric(session, 0),
    'batch': _sessionMetric(session, 1),
    'micro_batch': _sessionMetric(session, 2),
    'gpu_layers': _sessionMetric(session, 3),
    'decode_calls': _sessionMetric(session, 4),
    'reused_tokens': _sessionMetric(session, 5),
    'prefilled_tokens': _sessionMetric(session, 6),
    'prefill_ms': _sessionMetric(session, 7),
  };

  /// Additive metric IDs; older native binaries return -1 for unknown IDs.
  Map<String, int> prefillReceiptMetrics(int session) => {
    ...sessionMetrics(session),
    'prefill_decode_count': _sessionMetric(session, 8),
    'prefill_decode_total_us': _sessionMetric(session, 9),
    'prefill_decode_max_us': _sessionMetric(session, 10),
  };

  /// Actual immutable context thread configuration; unknown on older ABI.
  Map<String, int> probeThreadMetrics(int session) => {
    'threads': _sessionMetric(session, 11),
    'batch_threads': _sessionMetric(session, 12),
  };

  final LlbInitBackendDart _initBackend;
  final LlbGpuBackendNameDart _gpuBackendName;
  final LlbGpuBackendReasonDart _gpuBackendReason;
  final LlbCreateSessionDart _createSession;
  final LlbSessionTokenCountDart _sessionTokenCount;
  final LlbSessionStartGenDart _sessionStartGen;
  final LlbSessionStartGenScopedDart _sessionStartGenScoped;
  final LlbSessionStartGenScopedDart? _sessionStartGenStockFourThread;
  bool get supportsStockFourThreadPilot => _sessionStartGenStockFourThread != null;
  final LlbSessionPollTokenDart _sessionPollToken;
  final LlbSessionCancelDart _sessionCancel;
  final LlbReleaseSessionDart _releaseSession;
  final LlbSessionIsActiveDart _sessionIsActive;
  final LlbSessionIsActiveDart _sessionIsGenerating;
  final LlbSessionLastErrorDart _sessionLastError;

  void initBackend() => _initBackend();

  String gpuBackendName() => _gpuBackendName().toDartString();

  String gpuBackendReason() => _gpuBackendReason().toDartString();

  int createSession(
    String modelPath, {
    int nGpuLayers = LlamaNativeDefaults.nGpuLayers,
  }) {
    final pathPtr = modelPath.toNativeUtf8(allocator: calloc);
    try {
      return _createSession(
        pathPtr,
        LlamaNativeDefaults.nCtx,
        LlamaNativeDefaults.nThreads,
        nGpuLayers,
      );
    } finally {
      calloc.free(pathPtr);
    }
  }

  /// Counts tokens with the exact vocabulary of the loaded native session.
  ///
  /// This uses the same llama.cpp tokenizer configuration as generation
  /// (add_special=true, parse_special=true), so prompt budgeting can be based
  /// on the model's real token count instead of character heuristics.
  int countTokens(int sessionId, String text) {
    if (sessionId <= 0) {
      throw StateError(
        'Cannot count tokens with invalid sessionId=$sessionId.',
      );
    }

    final activeState = _sessionIsActive(sessionId);
    if (activeState != 1) {
      throw StateError(
        'Cannot count tokens on inactive native session '
        '(sessionId=$sessionId, activeState=$activeState).',
      );
    }

    final textPtr = text.toNativeUtf8(allocator: calloc);
    try {
      final count = _sessionTokenCount(sessionId, textPtr);
      if (count < 0) {
        final lastError = _sessionLastError(sessionId).toDartString().trim();
        final suffix = lastError.isEmpty ? '' : ' Native error: $lastError';
        throw StateError(
          'Native token count failed (sessionId=$sessionId, code=$count).$suffix',
        );
      }
      return count;
    } finally {
      calloc.free(textPtr);
    }
  }

  /// Starts generation for [sessionId] using the caller-owned [promptPtr].
  ///
  /// The caller is responsible for keeping [promptPtr] valid until the first
  /// token has been polled from the native side. The native generation worker
  /// may still access the prompt while tokenisation is in progress.
  ///
  /// The session-active check immediately before the FFI call is intentional:
  /// the first command must never enter native generation with an already
  /// inactive/released session. A failed check is converted into a controlled
  /// Dart error instead of invoking the native function with an invalid
  /// lifecycle state.
  int startGeneration(
    int sessionId,
    Pointer<Utf8> promptPtr,
    int maxTokens,
    double temperature, {
    String? cacheScope,
    bool stockFourThreadPilot = false,
  }) {
    if (sessionId <= 0) {
      throw StateError(
        'Cannot start native generation with invalid sessionId=$sessionId.',
      );
    }

    final activeState = _sessionIsActive(sessionId);

    if (activeState != 1) {
      final lastError = _sessionLastError(sessionId).toDartString().trim();
      final suffix = lastError.isEmpty ? '' : ' Native error: $lastError';

      throw StateError(
        'Native session is inactive before startGeneration '
        '(sessionId=$sessionId, activeState=$activeState).$suffix',
      );
    }

    final normalizedScope = cacheScope?.trim();
    if (stockFourThreadPilot &&
        (_sessionStartGenStockFourThread == null ||
         normalizedScope == null || normalizedScope.isEmpty)) {
      throw StateError('Prova 4 thread non disponibile: nessuna generazione avviata.');
    }
    if (normalizedScope == null || normalizedScope.isEmpty) {
      return _sessionStartGen(sessionId, promptPtr, maxTokens, temperature);
    }

    final scopePtr = normalizedScope.toNativeUtf8(allocator: calloc);
    try {
      final start = stockFourThreadPilot
          ? _sessionStartGenStockFourThread!
          : _sessionStartGenScoped;
      return start(
        sessionId,
        promptPtr,
        scopePtr,
        maxTokens,
        temperature,
      );
    } finally {
      calloc.free(scopePtr);
    }
  }

  int pollToken(int sessionId, Pointer<Utf8> buf) =>
      _sessionPollToken(sessionId, buf, LlamaNativeDefaults.tokenBufferSize);

  void cancelSession(int sessionId) => _sessionCancel(sessionId);

  void releaseSession(int sessionId) => _releaseSession(sessionId);

  int sessionIsActive(int sessionId) => _sessionIsActive(sessionId);

  int sessionIsGenerating(int sessionId) => _sessionIsGenerating(sessionId);

  String sessionLastError(int sessionId) =>
      _sessionLastError(sessionId).toDartString();
}
