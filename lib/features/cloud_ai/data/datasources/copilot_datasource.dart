import 'dart:convert';

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/error/exceptions.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_credential_store.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/models/ai_request_model.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/models/ai_response_model.dart';
import 'package:http/http.dart' as http;

/// The saved Copilot model is known to have been retired by GitHub.
class CopilotModelRetiredException implements Exception {
  const CopilotModelRetiredException();
}

/// The direct provider has no configured credential; no request was sent.
class CopilotCredentialMissingException implements Exception {
  const CopilotCredentialMissingException();
}

/// The provided token is not a valid GitHub Copilot token format.
/// Valid formats: gho_ (OAuth user), ghu_ (GitHub App user), github_pat_ (fine-grained PAT).
/// Classic PAT (ghp_) is deprecated and not supported.
class CopilotInvalidTokenException implements Exception {
  const CopilotInvalidTokenException();
}

/// Only reasons we can surface without retaining untrusted provider text.
enum CopilotBadRequestReason {
  unknown,
  modelNotAvailable,
  temperatureRejected,
  maxTokensRejected,
}

class CopilotBadRequestException extends CloudHttpException {
  const CopilotBadRequestException(this.reason)
      : super(provider: 'copilot', statusCode: 400, message: '');

  final CopilotBadRequestReason reason;
}

class CopilotDataSource {
  CopilotDataSource({
    String apiKey = '',
    String Function()? apiKeyProvider,
    http.Client? httpClient,
    this.model = 'gpt-5.6-terra',
  })  : _apiKeyProvider = apiKeyProvider ??
            (() => CloudCredentialStore.instance.secretFor('copilot') ?? apiKey),
        _client = httpClient ?? http.Client();

  final String Function() _apiKeyProvider;
  final String model;
  final http.Client _client;

  String get apiKey => _apiKeyProvider().trim();
  bool get isConfigured => apiKey.isNotEmpty;

  Future<AiResponseModel> complete(AiRequestModel request) async {
    final credential = apiKey;
    if (credential.isEmpty) {
      throw const CopilotCredentialMissingException();
    }

    final resolvedModel = _modelFor(request);
    // Do not guess or silently substitute another model. The replacement
    // must be selected explicitly and be available to this Copilot account.
    if (resolvedModel.trim().toLowerCase() == 'gpt-5.6-terra') {
      throw const CopilotModelRetiredException();
    }
    // Validate token format: GitHub Copilot requires OAuth token (gho_, ghu_)
    // or fine-grained PAT (github_pat_). Classic PAT (ghp_) is deprecated.
    if (!_isValidCopilotToken(credential)) {
      throw const CopilotInvalidTokenException();
    }
    final uri = Uri.parse(AppConstants.copilotChatUrl);
    final body = jsonEncode(
      request.toCopilotJson(model: resolvedModel),
    );

    final response = await _client.post(
      uri,
      headers: <String, String>{
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $credential',
      },
      body: body,
    );

    if (response.statusCode == 200) {
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      return AiResponseModel.fromOpenAiJson(json);
    }

    if (response.statusCode == 400) {
      throw CopilotBadRequestException(_badRequestReason(response));
    }

    throw CloudHttpException(
      provider: 'copilot',
      statusCode: response.statusCode,
      message: response.body,
      retryAfter: _retryAfter(response),
    );
  }

  CopilotBadRequestReason _badRequestReason(http.Response response) {
    // Limit parsing work and never use the upstream message or headers as
    // instructions. Only exact structured tokens select fixed app text.
    if (response.bodyBytes.length > 8192) {
      return CopilotBadRequestReason.unknown;
    }
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        return CopilotBadRequestReason.unknown;
      }
      final error = decoded['error'];
      if (error is! Map<String, dynamic>) {
        return CopilotBadRequestReason.unknown;
      }
      return switch ((error['code'], error['param'])) {
        ('model_not_found', null) ||
        ('model_not_found', 'model') =>
          CopilotBadRequestReason.modelNotAvailable,
        ('unsupported_parameter', 'temperature') ||
        ('unsupported_value', 'temperature') =>
          CopilotBadRequestReason.temperatureRejected,
        ('unsupported_parameter', 'max_tokens') ||
        ('unsupported_value', 'max_tokens') =>
          CopilotBadRequestReason.maxTokensRejected,
        _ => CopilotBadRequestReason.unknown,
      };
    } on FormatException {
      return CopilotBadRequestReason.unknown;
    }
  }

  String _modelFor(AiRequestModel request) {
    final requested = request.modelId?.trim();
    return requested != null && requested.isNotEmpty ? requested : model;
  }

  Duration? _retryAfter(http.Response response) {
    final seconds = int.tryParse(response.headers['retry-after'] ?? '');
    return seconds == null || seconds < 0 ? null : Duration(seconds: seconds);
  }

  /// Validates that the token is in a supported GitHub Copilot format.
  /// Supported: gho_ (OAuth user), ghu_ (GitHub App user), github_pat_ (fine-grained PAT).
  /// Not supported: ghp_ (classic PAT, deprecated).
  bool _isValidCopilotToken(String token) {
    final trimmed = token.trim();
    if (trimmed.isEmpty) return false;
    // Classic PAT (ghp_) is deprecated and not supported by Copilot SDK
    if (trimmed.startsWith('ghp_')) return false;
    // Supported formats
    if (trimmed.startsWith('gho_')) return true; // OAuth user access token
    if (trimmed.startsWith('ghu_')) return true; // GitHub App user access token
    if (trimmed.startsWith('github_pat_')) return true; // Fine-grained PAT
    // Unknown format - allow but will likely fail at API level
    return true;
  }
}
