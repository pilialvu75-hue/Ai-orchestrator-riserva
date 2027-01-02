import 'package:ai_orchestrator/core/orchestrator/execution_engine.dart';
import 'package:ai_orchestrator/core/orchestrator/intent_analyzer.dart';
import 'package:ai_orchestrator/core/orchestrator/task_type.dart';
import 'package:ai_orchestrator/core/planner/planner_service.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/chat_turn.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_runtime_source_evidence.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_constants.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_search_policy.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_source_fallback.dart';
import 'package:flutter/foundation.dart';

/// Local-only confirmed-memory context callback. The Orchestrator never
/// calls this on a Cloud route and never passes the returned prompt to an
/// external provider. A normal Local request is still handled by the
/// existing PromptResolvingChatRepository memory decorator.
typedef HybridLocalMemoryPromptEnricher = Future<String> Function({
  required String baseSystemPrompt,
  required String sessionId,
  required String userPrompt,
});

/// Central routing layer for Assistant/Hybrid AI calls.
///
/// Explicit Cloud chat does not depend on this class: it enters the inference
/// runtime directly through ChatRepository. In Hybrid mode this class owns the
/// Local/Cloud decision and binds the concrete Cloud provider before execution.
class Orchestrator {
  static const int _maxWebSearchResults = 5;

  Orchestrator({
    required IntentAnalyzer intentAnalyzer,
    required ExecutionEngine executor,
    required InferenceService inferenceService,
    PlannerService? plannerService,
    WebSearchTool? webSearchTool,
    AiRuntimeSettingsService? runtimeSettingsService,
    CloudRuntimeProvider? cloudRuntimeProvider,
    HybridLocalMemoryPromptEnricher? hybridLocalMemoryPromptEnricher,
  })  : _analyzer = intentAnalyzer,
        _executor = executor,
        _inferenceService = inferenceService,
        _plannerService = plannerService,
        _webSearchTool = webSearchTool,
        _runtimeSettingsService = runtimeSettingsService,
        _cloudRuntimeProvider = cloudRuntimeProvider,
        _hybridLocalMemoryPromptEnricher = hybridLocalMemoryPromptEnricher;

  final IntentAnalyzer _analyzer;
  final ExecutionEngine _executor;
  final InferenceService _inferenceService;
  final PlannerService? _plannerService;
  final WebSearchTool? _webSearchTool;
  final AiRuntimeSettingsService? _runtimeSettingsService;
  final CloudRuntimeProvider? _cloudRuntimeProvider;
  final HybridLocalMemoryPromptEnricher? _hybridLocalMemoryPromptEnricher;

  TaskType _assistantTaskType(String input) {
    final type = _analyzer.analyze(input);
    if (type == TaskType.chat &&
        AssistantWebSearchPolicy.isExplicitSearchCommand(input) &&
        _webSearchTool?.matchOfficialSource(AssistantWebSearchPolicy.extractQuery(input)) != null) {
      return TaskType.webSearch;
    }
    return type;
  }

  Future<InferenceResponse> handle(
    String input, {
    String? systemPrompt,
    bool isOffline = false,
  }) async {
    final type = _assistantTaskType(input);
    _logForensic(
      '[WEBSEARCH_INTENT_DETECTED] input_chars=${input.length} task_type=${type.name}',
    );

    switch (type) {
      case TaskType.command:
        return _executeCommand(input);
      case TaskType.plan:
      case TaskType.coding:
        return _executePlan(input, isOffline: isOffline);
      case TaskType.webSearch:
        _logForensic('[WEBSEARCH_TASK_SELECTED] session=default');
        return _handleWebSearch(
          input,
          systemPrompt: systemPrompt,
          isOffline: isOffline,
        );
      case TaskType.chat:
      case TaskType.system:
        final request = _routeRequest(
          InferenceRequest(
            sessionId: 'default',
            prompt: input,
            systemPrompt: systemPrompt,
            isOffline: isOffline,
          ),
        );
        return _inferenceService.infer(request);
    }
  }

