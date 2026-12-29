import 'package:ai_orchestrator/core/runtime/inference/chat_turn.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_runtime_source_evidence.dart';
import 'package:ai_orchestrator/core/runtime/inference/live_resident_session_scope.dart';

/// Optional caller directive for the runtime boundary.
///
/// [runtimeDefault] preserves the persisted Local/Cloud/Hybrid setting.
/// [localOnly] and [cloudOnly] are explicit decisions made by a higher layer.
/// In Hybrid mode the Orchestrator can therefore make the decision itself,
/// while explicit Cloud chat can bypass the Orchestrator entirely.
enum InferenceRouteDirective {
  runtimeDefault,
  localOnly,
  cloudOnly,
}

class InferenceRequest {
  static bool _hasModelSize(String id, String size) =>
      RegExp('(?:^|[^0-9.])${RegExp.escape(size)}' r'(?:$|[^0-9a-z])')
          .hasMatch(id);

  static const int defaultMaxTokens = 512;
  static const double defaultTemperature = 0.45;

  const InferenceRequest({
    required this.sessionId,
    this.liveResidentSessionKey,
    this.stockLocalWarmPrefix = false,
    this.stockLocalWarmPrefixRevision,
    required this.prompt,
    this.systemPrompt,
    this.context = const [],
    this.isOffline = false,
    this.allowWebSearchTool = true,
    this.trustedDocumentWebQuery,
    this.trustedCloudSourceEvidence,
    this.maxTokens = defaultMaxTokens,
    this.temperature = defaultTemperature,
    this.preserveMaxTokens = false,
    this.preserveTemperature = false,
    this.topP = 0.9,
    this.repeatPenalty = 1.1,
    this.modelId,
    this.modelPath,
    this.requestId,
    this.projectId,
    this.taskId,
    this.executionId,
    this.attemptId,
    this.checkpointId,
    this.routeDirective = InferenceRouteDirective.runtimeDefault,
    this.cloudProviderId,
    this.allowCloudProviderFailover = true,
    this.firstTokenTimeoutOverride,
    this.callerCancellationToken,
  });

  final String sessionId;
  /// Optional in-process key solely for the Windows resident Live engine.
  /// Never serialize this into cloud requests or change ordinary session IDs.
  final LiveResidentSessionKey? liveResidentSessionKey;
  /// In-process only, app-owned ordinary stock Local chat provenance.
  /// Never serialized into provider payloads or diagnostics.
  final bool stockLocalWarmPrefix;
  final int? stockLocalWarmPrefixRevision;
  final String prompt;
  final String? systemPrompt;
  final List<ChatTurn> context;
  final bool isOffline;
  /// False for on-device document evidence: never execute an external search
  /// requested by text generated from untrusted document content. This is
  /// independent of the regular LOCAL-mode policy allowing optional web tools.
  final bool allowWebSearchTool;
  /// Trusted original user request for optional public lookup, not PDF data.
  final String? trustedDocumentWebQuery;
  /// In-memory, first-party provenance created when Chat assembles the turn.
  /// Never serialize this into provider metadata or diagnostics. Without it
  /// consent-gated Cloud requests must fail closed.
  final HybridCloudRuntimeSourceEvidence? trustedCloudSourceEvidence;
  final int maxTokens;
  final double temperature;

  /// Structured callers own their bounded token/sampling policy. Ordinary
  /// chat keeps the historical per-model defaults when this is false.
  final bool preserveMaxTokens;
  final bool preserveTemperature;
  final double topP;
  final double repeatPenalty;
  final String? modelId;
  final String? modelPath;

  /// Optional cross-layer identities used by the Workshop/Cantiere.
  ///
  /// Request, project, task, session, execution, execution attempt and
  /// checkpoint are distinct concepts. Local runtime may ignore these fields;
  /// Cloud orchestration can use them for tracing and deterministic resume
  /// without polluting prompts.
  final String? requestId;
  final String? projectId;
  final String? taskId;
  final String? executionId;
  final String? attemptId;
  final String? checkpointId;

  /// Explicit routing decision from the caller.
  final InferenceRouteDirective routeDirective;

