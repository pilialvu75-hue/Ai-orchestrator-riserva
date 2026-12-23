import 'package:ai_orchestrator/core/diagnostics/cloud_routing_diagnostics.dart';
import 'package:ai_orchestrator/core/error/exceptions.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_completion.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_provider_catalog.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/claude_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/copilot_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/custom_cloud_provider_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/gemini_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/grok_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/openai_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/models/ai_request_model.dart';
import 'package:ai_orchestrator/features/cloud_ai/domain/entities/ai_request.dart';
import 'package:ai_orchestrator/features/cloud_ai/domain/entities/ai_response.dart';
import 'package:ai_orchestrator/features/cloud_ai/domain/repositories/ai_repository.dart';
import 'package:dartz/dartz.dart';

enum ActiveAiProvider { openAi, gemini, claude, grok, copilot }

class AiRepositoryImpl implements AiRepository {
  AiRepositoryImpl({
    required this.openAiDataSource,
    required this.geminiDataSource,
    required this.claudeDataSource,
    this.grokDataSource,
    this.copilotDataSource,
    CustomCloudProviderDataSource? customCloudProviderDataSource,
    ActiveAiProvider activeAiProvider = ActiveAiProvider.openAi,
  })  : _customCloudProviderDataSource =
            customCloudProviderDataSource ?? CustomCloudProviderDataSource(),
        _activeProviderId = activeAiProvider.name;

  final OpenAiDataSource openAiDataSource;
  final GeminiDataSource geminiDataSource;
  final ClaudeDataSource claudeDataSource;
  final GrokDataSource? grokDataSource;
  final CopilotDataSource? copilotDataSource;
  final CustomCloudProviderDataSource _customCloudProviderDataSource;

  String _activeProviderId;

  @override
  String get activeProvider => _activeProviderId;

  @override
  List<String> get supportedProviders =>
      List<String>.unmodifiable(CloudProviderCatalog.supportedProviders);

  @override
  void setProvider(String providerName) {
    final normalized = providerName.trim();
    _activeProviderId = CloudProviderCatalog.definitionFor(normalized) != null
        ? normalized
        : ActiveAiProvider.openAi.name;
  }

  @override
  String providerDisplayName([String? providerName]) {
    final requested = providerName == null ? _activeProviderId : providerName;
    return CloudProviderCatalog.definitionFor(requested)?.displayName ?? requested;
  }

  @override
  String? validateProviderConfiguration([String? providerName]) {
    final requested = (providerName ?? _activeProviderId).trim();
    if (CloudProviderCatalog.definitionFor(requested) == null) {
      return 'Selected cloud AI provider is not supported. Please choose another provider in Settings.';
    }
    if (isProviderAvailable(requested)) {
      return null;
    }
    return 'Cloud AI provider not configured. Please add an API key or switch to Local AI mode.';
  }

  @override
  bool isProviderAvailable(String providerName) {
    final requested = providerName.trim();
    if (CloudProviderCatalog.isCustom(requested)) {
      return _customCloudProviderDataSource.isConfigured(requested);
    }

    final provider = _builtInProviderFromName(requested);
    if (provider == null) return false;
    return _isConfigured(provider);
  }

  @override
  Future<Either<Failure, AiResponse>> sendQuery(AiRequest request) async {
    return sendQueryWithProvider(_activeProviderId, request);
  }

