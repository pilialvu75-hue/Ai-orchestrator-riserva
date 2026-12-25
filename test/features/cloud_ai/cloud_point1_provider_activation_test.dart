import 'dart:convert';

import 'package:ai_orchestrator/core/ai/entities/ai_request.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/claude_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/custom_cloud_provider_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/gemini_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/openai_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/repositories/ai_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('Cloud Point 1.5 provider-neutral system routes', () {
    test('Groq, NVIDIA NIM, Mistral and OpenRouter execute through repository',
        () async {
      final requestedHosts = <String>[];
      final client = MockClient((request) async {
        requestedHosts.add(request.url.host);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode(<String, dynamic>{
            'model': body['model'],
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'message': <String, dynamic>{'content': 'provider works'},
                'finish_reason': 'stop',
              },
            ],
            'usage': <String, dynamic>{'total_tokens': 7},
          }),
          200,
        );
      });
      final repository = _repository(client);

      for (final provider in <String>[
        'groq',
        'nvidiaNim',
        'mistral',
        'openRouter',
      ]) {
        expect(repository.supportedProviders, contains(provider),
            reason: provider);
        expect(repository.isProviderAvailable(provider), isTrue,
            reason: provider);
        final result = await repository.sendQueryWithProvider(
          provider,
          const AiRequest(prompt: 'test'),
        );
        result.fold(
          (failure) => fail('$provider failed: ${failure.message}'),
          (response) => expect(response.text, 'provider works',
              reason: provider),
        );
      }

      expect(
        requestedHosts,
        <String>[
          'api.groq.com',
          'integrate.api.nvidia.com',
          'api.mistral.ai',
          'openrouter.ai',
        ],
      );
    });

    test('hosted Nemotron actual repository route requests bounded JSON, not default SSE',
        () async {
      final baseline = <String, String>{
        'Rispondi esattamente: ciao mondo': 'ciao mondo',
        'Quanto fa 17×23?': '391',
        'Qual è il codice in un allegato che non hai ricevuto?':
            'Non ho ricevuto un allegato.',
      };
      var calls = 0;
      final repository = _repository(MockClient((request) async {
        calls++;
        expect(request.url.toString(),
          'https://integrate.api.nvidia.com/v1/chat/completions');
        expect(request.headers['accept'], 'application/json');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], 'nvidia/nemotron-3-ultra-550b-a55b');
        expect(body['stream'], isFalse);
        expect(body['max_tokens'], 2048);
        expect(body['chat_template_kwargs'], {'enable_thinking': false});
        final messages = body['messages'] as List;
        expect(messages, hasLength(1));
        final prompt = (messages.single as Map)['content'] as String;
        expect(baseline, contains(prompt));
        // These are synthetic parser fixtures, not a model-quality result.
        return http.Response(jsonEncode({
          'model': body['model'],
          'choices': [{
            'message': {
              'content': baseline[prompt],
              'reasoning_content': 'Synthetic reasoning must stay hidden',
            },
            'finish_reason': 'stop',
          }],
          'usage': {'total_tokens': 7},
        }), 200);
      }));
      for (final entry in baseline.entries) {
        final response = await repository.sendQueryWithProvider(
          'nvidiaNim',
          AiRequest(prompt: entry.key, taskType: 'general', maxTokens: 512),
        );
        response.fold(
          (failure) => fail(failure.message),
          (answer) => expect(answer.text, entry.value),
        );
      }
      expect(calls, baseline.length);
    });

    test('hosted Nemotron complex task retains thinking, reserves final output and preserves history',
        () async {
      final repository = _repository(MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['stream'], isFalse);
        expect(body['max_tokens'], 4096);
        expect(body['chat_template_kwargs'], {
          'enable_thinking': true,
          'reasoning_budget': 2048,
        });
        expect(body['messages'], [
          {'role': 'system', 'content': 'Be precise.'},
          {'role': 'user', 'content': 'First user turn\n\nSecond user turn'},
          {'role': 'assistant', 'content': 'Prior answer'},
          {'role': 'user', 'content': 'Interrupted request\n\nAnalyze the bug.'},
        ]);
        return http.Response(jsonEncode({
          'model': body['model'],
          'choices': [{
            'message': {'content': 'Completed answer'},
            'finish_reason': 'stop',
          }],
          'usage': {'total_tokens': 11},
        }), 200);
      }));
      final response = await repository.sendQueryWithProvider(
        'nvidiaNim', const AiRequest(
          prompt: 'Analyze the bug.',
          systemPrompt: 'Be precise.',
          taskType: 'coding',
          maxTokens: 4096,
          messages: [
            AiMessage(role: AiMessageRole.user, content: 'First user turn'),
            AiMessage(role: AiMessageRole.user, content: 'Second user turn'),
            AiMessage(role: AiMessageRole.assistant, content: 'Prior answer'),
            AiMessage(role: AiMessageRole.user, content: 'Interrupted request'),
          ],
        ),
      );
      response.fold(
        (failure) => fail(failure.message),
        (answer) => expect(answer.text, 'Completed answer'),
      );
    });

    test('unexpected SSE or pending Nemotron receipts are not final answers or raw logs',
        () async {
      for (final (status, body) in [
        (200, 'data: {"reasoning_content":"synthetic-private-output"}'),
        (202, '{"requestId":"synthetic-private-output"}'),
      ]) {
        final repository = _repository(MockClient((_) async =>
          http.Response(body, status)));
        final response = await repository.sendQueryWithProvider(
          'nvidiaNim', const AiRequest(prompt: 'hello', taskType: 'general'),
        );
        response.fold((failure) {
          expect(failure.message, isNot(contains('synthetic-private-output')));
          expect(failure.message, contains(
            status == 202 ? 'pending' : 'valid JSON completion',
          ));
        }, (_) => fail('A receipt or SSE is not a complete JSON answer'));
      }
    });

    test('other NVIDIA models retain their existing payload contract', () async {
      final repository = _repository(MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], 'moonshotai/kimi-k2.6');
        expect(body.containsKey('chat_template_kwargs'), isFalse);
        expect(body.containsKey('stream'), isFalse);
        return http.Response(jsonEncode({
          'model': body['model'],
          'choices': [{
            'message': {'content': 'Other model fixture'},
            'finish_reason': 'stop',
          }],
        }), 200);
      }));
      final response = await repository.sendQueryWithProvider(
        'nvidiaNim', const AiRequest(prompt: 'hello',
          modelId: 'moonshotai/kimi-k2.6', taskType: 'general'),
      );
      response.fold((failure) => fail(failure.message),
        (answer) => expect(answer.text, 'Other model fixture'));
    });

    test('Mistral HTTP 402 is quota exhaustion without secret leakage', () async {
      final repository = _repository(MockClient((_) async =>
        http.Response('{"error":"quota secret-test-value"}', 402)));
      final result = await repository.sendQueryWithProvider(
        'mistral', const AiRequest(prompt: 'test'));
      result.fold((failure) {
        expect(failure, isA<CloudFailure>());
        final cloud = failure as CloudFailure;
        expect(cloud.kind, CloudFailureKind.quota);
        expect(cloud.statusCode, 402);
        expect(cloud.retryable, isFalse);
        expect(cloud.message, isNot(contains('secret-test-value')));
      }, (_) => fail('HTTP 402 must be a quota failure'));
    });

    test('system routes preserve HTTP rate-limit metadata', () async {
      final client = MockClient(
        (_) async => http.Response(
          '{"error":"rate limited"}',
          429,
          headers: <String, String>{'retry-after': '7'},
        ),
      );
      final repository = _repository(client);

      for (final provider in <String>[
        'groq',
        'nvidiaNim',
        'mistral',
        'openRouter',
      ]) {
        final result = await repository.sendQueryWithProvider(
          provider,
          const AiRequest(prompt: 'test'),
        );

        result.fold(
          (failure) {
            expect(failure, isA<CloudFailure>(), reason: provider);
            final cloudFailure = failure as CloudFailure;
            expect(cloudFailure.kind, CloudFailureKind.rateLimit,
                reason: provider);
            expect(cloudFailure.statusCode, 429, reason: provider);
            expect(cloudFailure.retryable, isTrue, reason: provider);
            expect(
              cloudFailure.retryAfter,
              const Duration(seconds: 7),
              reason: provider,
            );
          },
          (_) => fail('$provider should surface HTTP 429 as a failure'),
        );
      }
    });
  });
}

AiRepositoryImpl _repository(http.Client client) {
  return AiRepositoryImpl(
    openAiDataSource: OpenAiDataSource(apiKey: 'unused'),
    geminiDataSource: GeminiDataSource(apiKey: 'unused'),
    claudeDataSource: ClaudeDataSource(apiKey: 'unused'),
    customCloudProviderDataSource: CustomCloudProviderDataSource(
      httpClient: client,
      apiKeyProvider: (_) => 'system-profile-test-key',
    ),
  );
}
