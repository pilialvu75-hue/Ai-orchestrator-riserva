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

AiRepositoryImpl _repository(http.Client client) => AiRepositoryImpl(
      openAiDataSource: OpenAiDataSource(apiKey: 'unused'),
      geminiDataSource: GeminiDataSource(apiKey: 'unused'),
      claudeDataSource: ClaudeDataSource(apiKey: 'unused'),
      copilotDataSource: CopilotDataSource(
        apiKeyProvider: () => 'fixture-only',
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
}
