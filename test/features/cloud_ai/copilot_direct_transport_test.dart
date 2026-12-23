import 'dart:convert';

import 'package:ai_orchestrator/core/ai/entities/ai_request.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/claude_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/copilot_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/gemini_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/openai_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/repositories/ai_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

AiRepositoryImpl _repository(http.Client client,
        {String credential = 'fixture-only'}) =>
    AiRepositoryImpl(
      openAiDataSource: OpenAiDataSource(apiKey: 'unused'),
      geminiDataSource: GeminiDataSource(apiKey: 'unused'),
      claudeDataSource: ClaudeDataSource(apiKey: 'unused'),
      copilotDataSource: CopilotDataSource(
        apiKeyProvider: () => credential,
        httpClient: client,
      ),
    );

void main() {
  test('manual Copilot rejects the retired default without sending', () async {
    final repository = _repository(
      MockClient((_) async => fail('The retired model must not be sent.')),
    );
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello'),
    );

    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.unsupported);
      expect(cloud.statusCode, isNull);
      expect(cloud.retryable, isFalse);
      expect(cloud.message, contains('retired GPT-5.6 Terra'));
    }, (_) => fail('Retired model must not report a response.'));
  });

  test('manual direct HTTP 400 is actionable but not guessed', () async {
    var requests = 0;
    final repository = _repository(MockClient((request) async {
      requests++;
      expect((jsonDecode(request.body) as Map<String, dynamic>)['model'],
          'fixture-model');
      return http.Response('private upstream text', 400);
    }));

    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );

    expect(requests, 1);
    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.other);
      expect(cloud.statusCode, 400);
      expect(cloud.retryable, isFalse);
      expect(cloud.message, contains('official Copilot client'));
      expect(cloud.message, isNot(contains('private upstream text')));
    }, (_) => fail('HTTP 400 must not report success.'));
  });

  final structuredErrors = <(String, Object?, CloudFailureKind, String)>[
    ('model_not_found', 'model', CloudFailureKind.unsupported,
        'selected model is unavailable'),
    ('unsupported_parameter', 'max_tokens', CloudFailureKind.other,
        'rejected the output-length option'),
    ('unsupported_value', 'temperature', CloudFailureKind.other,
        'rejected the temperature option'),
    ('unsupported_parameter', 'not-an-allowlisted-field', CloudFailureKind.other,
        'official Copilot client'),
    ('unverified_code', 'temperature', CloudFailureKind.other,
        'official Copilot client'),
  ];
  for (final (code, param, kind, expected) in structuredErrors) {
    test('Copilot 400 keeps only fixed diagnostic text: $code/$param',
        () async {
      const privateText = 'private text from the provider';
      var requests = 0;
      final repository = _repository(MockClient((_) async {
        requests++;
        return http.Response(
          jsonEncode({
            'error': {'code': code, 'param': param, 'message': privateText},
          }),
          400,
        );
      }));
      final result = await repository.sendQueryWithProvider(
        'copilot',
        const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
      );
      expect(requests, 1);
      result.fold((failure) {
        final cloud = failure as CloudFailure;
        expect(cloud.kind, kind);
        expect(cloud.statusCode, 400);
        expect(cloud.retryable, isFalse);
        expect(cloud.message, contains(expected));
        expect(cloud.message, isNot(contains(privateText)));
      }, (_) => fail('HTTP 400 must not report success.'));
    });
  }

  test('oversized Copilot 400 body remains opaque', () async {
    final repository = _repository(MockClient((_) async {
      return http.Response(
        jsonEncode({
          'error': {'code': 'model_not_found', 'message': 's' * 8200},
        }),
        400,
      );
    }));
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );
    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.other);
      expect(cloud.message, contains('official Copilot client'));
    }, (_) => fail('HTTP 400 must not report success.'));
  });

  test('a successful explicitly selected model is unchanged', () async {
    final repository = _repository(MockClient((request) async {
      expect((jsonDecode(request.body) as Map<String, dynamic>)['model'],
          'fixture-model');
      return http.Response(
        '{"model":"fixture-model","choices":[{"message":{"content":"hello"},"finish_reason":"stop"}]}',
        200,
      );
    }));

    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );

    result.fold((_) => fail('Successful explicit-model response was lost.'),
        (response) => expect(response.text, 'hello'));
  });

  test('manual Copilot without a credential fails locally as authentication',
      () async {
    final repository = _repository(
      MockClient((_) async => fail('A missing credential must not issue HTTP.')),
      credential: '  ',
    );
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );
    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.authentication);
      expect(cloud.statusCode, isNull);
      expect(cloud.retryable, isFalse);
      expect(cloud.message, contains('No credential'));
    }, (_) => fail('Missing credential must not report a response.'));
  });

  test('classic PAT (ghp_) is rejected before sending', () async {
    final repository = _repository(
      MockClient((_) async => fail('Classic PAT must not be sent.')),
      credential: 'ghp_classic_pat_token',
    );
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );
    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.authentication);
      expect(cloud.statusCode, isNull);
      expect(cloud.retryable, isFalse);
      expect(cloud.message, contains('ghp_'));
    }, (_) => fail('Classic PAT must not report a response.'));
  });

  test('OAuth token (gho_) is accepted and sent', () async {
    var requests = 0;
    final repository = _repository(MockClient((request) async {
      requests++;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['model'], 'fixture-model');
      // Copilot payload should not include temperature or max_tokens
      expect(body.containsKey('temperature'), isFalse);
      expect(body.containsKey('max_tokens'), isFalse);
      return http.Response(
        '{"model":"fixture-model","choices":[{"message":{"content":"hello"},"finish_reason":"stop"}]}',
        200,
      );
    }), credential: 'gho_oauth_token');
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model', temperature: 0.7, maxTokens: 1000),
    );
    expect(requests, 1);
    result.fold((_) => fail('Valid OAuth token must succeed.'),
        (response) => expect(response.text, 'hello'));
  });

  test('GitHub App token (ghu_) is accepted and sent', () async {
    var requests = 0;
    final repository = _repository(MockClient((request) async {
      requests++;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['model'], 'fixture-model');
      expect(body.containsKey('temperature'), isFalse);
      expect(body.containsKey('max_tokens'), isFalse);
      return http.Response(
        '{"model":"fixture-model","choices":[{"message":{"content":"hello"},"finish_reason":"stop"}]}',
        200,
      );
    }), credential: 'ghu_github_app_token');
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );
    expect(requests, 1);
    result.fold((_) => fail('Valid GitHub App token must succeed.'),
        (response) => expect(response.text, 'hello'));
  });

  test('fine-grained PAT (github_pat_) is accepted and sent', () async {
    var requests = 0;
    final repository = _repository(MockClient((request) async {
      requests++;
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['model'], 'fixture-model');
      expect(body.containsKey('temperature'), isFalse);
      expect(body.containsKey('max_tokens'), isFalse);
      return http.Response(
        '{"model":"fixture-model","choices":[{"message":{"content":"hello"},"finish_reason":"stop"}]}',
        200,
      );
    }), credential: 'github_pat_fine_grained_token');
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );
    expect(requests, 1);
    result.fold((_) => fail('Valid fine-grained PAT must succeed.'),
        (response) => expect(response.text, 'hello'));
  });

  test('Copilot 400 error message mentions SDK login difference', () async {
    var requests = 0;
    final repository = _repository(MockClient((_) async {
      requests++;
      return http.Response('private upstream text', 400);
    }));
    final result = await repository.sendQueryWithProvider(
      'copilot',
      const AiRequest(prompt: 'hello', modelId: 'fixture-model'),
    );
    expect(requests, 1);
    result.fold((failure) {
      final cloud = failure as CloudFailure;
      expect(cloud.kind, CloudFailureKind.other);
      expect(cloud.statusCode, 400);
      expect(cloud.retryable, isFalse);
      expect(cloud.message, contains('official Copilot client'));
      expect(cloud.message, contains('does not use Copilot SDK login'));
      expect(cloud.message, contains('another provider already configured'));
      expect(cloud.message, contains('Do not change tokens or spending settings'));
    }, (_) => fail('HTTP 400 must not report success.'));
  });
}