  TokenStream handleStream(
    String input, {
    required String sessionId,
    List<ChatTurn> context = const [],
    String? systemPrompt,
    bool isOffline = false,
    int? maxTokens,
    double? temperature,
    bool documentContext = false,
    bool stockLocalWarmPrefix = false,
    int? stockLocalWarmPrefixRevision,
    String? documentWebQuery,
    HybridCloudRuntimeSourceEvidence? trustedCloudSourceEvidence,
    CancellationToken? callerCancellationToken,
  }) {
    if (callerCancellationToken?.isCancelled ?? false) {
      return Stream.value(InferenceResponse.error('Inference cancelled.',
          state: InferenceTerminalState.cancelled));
    }
    _logForensic(
      '[ORCHESTRATOR_SEND] session=$sessionId'
      ' stage=orchestrator.handleStream'
      ' prompt_chars=${input.length}'
      ' context_turns=${context.length}',
    );

    // Extracted document text is untrusted data, not a user command.
    // Never route it to planner, command execution or web search.
    final type = documentContext ? TaskType.chat : _assistantTaskType(input);

    _logForensic(
      '[ORCHESTRATOR_ROUTE] session=$sessionId'
      ' task_type=${type.name}'
      ' will_stream_inference=${type == TaskType.chat || type == TaskType.system}',
    );

    final contextSnapshot = List<ChatTurn>.unmodifiable(context);

    if (type == TaskType.command) {
      _logForensic(
        '[PRE_STREAM_BYPASS] session=$sessionId'
        ' boundary=orchestrator.intent_route'
        ' reason=task_type_command target=_executeCommand',
      );
      return Stream.fromFuture(_executeCommand(input));
    }

    if (type == TaskType.plan || type == TaskType.coding) {
      _logForensic(
        '[PRE_STREAM_BYPASS] session=$sessionId'
        ' boundary=orchestrator.intent_route'
        ' reason=task_type_${type.name} target=_executePlan',
      );
      return Stream.fromFuture(
        _executePlan(input, isOffline: isOffline),
      );
    }

    if (type == TaskType.webSearch) {
      _logForensic(
        '[PRE_STREAM_BYPASS] session=$sessionId'
        ' boundary=orchestrator.intent_route'
        ' reason=task_type_webSearch',
      );
      _logForensic('[WEBSEARCH_TASK_SELECTED] session=$sessionId');
      return _handleWebSearchStream(
        input: input,
        sessionId: sessionId,
        context: contextSnapshot,
        systemPrompt: systemPrompt,
        isOffline: isOffline,
        maxTokens: maxTokens,
        temperature: temperature,
        callerCancellationToken: callerCancellationToken,
      );
    }

    final allowStockWarmPrefix = stockLocalWarmPrefix && type == TaskType.chat &&
        !documentContext && _runtimeSettingsService?.runtimeMode == AiRuntimeMode.local;
    final request = _routeRequest(
      InferenceRequest(
        sessionId: sessionId,
        stockLocalWarmPrefix: allowStockWarmPrefix,
        stockLocalWarmPrefixRevision: allowStockWarmPrefix ? stockLocalWarmPrefixRevision : null,
        prompt: input,
        callerCancellationToken: callerCancellationToken,
        systemPrompt: documentContext && documentWebQuery == null
            ? AssistantWebSearchPolicy.applyOfflineOnlyMarker(systemPrompt)
            : systemPrompt,
        context: contextSnapshot,
        isOffline: isOffline,
        allowWebSearchTool: !documentContext || documentWebQuery != null,
        trustedDocumentWebQuery: documentWebQuery,
        // PDF text with a locally inserted Web restriction must not inherit
        // Chat's original system-prompt provenance: the final system text
        // differs. A source-only assembler will refuse it until covered.
        trustedCloudSourceEvidence: documentContext && documentWebQuery == null
            ? null
            : trustedCloudSourceEvidence,
        // Keep a bounded generation reserve for short document questions.
        // The native GGUF budget fits prompt + reserved output exactly;
        // Phi-3.5 Mini otherwise reserves ~1024 response tokens even when
        // the answer only needs a single PDF table row.
        maxTokens: documentContext
            ? (maxTokens ?? 384).clamp(1, 384).toInt()
            : (maxTokens ?? InferenceRequest.defaultMaxTokens),
        preserveMaxTokens: documentContext,
        temperature: temperature ?? InferenceRequest.defaultTemperature,
      ),
    );

    _logForensic(
      '[PRE_STREAM_FORWARD] session=$sessionId'
      ' boundary=orchestrator.intent_route'
      ' target=inference_service.stream task_type=${type.name}'
      ' directive=${request.routeDirective.name}'
      ' cloud_provider=${request.cloudProviderId ?? 'none'}',
    );

    // The confirmed private context may ONLY be added once Hannibal has
    // committed to localOnly. It is NEVER part of the Cloud request or a
    // shared Hybrid system prompt. No Local -> Cloud fallback may reuse it.
    final enrichMemory = _hybridLocalMemoryPromptEnricher;
    if (_runtimeSettingsService?.runtimeMode == AiRuntimeMode.hybrid &&
        request.routeDirective == InferenceRouteDirective.localOnly &&
        trustedCloudSourceEvidence != null &&
        enrichMemory != null) {
      return _streamHybridLocalWithConfirmedMemory(
        request: request,
        enricher: enrichMemory,
        originalUserQuestion: trustedCloudSourceEvidence.originalQuestion,
      );
    }

    // Only typed refusal, reviewed transport loss or a typed provider failure
    // with trusted Chat provenance may continue locally. No new Cloud
    // destination is authorized, and no generic error is treated as network loss.
    if (_runtimeSettingsService?.runtimeMode == AiRuntimeMode.hybrid &&
        request.routeDirective == InferenceRouteDirective.cloudOnly &&
        trustedCloudSourceEvidence != null &&
        _cloudRuntimeProvider?.consentGated == true) {
      return _streamHybridCloudWithLocalSafetyFallback(
        request: request,
        originalUserQuestion: trustedCloudSourceEvidence.originalQuestion,
      );
    }
    return _inferenceService.stream(request);
  }

