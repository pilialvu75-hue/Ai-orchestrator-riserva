import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/background/cloud_background_execution_journal.dart';
import 'package:ai_orchestrator/core/runtime/background/cloud_background_execution_lease.dart';
import 'package:ai_orchestrator/core/runtime/background/cloud_background_recovery_policy.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_session_manager.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/core/tools/tool.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_search_policy.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_official_source_catalogue.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';

/// Compatibility wrapper that adds explicit route directives without changing
/// the battle-tested Local inference implementation.
///
/// Three instances of the existing [InferenceService] share the same runtime
/// providers and model/session infrastructure:
///
/// - default: follows persisted Local / Cloud / Hybrid mode;
/// - local-only: always enters the existing Local branch;
/// - cloud-only: always enters the existing Cloud branch and never constructs
///   a local fallback request.
///
/// This keeps native/FFI behaviour untouched while allowing the caller to own
/// the routing decision. In particular:
///
/// - explicit Cloud chat can bypass the Orchestrator;
/// - Hybrid Hannibal can make the Local/Cloud decision itself.
final class DirectiveAwareInferenceService extends InferenceService {
  DirectiveAwareInferenceService({
    required Future<AiModel?> Function() loadSelectedModel,
    required Future<AiRuntimeMode> Function() loadRuntimeMode,
    Future<List<AiModel>> Function()? loadAvailableLocalModels,
    Future<LocalModelSelectionMode> Function()? loadLocalModelSelectionMode,
    required LocalRuntimeProvider runtimeProvider,
    required CloudRuntimeProvider cloudRuntimeProvider,
    CloudRuntimeProvider? hybridConsentCloudRuntimeProvider,
    required RuntimeSessionManager sessionManager,
    Tool? webSearchTool,
    CloudBackgroundExecutionLeaseService? backgroundExecutionLeaseService,
    CloudBackgroundExecutionJournal? backgroundExecutionJournal,
    CloudBackgroundRecoveryPolicy backgroundRecoveryPolicy =
        const CloudBackgroundRecoveryPolicy(),
  })  : _loadRequestedMode = loadRuntimeMode,
        _ordinaryDefaultService = hybridConsentCloudRuntimeProvider == null
            ? null
            : InferenceService(
                loadSelectedModel: loadSelectedModel,
                loadRuntimeMode: loadRuntimeMode,
                loadAvailableLocalModels: loadAvailableLocalModels,
                loadLocalModelSelectionMode: loadLocalModelSelectionMode,
                runtimeProvider: runtimeProvider,
                cloudRuntimeProvider: cloudRuntimeProvider,
                sessionManager: sessionManager,
                webSearchTool: webSearchTool,
              ),
        _hybridCloudOnlyService = hybridConsentCloudRuntimeProvider == null
            ? null
            : InferenceService(
                // A guarded HYBRID Cloud directive must never use LOCAL or
                // fall back to an unreviewed legacy Cloud provider.
                loadSelectedModel: () async => null,
                loadRuntimeMode: () async => AiRuntimeMode.cloud,
                runtimeProvider: runtimeProvider,
                cloudRuntimeProvider: hybridConsentCloudRuntimeProvider,
                sessionManager: sessionManager,
                webSearchTool: webSearchTool,
              ),
        _backgroundExecutionLeaseService = backgroundExecutionLeaseService,
        _backgroundExecutionJournal = backgroundExecutionJournal,
        _backgroundRecoveryPolicy = backgroundRecoveryPolicy,
        _localOnlyService = InferenceService(
          loadSelectedModel: loadSelectedModel,
          loadRuntimeMode: () async => AiRuntimeMode.local,
          loadAvailableLocalModels: loadAvailableLocalModels,
          loadLocalModelSelectionMode: loadLocalModelSelectionMode,
          runtimeProvider: runtimeProvider,
          cloudRuntimeProvider: cloudRuntimeProvider,
          sessionManager: sessionManager,
          webSearchTool: webSearchTool,
        ),
        _cloudOnlyService = InferenceService(
          // An explicit cloudOnly directive must be a hard routing boundary.
          // Returning null here prevents InferenceService from constructing a
          // localRequest, so a Cloud authentication/network/provider failure
          // is surfaced to the caller instead of silently answering locally.
          loadSelectedModel: () async => null,
          loadRuntimeMode: () async => AiRuntimeMode.cloud,
          runtimeProvider: runtimeProvider,
          cloudRuntimeProvider: cloudRuntimeProvider,
          sessionManager: sessionManager,
          webSearchTool: webSearchTool,
        ),
        super(
          loadSelectedModel: loadSelectedModel,
          loadRuntimeMode: loadRuntimeMode,
          loadAvailableLocalModels: loadAvailableLocalModels,
          loadLocalModelSelectionMode: loadLocalModelSelectionMode,
          runtimeProvider: runtimeProvider,
          // HYBRID default inference must fail closed; explicit CLOUD is
          // restored through _ordinaryDefaultService when it is selected.
          cloudRuntimeProvider:
              hybridConsentCloudRuntimeProvider ?? cloudRuntimeProvider,
          sessionManager: sessionManager,
          webSearchTool: webSearchTool,
        );

