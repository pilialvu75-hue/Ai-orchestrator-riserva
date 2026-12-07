import 'package:ai_orchestrator/app_factory/models/workshop_model_assignments.dart';
import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/nvidia_nim_large_models.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';

/// Stable Workshop-facing inference boundary.
///
/// The Workshop and the Assistant are two independent logical brains.
/// They may share low-level runtime infrastructure, but the Workshop must
/// never inherit the model selected by the Assistant.
///
/// Architecture:
///
///   Workshop
///       ↓
///   WorkshopInferenceProviderAdapter
///       ↓
///   Workshop model assignment
///       ↓
///   Inference runtime
///
/// The adapter therefore establishes the Workshop model explicitly before
/// delegating inference to the existing runtime infrastructure.
///
/// IMPORTANT:
///
/// This class does not modify Assistant model selection.
/// The Assistant remains responsible for its own model configuration.
///
/// The Workshop has its own model assignment, beginning with the
/// [AppAiRole.workshopOrchestrator] role.
final class WorkshopInferenceProviderAdapter
    implements RuntimeInferenceProvider {
  WorkshopInferenceProviderAdapter({
    required InferenceService inferenceService,
    String? modelId,
    AppAiRole role = AppAiRole.workshopOrchestrator,
  })  : _inferenceService = inferenceService,
        _role = role,
        _configuredModelId = _normalizeModelId(modelId);

  final InferenceService _inferenceService;
  final AppAiRole _role;
  final String? _configuredModelId;

  /// Logical Workshop role currently requesting inference.
  AppAiRole get role => _role;

  /// Model explicitly configured for this Workshop adapter.
  ///
  /// When null, the adapter uses the Workshop's own role assignment.
  String? get configuredModelId => _configuredModelId;

  /// Effective Workshop model identifier.
  ///
  /// This is deliberately resolved from Workshop configuration and never from
  /// the Assistant's currently selected model.
  String get effectiveModelId {
    final configured = _configuredModelId;
    if (configured != null) {
      return configured;
    }

    final assigned = WorkshopModelAssignments.modelIdFor(_role);

    if (assigned == null || assigned.trim().isEmpty) {
      throw StateError(
        'No Workshop model is assigned to role "${_role.id}".',
      );
    }

    return assigned.trim();
  }

  /// Runs inference using the Workshop model boundary.
  ///
  /// The incoming request may contain a model identifier supplied by another
  /// layer. That value is intentionally not trusted here because the
  /// Workshop must not accidentally inherit Assistant model selection.
  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) {
    if (cancellationToken.isCancelled) {
      return Stream<InferenceResponse>.error(
        StateError(
          'Workshop inference request was cancelled before start.',
        ),
      );
    }

    final workshopModelId = effectiveModelId;
    final descriptor = WorkshopModelCatalogue.findById(workshopModelId);

    if (descriptor == null) {
      return Stream<InferenceResponse>.error(
        StateError(
          'Workshop model "$workshopModelId" is not present in the catalogue.',
        ),
      );
    }

    // LOCAL / explicitly network-free Workshop execution is authoritative.
    // A previously selected remote role model must never silently override it.
    if (request.isOffline && descriptor.source == AiModelSource.cloud) {
      return Stream<InferenceResponse>.error(
        StateError(
          'Workshop LOCAL request cannot route role "${_role.id}" '
          'to cloud model "$workshopModelId". Select an installed local '
          'model for this role.',
        ),
      );
    }

    if (descriptor.source == AiModelSource.cloud) {
      final providerId = descriptor.cloudProviderId?.trim();
      if (providerId == null || providerId.isEmpty) {
        return Stream<InferenceResponse>.error(
          StateError(
            'Cloud Workshop model "$workshopModelId" has no provider binding.',
          ),
        );
      }

      // Reasoning-heavy hosted coding models need room for reasoning and
      // the final structured proposal. The historical local budget is not
      // sufficient for this class of model. Keep the larger allowance remote
      // and bounded; do not alter local memory geometry or cloud authorization.
      final hostedEngineerBudget = _role == AppAiRole.engineer &&
              providerId == 'nvidiaNim' &&
              NvidiaNimLargeModels.isKnownPrototype(workshopModelId) &&
              request.preserveMaxTokens &&
              request.maxTokens >= 512 &&
              request.maxTokens < 4096
          ? 4096
          : request.maxTokens;
      final workshopRequest = request.copyWith(
        maxTokens: hostedEngineerBudget,
        modelId: workshopModelId,
        discardModelPath: true,
        callerCancellationToken: cancellationToken,
        routeDirective: InferenceRouteDirective.cloudOnly,
        cloudProviderId: providerId,
        // A role assignment is an explicit Cantiere decision. Do not silently
        // switch provider inside the same structured task; retries/checkpoints
        // remain owned by the Workshop executor.
        allowCloudProviderFailover: false,
      );

      return _inferenceService.stream(workshopRequest);
    }

    final workshopRequest = request.copyWith(
      modelId: workshopModelId,
      // A path for another model must not override the role assignment.
      discardModelPath: request.modelId?.trim() != workshopModelId,
      callerCancellationToken: cancellationToken,
    );

    return _inferenceService.stream(
      workshopRequest,
    );
  }

  /// Cancels an active Workshop inference session.
  ///
  /// The Workshop exposes only its own cancellation boundary and does not
  /// require callers to access Assistant internals directly.
  void cancel(
    String sessionId,
  ) {
    final normalizedSessionId = sessionId.trim();

    if (normalizedSessionId.isEmpty) {
      return;
    }

    _inferenceService.cancel(
      normalizedSessionId,
    );
  }

  static String? _normalizeModelId(String? value) {
    final normalized = value?.trim();

    if (normalized == null || normalized.isEmpty) {
      return null;
    }

    return normalized;
  }
}