  TokenStream _streamHybridCloudWithLocalSafetyFallback({
    required InferenceRequest request,
    required String originalUserQuestion,
  }) async* {
    var receivedAnswerText = false;
    await for (final chunk in _inferenceService.stream(request)) {
      if (!receivedAnswerText &&
          chunk.isError && chunk.isFinal &&
          chunk.terminalState != InferenceTerminalState.cancelled &&
          _runtimeSettingsService?.runtimeMode == AiRuntimeMode.hybrid &&
          (chunk.errorCode == InferenceErrorCode.cloudConsentDenied ||
           chunk.errorCode == InferenceErrorCode.cloudTransportUnavailable ||
           chunk.errorCode == InferenceErrorCode.cloudProviderUnavailable)) {
        final local = request.copyWith(
          routeDirective: InferenceRouteDirective.localOnly,
          allowCloudProviderFailover: false,
          // A Cloud refusal does not authorize an external Web-search call
          // during LOCAL continuation, even when no memory was added.
          allowWebSearchTool: false,
          discardCloudProviderId: true,
          discardTrustedCloudSourceEvidence: true,
        );
        final enricher = _hybridLocalMemoryPromptEnricher;
        final continuation = enricher == null
            ? _inferenceService.stream(local)
            : _streamHybridLocalWithConfirmedMemory(
                request: local,
                enricher: enricher,
                originalUserQuestion: originalUserQuestion,
              );
        yield* withConfirmedLocalFallbackNotice(continuation, chunk.errorCode);
        return;
      }
      if (chunk.text.isNotEmpty) receivedAnswerText = true;
      yield chunk;
    }
  }

  TokenStream _streamHybridLocalWithConfirmedMemory({
    required InferenceRequest request,
    required HybridLocalMemoryPromptEnricher enricher,
    required String originalUserQuestion,
  }) async* {
    final baseSystemPrompt = request.systemPrompt ?? '';
    String localSystemPrompt;
    try {
      localSystemPrompt = await enricher(
        baseSystemPrompt: baseSystemPrompt,
        sessionId: request.sessionId,
        userPrompt: originalUserQuestion,
      );
    } catch (_) {
      // Optional memory reads never prevent an ordinary LOCAL answer.
      localSystemPrompt = baseSystemPrompt;
    }
    // The memory-augmented prompt is intentionally unreviewed for Cloud.
    // Remove its original source evidence and forbid model-driven Web tools
    // from accidentally transmitting private memory in a search query.
    final localOnlyRequest = request.copyWith(
      systemPrompt: localSystemPrompt,
      allowCloudProviderFailover: false,
      allowWebSearchTool: localSystemPrompt == baseSystemPrompt
          ? request.allowWebSearchTool
          : false,
      discardTrustedCloudSourceEvidence: true,
    );
    yield* _inferenceService.stream(localOnlyRequest);
  }