  final Future<AiRuntimeMode> Function() _loadRequestedMode;
  final InferenceService? _ordinaryDefaultService;
  final InferenceService? _hybridCloudOnlyService;
  final InferenceService _localOnlyService;
  final InferenceService _cloudOnlyService;
  final CloudBackgroundExecutionLeaseService? _backgroundExecutionLeaseService;
  final CloudBackgroundExecutionJournal? _backgroundExecutionJournal;
  final CloudBackgroundRecoveryPolicy _backgroundRecoveryPolicy;

  @override
  TokenStream stream(InferenceRequest request) {
    // The Assistant Cloud repository records a failed lookup in system context.
    // Do not invoke a generative provider or replay its cache for this case.
    if ((AssistantWebSearchPolicy.requiresFreshEvidence(request.prompt) ||
            AssistantWebSearchPolicy.isExplicitAnswerVerification(request.prompt) ||
            (AssistantWebSearchPolicy.isExplicitSearchCommand(request.prompt) &&
                AssistantOfficialSourceCatalogue.match(request.prompt) != null)) &&
        (request.systemPrompt?.contains('[WEB SEARCH UNAVAILABLE]') ?? false)) {
      RuntimeEventLog.instance.emit(
        '[ASSISTANT_VERIFICATION] outcome=unavailable reason=required_public_evidence',
      );
      return Stream<InferenceResponse>.value(InferenceResponse.finalChunk(
        text: AssistantWebSearchPolicy.unavailableEvidenceMessage(request.prompt),
        tokensGenerated: 0,
        providerId: 'web_verification_unavailable',
      ));
    }
    switch (request.routeDirective) {
      case InferenceRouteDirective.runtimeDefault:
        if (_ordinaryDefaultService == null) return super.stream(request);
        return _streamDefaultWithMode(request);
      case InferenceRouteDirective.localOnly:
        return _localOnlyService.stream(request);
      case InferenceRouteDirective.cloudOnly:
        if (_hybridCloudOnlyService == null) {
          return _withCloudBackgroundExecution(
            request,
            _cloudOnlyService.stream(request),
          );
        }
        return _streamCloudOnlyWithMode(request);
    }
  }

  // Ordinary CLOUD keeps all existing providers, auth, model selection and
  // cache behavior. HYBRID (including any runtimeDefault caller) uses the
  // consent-gated provider only, so no hidden legacy Cloud fallback is
  // possible when a reviewer denies or a network request fails.
  TokenStream _streamDefaultWithMode(InferenceRequest request) async* {
    final mode = await _loadRequestedMode();
    if (mode == AiRuntimeMode.cloud) {
      yield* _ordinaryDefaultService!.stream(request);
    } else {
      yield* super.stream(request);
    }
  }

  TokenStream _streamCloudOnlyWithMode(InferenceRequest request) async* {
    final mode = await _loadRequestedMode();
    final provider = mode == AiRuntimeMode.hybrid
        ? _hybridCloudOnlyService!
        : _cloudOnlyService;
    yield* _withCloudBackgroundExecution(request, provider.stream(request));
  }

  TokenStream _withCloudBackgroundExecution(
    InferenceRequest request,
    TokenStream delegate,
  ) async* {
    final journal = _backgroundExecutionJournal;
    final interrupted = journal == null
        ? const <CloudBackgroundExecutionRecord>[]
        : await journal.consumeInterruptedForSession(request.sessionId);

    if (interrupted.isNotEmpty) {
      yield InferenceResponse.notice(
        _backgroundRecoveryPolicy.noticeFor(interrupted),
        providerId: request.cloudProviderId,
      );
    }

    final providerHint = request.cloudProviderId ?? 'auto';
    final journalRecord = journal == null
        ? null
        : await journal.begin(
            request: request,
            providerHint: providerHint,
          );

    final leaseService = _backgroundExecutionLeaseService;
    final lease = leaseService == null
        ? null
        : await leaseService.acquire(
            sessionId: request.sessionId,
            providerHint: providerHint,
          );

    var observedProviderId = journalRecord?.providerId;
    try {
      await for (final chunk in delegate) {
        final providerId = chunk.providerId?.trim();
        if (journal != null &&
            journalRecord != null &&
            providerId != null &&
            providerId.isNotEmpty &&
            providerId != observedProviderId) {
          observedProviderId = providerId;
          await journal.observeProvider(journalRecord, providerId);
        }
        yield chunk;
      }
    } finally {
      if (lease != null) {
        await lease.release();
      }
      if (journal != null) {
        await journal.settle(journalRecord);
      }
    }
  }

  @override
  void cancel(String sessionId) {
    // Only one delegate owns a given request, but cancellation is intentionally
    // broadcast so a caller does not need to remember which route was chosen.
    super.cancel(sessionId);
    _localOnlyService.cancel(sessionId);
    _cloudOnlyService.cancel(sessionId);
    _hybridCloudOnlyService?.cancel(sessionId);
    _ordinaryDefaultService?.cancel(sessionId);
  }
}