  @override
  Future<Either<Failure, AiResponse>> sendQueryWithProvider(
    String providerName,
    AiRequest request,
  ) async {
    final requested = providerName.trim();
    CloudRoutingDiagnostics.attempt(
      providerId: requested,
      taskType: request.taskType,
    );

    try {
      final model = AiRequestModel.fromEntity(request);
      final AiResponse response;

      if (CloudProviderCatalog.isCustom(requested)) {
        response = await _customCloudProviderDataSource.complete(requested, model);
      } else {
        final provider = _builtInProviderFromName(requested);
        if (provider == null) {
          const failure = CloudFailure(
            'Selected cloud AI provider is not supported. Please choose another provider in Settings.',
            kind: CloudFailureKind.unsupported,
          );
          _logFailure(requested, request.taskType, failure);
          return const Left(failure);
        }

        // Explicit routed requests never mutate the global user preference.
        switch (provider) {
          case ActiveAiProvider.openAi:
            response = await openAiDataSource.complete(model);
            break;
          case ActiveAiProvider.gemini:
            response = await geminiDataSource.complete(model);
            break;
          case ActiveAiProvider.claude:
            response = await claudeDataSource.complete(model);
            break;
          case ActiveAiProvider.grok:
            if (grokDataSource == null) {
              const failure = CloudFailure(
                'Grok API key not configured',
                kind: CloudFailureKind.authentication,
              );
              _logFailure(requested, request.taskType, failure);
              return const Left(failure);
            }
            response = await grokDataSource!.complete(model);
            break;
          case ActiveAiProvider.copilot:
            if (copilotDataSource == null) {
              const failure = CloudFailure(
                'Copilot API key not configured',
                kind: CloudFailureKind.authentication,
              );
              _logFailure(requested, request.taskType, failure);
              return const Left(failure);
            }
            response = await copilotDataSource!.complete(model);
            break;
        }
      }

      final completionFailure = _validateCompletion(requested, response);
      if (completionFailure != null) {
        _logFailure(requested, request.taskType, completionFailure);
        return Left(completionFailure);
      }

      CloudRoutingDiagnostics.success(
        providerId: requested,
        taskType: request.taskType,
      );
      return Right(response);
    } on NetworkException catch (e) {
      final failure = CloudFailure(
        e.message,
        kind: CloudFailureKind.network,
        retryable: true,
      );
      _logFailure(requested, request.taskType, failure);
      return Left(failure);
    } on CopilotModelRetiredException {
      const failure = CloudFailure(
        'GitHub Copilot retired GPT-5.6 Terra. Select a model available '
        'to your account in Settings.',
        kind: CloudFailureKind.unsupported,
      );
      _logFailure(requested, request.taskType, failure);
      return const Left(failure);
    } on CopilotCredentialMissingException {
      const failure = CloudFailure(
        'No credential is configured for the direct Copilot connection. '
        'Choose an already configured provider for this chat.',
        kind: CloudFailureKind.authentication,
      );
      _logFailure(requested, request.taskType, failure);
      return const Left(failure);
    } on CopilotInvalidTokenException {
      const failure = CloudFailure(
        'The configured GitHub Copilot token format is not supported. '
        'Use a GitHub OAuth token (gho_), GitHub App token (ghu_), '
        'or fine-grained PAT (github_pat_). Classic PAT (ghp_) is deprecated.',
        kind: CloudFailureKind.authentication,
      );
      _logFailure(requested, request.taskType, failure);
      return const Left(failure);
    } on CloudHttpException catch (e) {
      CloudRoutingDiagnostics.httpFailure(
        providerId: requested,
        modelId: request.modelId,
        statusCode: e.statusCode,
        retryAfter: e.retryAfter,
        responseBody: e.message,
      );
      final failure = _mapHttpFailure(e, requested);
      _logFailure(requested, request.taskType, failure);
      return Left(failure);
    } on ServerException catch (e) {
      final failure = CloudFailure(
        e.message,
        kind: CloudFailureKind.other,
      );
      _logFailure(requested, request.taskType, failure);
      return Left(failure);
    } catch (e) {
      final failure = CloudFailure(
        e.toString(),
        kind: CloudFailureKind.other,
      );
      _logFailure(requested, request.taskType, failure);
      return Left(failure);
    }
  }

  CloudFailure? _validateCompletion(String provider, AiResponse response) {
    if (response.text.trim().isEmpty) {
      return CloudFailure(
        '${providerDisplayName(provider)} returned an empty response.',
        kind: CloudFailureKind.emptyOutput,
        retryable: true,
      );
    }

    if (response is! CloudCompletionAware) return null;
    final completion = response as CloudCompletionAware;

    switch (completion.completionStatus) {
      case CloudCompletionStatus.complete:
      case CloudCompletionStatus.unknown:
        return null;
      case CloudCompletionStatus.incomplete:
        final reason = completion.providerFinishReason?.trim();
        return CloudFailure(
          '${providerDisplayName(provider)} response was incomplete'
          '${reason == null || reason.isEmpty ? '.' : ' ($reason).'}',
          kind: CloudFailureKind.incompleteOutput,
          retryable: true,
        );
      case CloudCompletionStatus.blocked:
        final reason = completion.providerFinishReason?.trim();
        return CloudFailure(
          '${providerDisplayName(provider)} blocked the response'
          '${reason == null || reason.isEmpty ? '.' : ' ($reason).'}',
          kind: CloudFailureKind.other,
        );
    }
  }