  /// Converts persisted runtime mode into an explicit execution decision.
  ///
  /// In Hybrid, CloudRuntimeProvider is used only as a health/capability
  /// adviser. The Orchestrator owns the final Local/Cloud decision and writes
  /// the provider binding into the request. The runtime is then forbidden from
  /// silently switching provider inside that request.
  InferenceRequest _routeRequest(InferenceRequest request) {
    final settings = _runtimeSettingsService;
    if (settings == null) return request;

    switch (settings.runtimeMode) {
      case AiRuntimeMode.local:
        _logRoutingDecision(request, 'local', null);
        return request.copyWith(
          routeDirective: InferenceRouteDirective.localOnly,
          allowCloudProviderFailover: false,
        );

      case AiRuntimeMode.cloud:
        // Normally explicit Cloud chat bypasses the Orchestrator completely.
        // This branch keeps other Orchestrator callers safe and deterministic.
        _logRoutingDecision(request, 'cloud-direct', null);
        return request.copyWith(
          routeDirective: InferenceRouteDirective.cloudOnly,
          allowCloudProviderFailover: true,
        );

      case AiRuntimeMode.hybrid:
        final cloud = _cloudRuntimeProvider;
        // A model-generated query may include private prompt context. Only
        // the separately reviewed exact query may use the protected Web path.
        final allowWebSearch = request.allowWebSearchTool &&
            cloud?.consentGated != true;
        if (cloud != null &&
            !request.isOffline &&
            cloud.shouldPreferCloudFor(request)) {
          final provider = cloud.recommendProviderFor(
            request,
            enforceAutomaticPolicy: true,
          );

          if (provider != null) {
            _logRoutingDecision(request, 'hybrid-cloud', provider);
            return request.copyWith(
              routeDirective: InferenceRouteDirective.cloudOnly,
              cloudProviderId: provider,
              allowWebSearchTool: allowWebSearch,
              allowCloudProviderFailover: false,
            );
          }
        }

        _logRoutingDecision(request, 'hybrid-local', null);
        return request.copyWith(
          routeDirective: InferenceRouteDirective.localOnly,
          allowWebSearchTool: allowWebSearch,
          allowCloudProviderFailover: false,
        );
    }
  }

  void _logRoutingDecision(
    InferenceRequest request,
    String decision,
    String? provider,
  ) {
    _logForensic(
      '[HYBRID_ROUTING_DECISION]'
      ' session=${request.sessionId}'
      ' decision=$decision'
      ' provider=${provider ?? 'none'}'
      ' prompt_chars=${request.prompt.length}',
    );
  }

  Future<InferenceResponse> _handleWebSearch(
    String input, {
    required String? systemPrompt,
    required bool isOffline,
  }) async {
    final request = _routeRequest(
      await _buildWebSearchRequest(
        input: input,
        sessionId: 'default',
        context: const [],
        systemPrompt: systemPrompt,
        isOffline: isOffline,
        maxTokens: InferenceRequest.defaultMaxTokens,
        temperature: InferenceRequest.defaultTemperature,
      ),
    );

    final unavailable = _unavailableExplicitSearch(request);
    if (unavailable != null) return unavailable;
    final response = await _inferenceService.infer(request);
    _logForensic(
      '[WEBSEARCH_MODEL_RESPONSE] session=default isError=${response.isError} text_chars=${response.text.length}',
    );
    _logForensic(
      '[WEBSEARCH_EXIT] session=default success=${!response.isError}',
    );
    return response;
  }

  TokenStream _handleWebSearchStream({
    required String input,
    required String sessionId,
    required List<ChatTurn> context,
    required String? systemPrompt,
    required bool isOffline,
    required int? maxTokens,
    required double? temperature,
    CancellationToken? callerCancellationToken,
  }) async* {
    final request = _routeRequest(
      await _buildWebSearchRequest(
        input: input,
        sessionId: sessionId,
        context: context,
        systemPrompt: systemPrompt,
        isOffline: isOffline,
        maxTokens: maxTokens,
        temperature: temperature,
      ),
    ).copyWith(callerCancellationToken: callerCancellationToken);

    final unavailable = _unavailableExplicitSearch(request);
    if (unavailable != null) {
      yield unavailable;
      return;
    }
    yield* _inferenceService.stream(request);
    _logForensic(
      '[WEBSEARCH_MODEL_RESPONSE] session=$sessionId stream_complete=true',
    );
    _logForensic(
      '[WEBSEARCH_EXIT] session=$sessionId stream_complete=true',
    );
  }