  /// Concrete Cloud provider selected by the higher-level Orchestrator.
  ///
  /// Null means the independent Cloud router is allowed to select the best
  /// provider for the task. A non-null value is an explicit provider binding,
  /// typically produced by Hybrid orchestration.
  final String? cloudProviderId;

  /// Whether the Cloud runtime may switch provider inside the same request.
  ///
  /// Explicit Cloud chat keeps this true so quota/rate-limit failover is
  /// automatic. Hybrid orchestration normally sets it false because Hannibal
  /// owns provider replacement and checkpoint/resume decisions.
  final bool allowCloudProviderFailover;

  /// Optional local-runtime first-token deadline override.
  ///
  /// This is a narrow execution-policy hint. Providers that do not expose a
  /// first-token watchdog may ignore it. Android clamps the value to the
  /// canonical lifecycle bounds, so callers cannot disable the watchdog.
  final Duration? firstTokenTimeoutOverride;

  /// In-process caller cancellation. Consumed at the inference-service
  /// boundary; never forwarded to native workers or cloud payloads.
  final CancellationToken? callerCancellationToken;

  static int maxTokensForModel(String? modelId) {
    final id = (modelId ?? '').toLowerCase();

    if (_hasModelSize(id, '70b') ||
        _hasModelSize(id, '72b') ||
        _hasModelSize(id, '65b')) {
      return 4096;
    }

    if (_hasModelSize(id, '32b') ||
        _hasModelSize(id, '30b') ||
        _hasModelSize(id, '34b') ||
        _hasModelSize(id, '27b')) {
      return 3072;
    }

    if (_hasModelSize(id, '14b') ||
        _hasModelSize(id, '13b') ||
        _hasModelSize(id, '12b')) {
      return 2048;
    }

    if (_hasModelSize(id, '9b') ||
        _hasModelSize(id, '8b') ||
        _hasModelSize(id, '7b')) {
      return 1024;
    }

    if (id.contains('phi3_5') ||
        id.contains('phi-3.5') ||
        id.contains('phi3.5')) {
      return 1024;
    }

    if (_hasModelSize(id, '4b') ||
        _hasModelSize(id, '3.8b') ||
        _hasModelSize(id, '3b')) {
      return 768;
    }

    if (_hasModelSize(id, '2b') ||
        _hasModelSize(id, '1.8b') ||
        _hasModelSize(id, '1.7b') ||
        _hasModelSize(id, '1.5b') ||
        _hasModelSize(id, '1b')) {
      return 512;
    }

    return defaultMaxTokens;
  }

  static double temperatureForModel(String? modelId) {
    final id = (modelId ?? '').toLowerCase();

    if (_hasModelSize(id, '70b') ||
        _hasModelSize(id, '72b') ||
        _hasModelSize(id, '65b') ||
        _hasModelSize(id, '32b') ||
        _hasModelSize(id, '30b') ||
        _hasModelSize(id, '34b') ||
        _hasModelSize(id, '27b') ||
        _hasModelSize(id, '14b') ||
        _hasModelSize(id, '13b') ||
        _hasModelSize(id, '12b') ||
        _hasModelSize(id, '9b') ||
        _hasModelSize(id, '8b') ||
        _hasModelSize(id, '7b')) {
      return 0.6;
    }

    if (id.contains('phi3_5') ||
        id.contains('phi-3.5') ||
        id.contains('phi3.5')) {
      return 0.5;
    }

    if (_hasModelSize(id, '4b') ||
        _hasModelSize(id, '3.8b') ||
        _hasModelSize(id, '3b')) {
      return 0.5;
    }

    return 0.4;
  }

