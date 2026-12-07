import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/app_factory/models/workshop_model_assignments.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_factory.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_multi_role_pipeline_factory.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_role_inference_composer.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_role_inference_router.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';

void main() {
  group('platform-aware Workshop composition', () {
    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    test('implicit factory lookup uses the phone-safe model for every role', () {
      for (final role in WorkshopRoleInferenceRouter.workshopRoles) {
        expect(WorkshopFactory.resolveWorkshopModelId(role: role),
            'qwen2_5_3b_instruct');
      }
    });

    test('pipeline factory forwards platform defaults to actual requests',
        () async {
      final service = _RecordingInferenceService();
      final router = WorkshopMultiRolePipelineFactory.createRouter(
        inferenceService: service,
      );
      for (final role in WorkshopRoleInferenceRouter.workshopRoles) {
        await router.gatewayFor(role).complete(prompt: 'test role');
      }
      expect(service.requests, hasLength(4));
      expect(service.requests.map((request) => request.modelId).toSet(),
          {'qwen2_5_3b_instruct'});
    });

    test('explicit custom assignments survive composition on Android',
        () async {
      final service = _RecordingInferenceService();
      final custom = WorkshopModelAssignments.withAssignment(
        WorkshopModelAssignments.androidDefaults,
        AppAiRole.architect,
        'qwen2_5_coder_7b_instruct',
      );
      final router = WorkshopMultiRolePipelineFactory.createRouter(
        inferenceService: service,
        assignments: custom,
      );
      await router.gatewayFor(AppAiRole.architect).complete(prompt: 'test role');
      expect(service.requests.single.modelId, 'qwen2_5_coder_7b_instruct');
    });

    test('desktop composition keeps dedicated models', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final service = _RecordingInferenceService();
      final router = WorkshopMultiRolePipelineFactory.createRouter(
        inferenceService: service,
      );
      await router.gatewayFor(AppAiRole.architect).complete(prompt: 'test role');
      expect(service.requests.single.modelId, 'qwen2_5_coder_7b_instruct');
    });
  });

  group('WorkshopRoleInferenceComposer', () {
    test('builds exactly one gateway for every Workshop role', () {
      final provider = _NoopRuntimeInferenceProvider();
      final builtRoles = <AppAiRole>[];

      final router = WorkshopRoleInferenceComposer.compose(
        gatewayFactory: (role) {
          builtRoles.add(role);
          return WorkshopInferenceGateway(provider: provider);
        },
      );

      expect(
        builtRoles.toSet(),
        WorkshopRoleInferenceRouter.workshopRoles,
      );
      expect(builtRoles.length, 4);
      expect(router.roles, WorkshopRoleInferenceRouter.workshopRoles);
    });

    test('never asks the gateway factory for the Assistant role', () {
      final provider = _NoopRuntimeInferenceProvider();

      WorkshopRoleInferenceComposer.compose(
        gatewayFactory: (role) {
          expect(role, isNot(AppAiRole.assistantOrchestrator));
          return WorkshopInferenceGateway(provider: provider);
        },
      );
    });

    test('keeps the gateway selected for each logical role', () {
      final providers = <AppAiRole, _NoopRuntimeInferenceProvider>{};
      final gateways = <AppAiRole, WorkshopInferenceGateway>{};

      final router = WorkshopRoleInferenceComposer.compose(
        gatewayFactory: (role) {
          final provider = _NoopRuntimeInferenceProvider();
          final gateway = WorkshopInferenceGateway(provider: provider);
          providers[role] = provider;
          gateways[role] = gateway;
          return gateway;
        },
      );

      for (final role in WorkshopRoleInferenceRouter.workshopRoles) {
        expect(router.gatewayFor(role), same(gateways[role]));
        expect(providers.containsKey(role), isTrue);
      }
    });
  });
}

final class _NoopRuntimeInferenceProvider
    implements RuntimeInferenceProvider {
  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) {
    return const Stream.empty();
  }
}

final class _RecordingInferenceService implements InferenceService {
  final requests = <InferenceRequest>[];

  @override
  TokenStream stream(InferenceRequest request) {
    requests.add(request);
    return Stream<InferenceResponse>.value(
      const InferenceResponse(
        text: 'ok',
        timestamp: 1,
        isFinal: true,
        terminalState: InferenceTerminalState.success,
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected InferenceService call: ${invocation.memberName}');
}