  CloudFailure _mapHttpFailure(CloudHttpException error, String provider) {
    final status = error.statusCode;
    final body = error.message.toLowerCase();
    final display = providerDisplayName(provider);

    if (status == 401 || status == 403) {
      return CloudFailure(
        '$display authentication failed.',
        kind: CloudFailureKind.authentication,
        statusCode: status,
      );
    }
    if (error.provider == 'copilot' && status == 400) {
      final reason = error is CopilotBadRequestException
          ? error.reason
          : CopilotBadRequestReason.unknown;
      final detail = switch (reason) {
        CopilotBadRequestReason.modelNotAvailable =>
          'GitHub Copilot reports that the selected model is unavailable. '
              'Check the model list in the official Copilot client.',
        CopilotBadRequestReason.temperatureRejected =>
          'GitHub Copilot rejected the temperature option sent by this app. '
              'Changing the token or spending settings will not fix this option.',
        CopilotBadRequestReason.maxTokensRejected =>
          'GitHub Copilot rejected the output-length option sent by this app. '
              'Changing the token or spending settings will not fix this option.',
        CopilotBadRequestReason.unknown =>
          'This app connection does not use Copilot SDK login. '
              'Verify model availability in the official Copilot client; '
              'working there does not confirm access through this connection. '
              'For this chat, choose another provider already configured in the app. '
              'Do not change tokens or spending settings based on this error alone.',
      };
      return CloudFailure(
        'GitHub Copilot rejected the direct request (HTTP 400). $detail',
        kind: reason == CopilotBadRequestReason.modelNotAvailable
            ? CloudFailureKind.unsupported
            : CloudFailureKind.other,
        statusCode: status,
      );
    }
    if (status == 402) {
      // Payment required must not look like a transient generic API error.
      // AUTO may try another authorized provider, never purchase credits.
      return CloudFailure(
        '$display quota or credit unavailable.',
        kind: CloudFailureKind.quota,
        statusCode: status,
        retryAfter: error.retryAfter,
      );
    }
    if (status == 429) {
      final quota = body.contains('quota') ||
          body.contains('credit') ||
          body.contains('insufficient');
      return CloudFailure(
        quota ? '$display quota unavailable.' : '$display rate limit reached.',
        kind: quota ? CloudFailureKind.quota : CloudFailureKind.rateLimit,
        statusCode: status,
        retryable: true,
        retryAfter: error.retryAfter,
      );
    }
    if (status == 502 || status == 503 || status == 504) {
      return CloudFailure(
        '$display provider temporarily overloaded (HTTP $status).',
        kind: CloudFailureKind.providerUnavailable,
        statusCode: status,
        retryable: true,
        retryAfter: error.retryAfter,
      );
    }

    return CloudFailure(
      '$display API error $status.',
      kind: CloudFailureKind.other,
      statusCode: status,
      retryable: status >= 500,
      retryAfter: error.retryAfter,
    );
  }

  void _logFailure(String provider, String? taskType, Failure failure) {
    CloudRoutingDiagnostics.failure(
      providerId: provider,
      taskType: taskType,
      failure: failure,
    );
  }

  ActiveAiProvider? _builtInProviderFromName(String? providerName) {
    if (providerName == null) return null;
    for (final provider in ActiveAiProvider.values) {
      if (provider.name == providerName) {
        return provider;
      }
    }
    return null;
  }

  bool _isConfigured(ActiveAiProvider provider) {
    switch (provider) {
      case ActiveAiProvider.openAi:
        return openAiDataSource.isConfigured;
      case ActiveAiProvider.gemini:
        return geminiDataSource.isConfigured;
      case ActiveAiProvider.claude:
        return claudeDataSource.isConfigured;
      case ActiveAiProvider.grok:
        return grokDataSource?.isConfigured ?? false;
      case ActiveAiProvider.copilot:
        return copilotDataSource?.isConfigured ?? false;
    }
  }
}