  InferenceRequest copyWith({
    String? sessionId,
    String? prompt,
    String? systemPrompt,
    List<ChatTurn>? context,
    bool? isOffline,
    bool? allowWebSearchTool,
    String? trustedDocumentWebQuery,
    HybridCloudRuntimeSourceEvidence? trustedCloudSourceEvidence,
    bool discardTrustedCloudSourceEvidence = false,
    bool discardCloudProviderId = false,
    bool discardModelPath = false,
    CancellationToken? callerCancellationToken,
    bool discardCallerCancellationToken = false,
    int? maxTokens,
    double? temperature,
    bool? preserveMaxTokens,
    bool? preserveTemperature,
    double? topP,
    double? repeatPenalty,
    String? modelId,
    String? modelPath,
    String? requestId,
    String? projectId,
    String? taskId,
    String? executionId,
    String? attemptId,
    String? checkpointId,
    InferenceRouteDirective? routeDirective,
    String? cloudProviderId,
    bool? allowCloudProviderFailover,
    Duration? firstTokenTimeoutOverride,
  }) {
    final retainStockWarmPrefix = stockLocalWarmPrefix &&
        (sessionId == null || sessionId == this.sessionId) &&
        (prompt == null || prompt == this.prompt) &&
        (routeDirective ?? this.routeDirective) != InferenceRouteDirective.cloudOnly &&
        (context == null || (context.length == this.context.length &&
          context.asMap().entries.every((entry) => entry.value == this.context[entry.key])));
    return InferenceRequest(
      sessionId: sessionId ?? this.sessionId,
      // Identity is local-only, stays bound to its original request scope,
      // and cannot survive revocation or a model/routing identity change.
      liveResidentSessionKey:
          (sessionId == null || sessionId == this.sessionId) &&
                  (modelId == null || modelId == this.modelId) &&
                  !discardModelPath &&
                  (modelPath == null || modelPath == this.modelPath) &&
                  (isOffline ?? this.isOffline) &&
                  (isOffline == null || isOffline == this.isOffline) &&
                  (routeDirective ?? this.routeDirective) != InferenceRouteDirective.cloudOnly &&
                  (routeDirective == null || routeDirective == this.routeDirective) &&
                  liveResidentSessionKey?.isValidFor(this.modelId, this.modelPath) == true
              ? liveResidentSessionKey : null,
      stockLocalWarmPrefix: retainStockWarmPrefix,
      stockLocalWarmPrefixRevision: retainStockWarmPrefix ? stockLocalWarmPrefixRevision : null,
      prompt: prompt ?? this.prompt,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      context: List.unmodifiable(context ?? this.context),
      isOffline: isOffline ?? this.isOffline,
      allowWebSearchTool: allowWebSearchTool ?? this.allowWebSearchTool,
      trustedDocumentWebQuery: trustedDocumentWebQuery ?? this.trustedDocumentWebQuery,
      trustedCloudSourceEvidence: discardTrustedCloudSourceEvidence
          ? null
          : trustedCloudSourceEvidence ?? this.trustedCloudSourceEvidence,
      maxTokens: maxTokens ?? this.maxTokens,
      temperature: temperature ?? this.temperature,
      preserveMaxTokens: preserveMaxTokens ?? this.preserveMaxTokens,
      preserveTemperature: preserveTemperature ?? this.preserveTemperature,
      topP: topP ?? this.topP,
      repeatPenalty: repeatPenalty ?? this.repeatPenalty,
      modelId: modelId ?? this.modelId,
      modelPath: discardModelPath ? null : modelPath ?? this.modelPath,
      callerCancellationToken: discardCallerCancellationToken
          ? null
          : callerCancellationToken ?? this.callerCancellationToken,
      requestId: requestId ?? this.requestId,
      projectId: projectId ?? this.projectId,
      taskId: taskId ?? this.taskId,
      executionId: executionId ?? this.executionId,
      attemptId: attemptId ?? this.attemptId,
      checkpointId: checkpointId ?? this.checkpointId,
      routeDirective: routeDirective ?? this.routeDirective,
      cloudProviderId: discardCloudProviderId
          ? null
          : cloudProviderId ?? this.cloudProviderId,
      allowCloudProviderFailover:
          allowCloudProviderFailover ?? this.allowCloudProviderFailover,
      firstTokenTimeoutOverride:
          firstTokenTimeoutOverride ?? this.firstTokenTimeoutOverride,
    );
  }

  List<Map<String, String>> toMessageList() {
    final List<Map<String, String>> messages = [];

    if (systemPrompt != null && systemPrompt!.isNotEmpty) {
      messages.add({
        'role': 'system',
        'content': systemPrompt!,
      });
    }

    for (final turn in context) {
      messages.add({
        'role': turn.role.name,
        'content': turn.content,
      });
    }

    messages.add({
      'role': 'user',
      'content': prompt,
    });

    return messages;
  }
}
