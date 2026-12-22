import 'dart:convert';

import 'package:ai_orchestrator/core/ai/entities/ai_request.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/claude_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/copilot_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/copilot_official_capability.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/models/ai_request_model.dart';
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
  test('Copilot data entry checks only the configured SDK model', () async {
    var runs = 0;
    final source = CopilotDataSource(
      officialCapabilityProbe: CopilotOfficialCapabilityProbe(
        isWindows: true,
        readVerifiedComparatorOutput: () async {
          runs++;
          return utf8.encode(
            '{"status":"catalog_received","requestedModelAvailable":false}',
          );
        },
      ),
      httpClient: MockClient((_) async => fail('No direct HTTP permitted')),
    );
    expect(
      await source.checkOfficialModel(
        const AiRequestModel(prompt: '', modelId: 'other-model'),
      ),
      CopilotOfficialCapability.inconclusive,
    );
    expect(runs, 0);
    expect(
      await source.checkOfficialModel(
        const AiRequestModel(prompt: '', modelId: 'gpt-6.2-sol'),
      ),
      CopilotOfficialCapability.modelUnavailable,
    );
    expect(runs, 1);
  });

  test('Copilot capability does not run on Android or without a runner',
      () async {
    const request = AiRequestModel(prompt: '', modelId: 'gpt-6.2-sol');
    expect(await CopilotDataSource().checkOfficialModel(request),
        CopilotOfficialCapability.unavailable);
    final unsupported = CopilotDataSource(
      officialCapabilityProbe: CopilotOfficialCapabilityProbe(
        isWindows: false,
        readVerifiedComparatorOutput: () async =>
            fail('Unsupported platform must not run a helper'),
      ),
    );
    expect(await unsupported.checkOfficialModel(request),
        CopilotOfficialCapability.unsupportedPlatform);
  });

  test('Copilot capability rejects unexpected stdout fields', () async {
    final probe = CopilotOfficialCapabilityProbe(
      isWindows: true,
      readVerifiedComparatorOutput: () async => utf8.encode(
        '{"status":"catalog_received","requestedModelAvailable":true,'
        '"account":"must not surface"}',
      ),
    );
    expect(await probe.checkModel('gpt-6.2-sol'),
        CopilotOfficialCapability.inconclusive);
  });

  test('existing completion never calls the read-only capability runner',
      () async {
    final source = CopilotDataSource(
      apiKeyProvider: () => 'fixture-only',
      officialCapabilityProbe: CopilotOfficialCapabilityProbe(
        isWindows: true,
        readVerifiedComparatorOutput: () async =>
            fail('An ordinary reply must not run the comparator'),
      ),
      httpClient: MockClient((_) async => http.Response(
            '{"model":"fixture","choices":[{"message":{"content":"ok"}}]}',
            200,
          )),
    );
    final response = await source.complete(
      const AiRequestModel(prompt: 'hello', modelId: 'gpt-6.2-sol'),
    );
    expect(response.text, 'ok');
  });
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
}