  String _extractSearchQuery(String input) {
    if (AssistantWebSearchPolicy.isExplicitSearchCommand(input)) {
      return AssistantWebSearchPolicy.extractQuery(input);
    }
    var query = input.trim();

    const prefixes = [
      'cerca ',
      'cerca su internet ',
      'cerca online ',
      'search ',
      'search for ',
      'find ',
      'trovami ',
      'notizie su ',
      'news su ',
      'aggiornamenti su ',
    ];

    final lower = query.toLowerCase();

    for (final prefix in prefixes) {
      if (lower.startsWith(prefix)) {
        query = query.substring(prefix.length).trim();
        break;
      }
    }

    return query.isEmpty ? input : query;
  }

  bool _explicitSearchNeedsEvidence(String input) =>
      (AssistantWebSearchPolicy.isExplicitSearchCommand(input) &&
          _webSearchTool?.matchOfficialSource(AssistantWebSearchPolicy.extractQuery(input)) != null) ||
      AssistantWebSearchPolicy.requiresFreshEvidence(input) ||
      AssistantWebSearchPolicy.requiresFreshEvidence(
        AssistantWebSearchPolicy.extractQuery(input),
      );

  InferenceResponse? _unavailableExplicitSearch(InferenceRequest request) {
    if (!_explicitSearchNeedsEvidence(request.prompt) ||
        !(request.systemPrompt?.contains('[WEB SEARCH UNAVAILABLE]') ?? false)) {
      return null;
    }
    return InferenceResponse.finalChunk(
      text: AssistantWebSearchPolicy.unavailableEvidenceMessage(request.prompt),
      tokensGenerated: 0,
      providerId: 'web_verification_unavailable',
    );
  }

  Future<InferenceRequest> _buildWebSearchRequest({
    required String input,
    required String sessionId,
    required List<ChatTurn> context,
    required String? systemPrompt,
    required bool isOffline,
    required int? maxTokens,
    required double? temperature,
  }) async {
    final webSearchTool = _webSearchTool;

    _logForensic(
      '[WEBSEARCH_ENTER] session=$sessionId offline_flag=$isOffline hasTool=${webSearchTool != null}',
    );

    final webDisabled = isOffline ||
        AssistantWebSearchPolicy.isOfflineOnly(systemPrompt) ||
        AssistantWebSearchPolicy.isExplicitlyOfflineRequest(input);
    final needsEvidence = _explicitSearchNeedsEvidence(input);
    String? unavailablePrompt() => needsEvidence
        ? '${systemPrompt ?? ''}\n\n[WEB SEARCH UNAVAILABLE]\nNo public source page was opened.'
        : systemPrompt;
    if (webDisabled || webSearchTool == null) {
      _logForensic(
        '[WEBSEARCH_EXIT] session=$sessionId success=false '
        'reason=${webDisabled ? 'offline' : 'tool_missing'}',
      );
      return InferenceRequest(
        sessionId: sessionId,
        prompt: input,
        systemPrompt: unavailablePrompt(),
        context: context,
        isOffline: isOffline,
        maxTokens: maxTokens ?? InferenceRequest.defaultMaxTokens,
        temperature: temperature ?? InferenceRequest.defaultTemperature,
      );
    }

    try {
      final query = _extractSearchQuery(input);
      _logForensic(
        '[WEBSEARCH_TOOL_FOUND] session=$sessionId tool=${webSearchTool.id}',
      );
      _logForensic(
        '[WEBSEARCH_PROVIDER_SELECTED] session=$sessionId provider=${webSearchTool.runtimeType}',
      );

      final official = AssistantWebSearchPolicy.isExplicitSearchCommand(input) &&
          webSearchTool.matchOfficialSource(query) != null;
      final search = official
          ? await webSearchTool.executeOfficialSourceQuery(query: query)
          : await webSearchTool.execute(<String, dynamic>{
        'query': query,
        'limit': _maxWebSearchResults,
      });
      _logForensic(
        '[WEBSEARCH_REQUEST_SENT] session=$sessionId query_chars=${query.length}',
      );

      final hasSearchResults = search.success && search.output.trim().isNotEmpty;
      final searchContext = hasSearchResults ? _buildSearchContext(search.output) : '';
      final opened = AssistantWebSourceFallback.hasOpenedPublicSource(search);
      _logForensic(
        '[WEBSEARCH_CONTEXT_CREATED] session=$sessionId chars=${searchContext.length} empty=${searchContext.isEmpty}',
      );

      return InferenceRequest(
        sessionId: sessionId,
        prompt: input,
        systemPrompt: _buildWebSearchEffectiveSystemPrompt(
          baseSystemPrompt: systemPrompt,
          searchContext: searchContext,
          hasResults: hasSearchResults,
          opened: opened,
          requiresEvidence: needsEvidence,
        ),
        context: context,
        allowWebSearchTool: !official,
        isOffline: isOffline,
        maxTokens: maxTokens ?? InferenceRequest.defaultMaxTokens,
        temperature: temperature ?? InferenceRequest.defaultTemperature,
      );
    } catch (error) {
      _logForensic(
        '[WEBSEARCH_EXIT] session=$sessionId success=false error=$error',
      );
      return InferenceRequest(
        sessionId: sessionId,
        prompt: input,
        systemPrompt: unavailablePrompt(),
        context: context,
        isOffline: isOffline,
        maxTokens: maxTokens ?? InferenceRequest.defaultMaxTokens,
        temperature: temperature ?? InferenceRequest.defaultTemperature,
      );
    }
  }

