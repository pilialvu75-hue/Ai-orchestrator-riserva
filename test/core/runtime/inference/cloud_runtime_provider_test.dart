import 'package:ai_orchestrator/core/ai/entities/ai_request.dart';
import 'package:ai_orchestrator/core/ai/entities/ai_response.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CloudRuntimeProvider', () {
    test('failed real Cloud request exposes typed provider failure', () async {
      final provider = CloudRuntimeProvider(
        sendQuery: (_, __) async {
          throw const ServerFailure('network timeout');
        },
        supportedProviders: () => const <String>['openAi'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'OpenAI',
        automaticUseAllowed: (_) => true,
      );

      final results = await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 'typed-cloud-failure',
              prompt: 'Debug Flutter architecture and database design',
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(results.last.isError, isTrue);
      expect(results.last.errorCode,
          InferenceErrorCode.cloudProviderUnavailable);
      expect(results.last.isFinal, isTrue);
    });

    test('preserves structured history and execution identity metadata', () async {
      AiRequest? captured;
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          captured = request;
          return AiResponse(
            text: 'ok',
            model: request.modelId ?? 'unknown',
            tokensUsed: 12,
            timestamp: DateTime.now().millisecondsSinceEpoch,
          );
        },
        supportedProviders: () => const <String>['openAi'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'OpenAI',
        automaticUseAllowed: (_) => true,
      );

      final responses = await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 'session-1',
              requestId: 'request-1',
              projectId: 'project-1',
              taskId: 'task-1',
              executionId: 'execution-1',
              attemptId: 'attempt-2',
              checkpointId: 'checkpoint-7',
              prompt: '  Current question  ',
              systemPrompt: 'System rules',
              context: <ChatTurn>[
                ChatTurn(role: ChatRole.user, content: 'Earlier question'),
                ChatTurn(role: ChatRole.assistant, content: 'Earlier answer'),
                ChatTurn(
                  role: ChatRole.system,
                  content: 'UI-only notice',
                  excludeFromContext: true,
                ),
              ],
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(responses, hasLength(2));
      final notice = responses.first;
      expect(notice.runtimeNotice, 'cloud_provider:openAi');
      expect(notice.providerId, 'openAi');
      expect(notice.text, isEmpty);
      expect(notice.isFinal, isFalse);
      expect(notice.isError, isFalse);
      expect(notice.terminalState, isNull);

      final result = responses.where((response) => response.isFinal).single;
      expect(result, same(responses.last));
      expect(result.isError, isFalse);
      expect(result.terminalState, InferenceTerminalState.success);
      expect(result.providerId, 'openAi');
      expect(result.runtimeNotice, isNull);
      expect(result.text, 'ok');
      expect(result.tokensGenerated, 12);
      expect(captured, isNotNull);
      expect(captured!.prompt, 'Current question');
      expect(captured!.systemPrompt, 'System rules');
      expect(captured!.messages, <AiMessage>[
        const AiMessage(
          role: AiMessageRole.user,
          content: 'Earlier question',
        ),
        const AiMessage(
          role: AiMessageRole.assistant,
          content: 'Earlier answer',
        ),
      ]);
      expect(captured!.modelId, 'gpt-5.6-terra');
      expect(captured!.providerId, 'openAi');
      expect(captured!.metadata, containsPair('sessionId', 'session-1'));
      expect(captured!.metadata, containsPair('requestId', 'request-1'));
      expect(captured!.metadata, containsPair('projectId', 'project-1'));
      expect(captured!.metadata, containsPair('taskId', 'task-1'));
      expect(captured!.metadata, containsPair('executionId', 'execution-1'));
      expect(captured!.metadata, containsPair('attemptId', 'attempt-2'));
      expect(captured!.metadata, containsPair('checkpointId', 'checkpoint-7'));
    });

    test('provider model callback overrides catalog default', () async {
      AiRequest? captured;
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          captured = request;
          return AiResponse(
            text: 'custom',
            model: request.modelId ?? 'unknown',
            tokensUsed: 1,
            timestamp: DateTime.now().millisecondsSinceEpoch,
          );
        },
        supportedProviders: () => const <String>['gemini'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'Gemini',
        modelForProvider: (_) => 'gemini-custom-model',
        automaticUseAllowed: (_) => true,
      );

      await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 's',
              prompt: 'hello',
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(captured!.modelId, 'gemini-custom-model');
    });

    test('rate-limited free provider falls back to paid for complex work',
        () async {
      final calls = <String>[];
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          calls.add(providerId);
          if (providerId == 'gemini') {
            throw const ServerFailure('429 rate limit');
          }
          return AiResponse(
            text: 'fallback ok',
            model: request.modelId ?? 'unknown',
            tokensUsed: 8,
            timestamp: DateTime.now().millisecondsSinceEpoch,
          );
        },
        supportedProviders: () => const <String>['openAi', 'gemini'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'provider',
        preferredProvider: () => 'openAi',
        automaticUseAllowedForTask: (_, __) => true,
      );

      final responses = await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 's',
              prompt: 'Debug this Flutter code.',
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(calls, <String>['gemini', 'openAi']);
      expect(responses, hasLength(3));
      final notices = responses.take(2).toList();
      expect(
        notices.map((notice) => notice.runtimeNotice),
        <String>['cloud_provider:gemini', 'cloud_provider:openAi'],
      );
      expect(
        notices.map((notice) => notice.providerId),
        <String>['gemini', 'openAi'],
      );
      for (final notice in notices) {
        expect(notice.text, isEmpty);
        expect(notice.isFinal, isFalse);
        expect(notice.isError, isFalse);
        expect(notice.terminalState, isNull);
      }

      final result = responses.where((response) => response.isFinal).single;
      expect(result, same(responses.last));
      expect(result.text, 'fallback ok');
      expect(result.isError, isFalse);
      expect(result.terminalState, InferenceTerminalState.success);
      expect(result.providerId, 'openAi');
      expect(result.runtimeNotice, isNull);
      expect(result.tokensGenerated, 8);

      final openAi = provider.providerStatuses.singleWhere(
        (status) => status.providerId == 'openAi',
      );
      final gemini = provider.providerStatuses.singleWhere(
        (status) => status.providerId == 'gemini',
      );

      expect(gemini.state, CloudProviderOperationalState.rateLimited);
      expect(gemini.retryAt, isNotNull);
      expect(gemini.failedRequests, 1);
      expect(openAi.state, CloudProviderOperationalState.ready);
    });

    test('automatic routing fails closed when spending policy blocks it',
        () async {
      var calls = 0;
      final provider = CloudRuntimeProvider(
        sendQuery: (_, __) async {
          calls += 1;
          throw AssertionError('blocked automatic Cloud request must not run');
        },
        supportedProviders: () => const <String>['openAi'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'OpenAI',
        automaticUseAllowed: (_) => false,
      );

      final responses = await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 'policy-blocked',
              prompt: 'hello',
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(calls, 0);
      expect(responses, hasLength(1));
      expect(responses.single.isError, isTrue);
      expect(responses.single.errorMessage, CloudRuntimeProvider.fullyLocalNotice);
      expect(
        provider.providerStatuses.single.state,
        CloudProviderOperationalState.policyBlocked,
      );
    });

    test('direct Cloud AUTO obeys automatic spending policy', () async {
      var calls = 0;
      final provider = CloudRuntimeProvider(
        sendQuery: (_, __) async {
          calls += 1;
          throw AssertionError('blocked direct Cloud AUTO request must not run');
        },
        supportedProviders: () => const <String>['gemini', 'claude'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'provider',
        automaticUseAllowed: (_) => false,
      );

      final responses = await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 'direct-auto-policy-blocked',
              prompt: 'hello',
              routeDirective: InferenceRouteDirective.cloudOnly,
              allowCloudProviderFailover: true,
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(calls, 0);
      expect(responses, hasLength(1));
      expect(responses.single.isError, isTrue);
      expect(
        responses.single.errorMessage,
        CloudRuntimeProvider.automaticPolicyBlockedNotice,
      );
      expect(
        responses.single.errorMessage,
        isNot(CloudRuntimeProvider.fullyLocalNotice),
      );
    });

    test('manual pinned Cloud route bypasses automatic spending policy', () async {
      final calls = <String>[];
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          calls.add(providerId);
          return AiResponse(
            text: 'manual ok',
            model: request.modelId ?? 'unknown',
            tokensUsed: 2,
            timestamp: DateTime.now().millisecondsSinceEpoch,
          );
        },
        supportedProviders: () => const <String>['gemini', 'claude'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'provider',
        automaticUseAllowed: (_) => false,
      );

      final responses = await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 'manual-gemini',
              prompt: 'hello',
              routeDirective: InferenceRouteDirective.cloudOnly,
              cloudProviderId: 'gemini',
              allowCloudProviderFailover: false,
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(calls, <String>['gemini']);
      expect(responses, hasLength(2));
      expect(responses.first.runtimeNotice, 'cloud_provider:gemini');
      expect(responses.first.providerId, 'gemini');
      expect(responses.last.isError, isFalse);
      expect(responses.last.text, 'manual ok');
      expect(responses.last.providerId, 'gemini');
    });

    test('manual pinned Cloud provider never fails over', () async {
      final calls = <String>[];
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          calls.add(providerId);
          if (providerId == 'gemini') {
            throw const ServerFailure('429 rate limit');
          }
          return AiResponse(
            text: 'must not be used',
            model: request.modelId ?? 'unknown',
            tokensUsed: 1,
            timestamp: DateTime.now().millisecondsSinceEpoch,
          );
        },
        supportedProviders: () => const <String>['gemini', 'claude'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'provider',
        automaticUseAllowed: (_) => false,
      );

      final responses = await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 'manual-gemini-no-failover',
              prompt: 'hello',
              routeDirective: InferenceRouteDirective.cloudOnly,
              cloudProviderId: 'gemini',
              allowCloudProviderFailover: false,
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();

      expect(calls, <String>['gemini']);
      expect(responses.first.runtimeNotice, 'cloud_provider:gemini');
      expect(responses.last.isError, isTrue);
      expect(responses.last.providerId, 'gemini');
      expect(responses.last.errorMessage, contains('rate limit'));
    });

    for (final missingPin in <String?>['removed-provider', '', null]) {
      test('strict Cloud pin cannot reroute when unavailable: $missingPin', () async {
        final calls = <String>[];
        final provider = CloudRuntimeProvider(
          sendQuery: (providerId, request) async {
            calls.add(providerId);
            throw AssertionError('No provider should be called');
          },
          supportedProviders: () => const <String>['gemini', 'claude'],
          isProviderAvailable: (_) => true,
          providerDisplayName: ([name]) => name ?? 'provider',
          automaticUseAllowed: (_) => true,
        );
        final request = InferenceRequest(
          sessionId: 'absent-pinned-destination',
          prompt: 'hello',
          routeDirective: InferenceRouteDirective.cloudOnly,
          cloudProviderId: missingPin,
          allowCloudProviderFailover: false,
        );
        expect(provider.canInferFor(request), isFalse);
        expect(provider.recommendProviderFor(request), isNull);
        final responses = await provider.streamInference(
          request: request,
          cancellationToken: CancellationToken(),
        ).toList();

        expect(calls, isEmpty);
        expect(responses, hasLength(1));
        expect(responses.single.isError, isTrue);
        expect(responses.single.errorMessage, contains('unavailable or missing'));
      });
    }

    test('manual exception applies only to exact pin, not permitted failover', () async {
      final calls = <String>[];
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          calls.add(providerId);
          if (providerId == 'claude') {
            throw const ServerFailure('429 rate limit');
          }
          throw AssertionError('Automatic spending was not authorized');
        },
        supportedProviders: () => const <String>['gemini', 'claude'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'provider',
        automaticUseAllowed: (_) => false,
      );
      const request = InferenceRequest(
        sessionId: 'manual-only-exemption',
        prompt: 'hello',
        routeDirective: InferenceRouteDirective.cloudOnly,
        cloudProviderId: 'claude',
        allowCloudProviderFailover: true,
      );
      expect(provider.canInferFor(request), isTrue);
      final responses = await provider.streamInference(
        request: request,
        cancellationToken: CancellationToken(),
      ).toList();

      expect(calls, <String>['claude']);
      expect(responses.last.isError, isTrue);
      expect(provider.canInferFor(request), isFalse);
    });

    test('manual pin stays first; only independently eligible fallback runs', () async {
      final calls = <String>[];
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          calls.add(providerId);
          if (providerId == 'claude') {
            throw const ServerFailure('429 rate limit');
          }
          return AiResponse(
            text: 'eligible fallback',
            model: request.modelId ?? 'unknown',
            tokensUsed: 2,
            timestamp: DateTime.now().millisecondsSinceEpoch,
          );
        },
        supportedProviders: () => const <String>['gemini', 'openAi', 'claude'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'provider',
        preferredProvider: () => 'gemini',
        automaticUseAllowed: (provider) => provider == 'gemini',
      );
      const request = InferenceRequest(
        sessionId: 'manual-fallback-policy',
        prompt: 'hello',
        routeDirective: InferenceRouteDirective.cloudOnly,
        cloudProviderId: 'claude',
        allowCloudProviderFailover: true,
      );
      final responses = await provider.streamInference(
        request: request,
        cancellationToken: CancellationToken(),
      ).toList();

      expect(calls, <String>['claude', 'gemini']);
      expect(responses.last.text, 'eligible fallback');
      expect(responses.last.providerId, 'gemini');
    });

    test('removed manual pin with failover cannot authorize blocked providers', () async {
      final calls = <String>[];
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          calls.add(providerId);
          throw AssertionError('No provider should be called');
        },
        supportedProviders: () => const <String>['gemini', 'claude'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'provider',
        automaticUseAllowed: (_) => false,
      );
      const request = InferenceRequest(
        sessionId: 'removed-pin-failover-policy',
        prompt: 'hello',
        routeDirective: InferenceRouteDirective.cloudOnly,
        cloudProviderId: 'removed-provider',
        allowCloudProviderFailover: true,
      );
      expect(provider.canInferFor(request), isFalse);
      final responses = await provider.streamInference(
        request: request,
        cancellationToken: CancellationToken(),
      ).toList();

      expect(calls, isEmpty);
      expect(responses.single.errorMessage,
          CloudRuntimeProvider.automaticPolicyBlockedNotice);
    });

    test('fallback policy revoked during provider notice prevents dispatch', () async {
      final calls = <String>[];
      var allowed = true;
      final provider = CloudRuntimeProvider(
        sendQuery: (providerId, request) async {
          calls.add(providerId);
          throw AssertionError('Revoked provider must not be called');
        },
        supportedProviders: () => const <String>['gemini'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'provider',
        automaticUseAllowed: (_) => allowed,
      );
      const request = InferenceRequest(
        sessionId: 'revoked-fallback-policy',
        prompt: 'hello',
        routeDirective: InferenceRouteDirective.cloudOnly,
        cloudProviderId: 'removed-provider',
        allowCloudProviderFailover: true,
      );
      final responses = <InferenceResponse>[];
      await for (final response in provider.streamInference(
        request: request,
        cancellationToken: CancellationToken(),
      )) {
        responses.add(response);
        if (response.runtimeNotice == 'cloud_provider:gemini') {
          allowed = false;
        }
      }

      expect(calls, isEmpty);
      expect(responses.first.runtimeNotice, 'cloud_provider:gemini');
      expect(responses.last.isError, isTrue);
    });

    test('Mistral 429 uses structured Retry-After and blocks immediate retry',
        () async {
      var calls = 0;
      final provider = CloudRuntimeProvider(
        sendQuery: (_, __) async {
          calls++;
          throw const CloudFailure(
            'raw provider response must not appear in UI',
            kind: CloudFailureKind.rateLimit,
            statusCode: 429,
            retryable: true,
            retryAfter: Duration(seconds: 7),
          );
        },
        supportedProviders: () => const <String>['mistral'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'Mistral',
        automaticUseAllowed: (_) => true,
      );
      const request = InferenceRequest(
        sessionId: 'mistral-rate-limit',
        prompt: 'hello',
        routeDirective: InferenceRouteDirective.cloudOnly,
        cloudProviderId: 'mistral',
        allowCloudProviderFailover: false,
      );

      final before = DateTime.now();
      final responses = await provider
          .streamInference(
            request: request,
            cancellationToken: CancellationToken(),
          )
          .toList();
      expect(calls, 1);
      expect(responses.last.isError, isTrue);
      expect(responses.last.errorMessage, contains('rate limit'));
      expect(responses.last.errorMessage, contains('HTTP 429'));
      expect(
        responses.last.errorMessage,
        isNot(contains('raw provider response')),
      );

      final status = provider.providerStatuses.single;
      expect(status.state, CloudProviderOperationalState.rateLimited);
      expect(status.retryAt, isNotNull);
      expect(
        status.retryAt!.difference(before).inSeconds,
        inInclusiveRange(6, 8),
      );
      expect(status.lastError, isNot(contains('raw provider response')));

      final repeated = await provider
          .streamInference(
            request: request,
            cancellationToken: CancellationToken(),
          )
          .toList();
      expect(calls, 1, reason: 'cooldown must prevent another API request');
      expect(repeated.single.isError, isTrue);
    });

    test('AUTO avoids repeating incomplete, quota and invalid credential routes', () async {
      final attempts = <String>[];
      var now = DateTime(2026, 11, 28, 8, 33);
      final provider = CloudRuntimeProvider(
        sendQuery: (id, _) async {
          attempts.add(id);
          if (id == 'openRouter') {
            throw const CloudFailure('incomplete', kind: CloudFailureKind.incompleteOutput);
          }
          if (id == 'mistral') {
            throw const CloudFailure('payment required', kind: CloudFailureKind.quota, statusCode: 402);
          }
          throw const CloudFailure('invalid credential secret-test-value', kind: CloudFailureKind.authentication, statusCode: 401);
        },
        supportedProviders: () => ['openRouter', 'mistral', 'nvidiaNim'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([id]) => id ?? 'Cloud',
        automaticUseAllowed: (_) => true,
        automaticUseAllowedForTask: (_, __) => true,
        now: () => now,
      );
      const request = InferenceRequest(sessionId: 'auto', prompt: 'hello',
          routeDirective: InferenceRouteDirective.cloudOnly,
          allowCloudProviderFailover: true);
      Future<List<InferenceResponse>> run() => provider.streamInference(
        request: request, cancellationToken: CancellationToken()).toList();
      final first = await run();
      expect(first.last.isError, isTrue);
      expect(attempts.toSet(), {'openRouter', 'mistral', 'nvidiaNim'});
      final states = {for (final status in provider.providerStatuses)
        status.providerId: status.state};
      expect(states['openRouter'], CloudProviderOperationalState.temporarilyUnavailable);
      expect(states['mistral'], CloudProviderOperationalState.quotaExhausted);
      expect(states['nvidiaNim'], CloudProviderOperationalState.authRequired);
      attempts.clear();
      expect((await run()).last.isError, isTrue);
      expect(attempts, isEmpty);
      now = now.add(const Duration(seconds: 21));
      await run();
      expect(attempts, ['openRouter']);
    });

    test('output cooldown blocks AUTO but permits an explicitly pinned retry', () async {
      for (final failure in const [
        CloudFailure('private secret response was incomplete (length).',
          kind: CloudFailureKind.incompleteOutput),
        CloudFailure('private empty result', kind: CloudFailureKind.emptyOutput),
        CloudFailure('private timeout', kind: CloudFailureKind.timeout),
      ]) {
        var calls = 0;
        final provider = CloudRuntimeProvider(
          sendQuery: (_, __) async {
            if (++calls == 1) throw failure;
            return AiResponse(text: 'recovered', model: 'test',
              tokensUsed: 1, timestamp: 0);
          },
          supportedProviders: () => const ['nvidiaNim'],
          isProviderAvailable: (_) => true,
          providerDisplayName: ([name]) => 'NVIDIA NIM',
          automaticUseAllowed: (_) => true,
        );
        const automatic = InferenceRequest(sessionId: 'auto-output',
          prompt: 'Return a result', routeDirective: InferenceRouteDirective.cloudOnly);
        Future<List<InferenceResponse>> run(InferenceRequest request) =>
            provider.streamInference(request: request,
              cancellationToken: CancellationToken()).toList();
        final first = (await run(automatic)).last;
        expect(first.isError, isTrue);
        expect(first.errorMessage, isNot(contains('private')));
        if (failure.kind == CloudFailureKind.incompleteOutput) {
          expect(first.errorMessage, 'NVIDIA NIM response was incomplete (length).');
        } else if (failure.kind == CloudFailureKind.emptyOutput) {
          expect(first.errorMessage, 'NVIDIA NIM returned an empty response.');
        }
        expect((await run(automatic)).last.isError, isTrue);
        expect(calls, 1);
        final retry = await run(automatic.copyWith(
          cloudProviderId: 'nvidiaNim', allowCloudProviderFailover: false,
        ));
        expect(retry.last.text, 'recovered');
        expect(calls, 2);
      }
    });

    test('Mistral HTTP 429 classified as quota uses quota cooldown', () async {
      final provider = CloudRuntimeProvider(
        sendQuery: (_, __) async => throw const CloudFailure(
          'HTTP 429 quota for secret=do-not-leak',
          kind: CloudFailureKind.quota,
          statusCode: 429,
          retryable: true,
        ),
        supportedProviders: () => const <String>['mistral'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'Mistral',
        automaticUseAllowed: (_) => true,
      );

      final responses = await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 'mistral-quota',
              prompt: 'hello',
              routeDirective: InferenceRouteDirective.cloudOnly,
              cloudProviderId: 'mistral',
              allowCloudProviderFailover: false,
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();
      final status = provider.providerStatuses.single;
      expect(status.state, CloudProviderOperationalState.quotaExhausted);
      expect(status.retryAt, isNotNull);
      expect(status.retryAt!.isAfter(
        DateTime.now().add(const Duration(minutes: 14)),
      ), isTrue);
      expect(responses.last.errorMessage, contains('quota unavailable'));
      expect(responses.last.errorMessage, isNot(contains('secret=')));
      expect(status.lastError, contains('HTTP 429'));
      expect(status.lastError, isNot(contains('secret=')));
    });

    test('legacy 429 quota text does not become an ordinary rate limit',
        () async {
      final provider = CloudRuntimeProvider(
        sendQuery: (_, __) async =>
            throw const ServerFailure('HTTP 429 quota exhausted'),
        supportedProviders: () => const <String>['mistral'],
        isProviderAvailable: (_) => true,
        providerDisplayName: ([name]) => name ?? 'Mistral',
        automaticUseAllowed: (_) => true,
      );
      await provider
          .streamInference(
            request: const InferenceRequest(
              sessionId: 'mistral-legacy-quota',
              prompt: 'hello',
              routeDirective: InferenceRouteDirective.cloudOnly,
              cloudProviderId: 'mistral',
              allowCloudProviderFailover: false,
            ),
            cancellationToken: CancellationToken(),
          )
          .toList();
      expect(
        provider.providerStatuses.single.state,
        CloudProviderOperationalState.quotaExhausted,
      );
    });

    test('unconfigured provider reports authRequired without exposing secrets', () {
      final provider = CloudRuntimeProvider(
        sendQuery: (_, __) async => throw StateError('not called'),
        supportedProviders: () => const <String>['claude'],
        isProviderAvailable: (_) => false,
        providerDisplayName: ([name]) => name ?? 'Claude',
        automaticUseAllowed: (_) => true,
      );

      final status = provider.providerStatuses.single;
      expect(status.providerId, 'claude');
      expect(status.state, CloudProviderOperationalState.authRequired);
      expect(status.lastError, isNull);
    });
  });
}
