part of '../../runtime_core.dart';

class _AndroidFfiSessionStateIsolator {
  _AndroidFfiSessionStateIsolator();
  final _warmPrefix = StockQwenWarmPrefixCache();
  int get warmPrefixEpoch => _warmPrefix.epoch;
  StockQwenWarmPrefixMemo? takeWarmPrefix() => _warmPrefix.take();
  void invalidateWarmPrefix() => _warmPrefix.invalidate();
  void commitWarmPrefix(StockQwenWarmPrefixMemo? memo, int epoch) =>
      _warmPrefix.commit(memo, epoch, StockLocalChatOrigin.historyRevision);

  String composePrompt(
    InferenceRequest request, {
    required String modelId,
    bool bypassNonessentialLayers = false,
    List<ChatTurn>? contextOverride,
    bool enforceLegacyContextBound = true,
    bool emitDiagnostics = true,
  }) {
    if (bypassNonessentialLayers) {
      _log(
        '[FORENSIC_BYPASS] '
        'session=${request.sessionId} '
        'mode=raw_prompt_only '
        'semantic_memory=false '
        'embeddings=false '
        'workspace_indexing=false '
        'retrieval_augmentation=false '
        'conversation_rebuild=false',
      );
      return request.prompt.trim();
    }

    return LocalPromptTemplates.compose(
      modelId: modelId,
      prompt: request.prompt,
      systemPrompt: request.systemPrompt,
      context: contextOverride ?? request.context,
      enforceLegacyContextBound: enforceLegacyContextBound,
      emitDiagnostics: emitDiagnostics,
      preserveHistoryPrefix: true,
    );
  }

  void _log(String message) {
    AndroidFfiRuntimeProvider._log(message);
  }
}