  String _buildSearchContext(String searchOutput) {
    final trimmed = searchOutput.trim();
    return '[WEB SEARCH RESULTS]\n$trimmed\n[END WEB SEARCH RESULTS]';
  }

  String _buildWebSearchEffectiveSystemPrompt({
    required String? baseSystemPrompt,
    required String searchContext,
    required bool hasResults,
    required bool opened,
    required bool requiresEvidence,
  }) {
    final sections = <String>[];
    final base = baseSystemPrompt?.trim();

    if (base != null && base.isNotEmpty) {
      sections.add(base);
    }

    final cleanedContext = searchContext.trim();
    final isUsableResult = hasResults &&
        cleanedContext.isNotEmpty &&
        !cleanedContext.toLowerCase().contains('no search results found');

    if (requiresEvidence && (!opened || !isUsableResult)) {
      sections.add('[WEB SEARCH UNAVAILABLE]\nNo public source page was opened. '
          'Do not invent current facts.');
    }
    if (isUsableResult) {
      if (!opened) sections.add(AssistantWebSourceFallback.discoveryOnlyInstruction);
      sections.add(_buildWebSearchSystemPrompt());
      sections.add(searchContext);
      _logForensic(
        '[WEBSEARCH_CONTEXT_INJECTED] chars=${searchContext.length}',
      );
    }

    return sections.join('\n\n');
  }

  String _buildWebSearchSystemPrompt() {
    const prompt = 'You are AI Orchestrator. Answer the user using the web search '
        'context, treating only excerpts from opened source pages as evidence. '
        'A search snippet is a lead, not proof: label unverified results. Cite '
        'the relevant opened source URLs when possible. If the results do '
        'not contain enough evidence, say so explicitly. Previous assistant '
        'replies are history, not verified facts: reassess repeated questions '
        'against fresh sources instead of copying an old answer.';
    _logForensic('[WEBSEARCH_PROMPT_FINALIZED] chars=${prompt.length}');
    return prompt;
  }

  static void _logForensic(String message) {
    debugPrint(message);
    RuntimeEventLog.instance.emit(message);
  }

  Future<InferenceResponse> _executeCommand(String input) async {
    final commandOutput = await _executor.execute(input);
    return InferenceResponse.finalChunk(
      text: commandOutput,
      model: InferenceConstants.localModelName,
      tokensGenerated: 0,
    );
  }

  Future<InferenceResponse> _executePlan(
    String input, {
    bool isOffline = false,
  }) async {
    final baseRequest = InferenceRequest(
      sessionId: 'planner_session',
      prompt: input,
      isOffline: isOffline,
    );
    final routed = _routeRequest(baseRequest);

    final planner = _plannerService;
    if (planner == null) {
      return _inferenceService.infer(routed);
    }

    final plan = await planner.decompose(
      input,
      isOffline: isOffline,
      routeDirective: routed.routeDirective,
      cloudProviderId: routed.cloudProviderId,
      allowCloudProviderFailover: routed.allowCloudProviderFailover,
    );

    return InferenceResponse.finalChunk(
      text: plan.toDisplayString(),
      model: InferenceConstants.localModelName,
      tokensGenerated: plan.steps.length,
    );
  }
}
