import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/config/runtime/platform_capabilities.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_web_continuation_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_self_test_service.dart';
import 'package:ai_orchestrator/features/chat/domain/repositories/chat_repository.dart';
import 'package:ai_orchestrator/features/local_ai/domain/repositories/local_ai_repository.dart';
import 'package:ai_orchestrator/native/runtime/local_runtime_provider_factory.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockModels extends Mock implements LocalAiRepository {}
class _MockChat extends Mock implements ChatRepository {}

void main() {
  test('iOS self-test refuses before inspecting model storage or resetting chat', () async {
    final models = _MockModels();
    final chat = _MockChat();
    final provider = createLocalRuntimeProvider(
      capabilities: const AppPlatformCapabilities(AppHostPlatform.ios),
    );
    final result = await RuntimeSelfTestService(runtimeProvider: provider,
      localAiRepository: models, chatRepository: chat).run();
    expect(result.success, isFalse);
    expect(result.summary, contains('Runtime validation: FAILED (runtimeUnavailable)'));
    expect(result.summary, contains('not qualified on iOS'));
    expect(result.summary, isNot(contains('Runtime validation: OK')));
    expect(result.generatedText, isNull);
    verifyZeroInteractions(models);
    verifyZeroInteractions(chat);
  });

  test('iOS factory refuses desktop CLI even for developer-mode validated models', () async {
    final provider = createLocalRuntimeProvider(
      capabilities: const AppPlatformCapabilities(AppHostPlatform.ios),
      developerModeProvider: () => true,
    );
    expect(provider, isA<IosUnavailableLocalRuntimeProvider>());
    const model = AiModel(id: 'qwen3_4b', displayName: 'Synthetic fixture',
      fileName: 'fixture.gguf', downloadUrl: '', version: '1', sizeBytes: 1,
      description: '', isDownloaded: true, localPath: 'fixture.gguf',
      validationStatus: ModelValidationStatus.validatedOk);
    expect(provider.supportsModel(model), isFalse);
    provider.recordVerificationSuccess(modelPath: 'fixture.gguf');
    expect(provider.isRuntimeVerified(modelPath: 'fixture.gguf'), isFalse);
    expect(provider.isRuntimeVerified(), isFalse);
    expect((await provider.validateRuntime(selectedModel: model)).status,
      LocalRuntimeStatus.runtimeUnavailable);
    expect((await provider.validateRuntime()).status,
      LocalRuntimeStatus.runtimeUnavailable);
    const request = InferenceRequest(sessionId: 'fixture', prompt: 'fixture',
      modelId: 'qwen3_4b', modelPath: 'fixture.gguf', isOffline: true,
      routeDirective: InferenceRouteDirective.localOnly);
    final output = await provider.streamInference(request: request,
      cancellationToken: CancellationToken()).toList();
    expect(output, hasLength(1));
    expect(output.single.isFinal, isTrue);
    expect(output.single.isError, isTrue);
    expect(output.single.terminalState, InferenceTerminalState.modelUnavailable);
    expect(output.single.text, isEmpty);
    expect(output.single.providerId, isNull);
    expect(output.single.errorMessage, contains('not qualified on iOS'));
    final assistant = AssistantWebContinuationLocalRuntimeProvider(delegate: provider);
    expect(assistant.supportsModel(model), isFalse);
    final assistantOutput = await assistant.streamInference(request: request,
      cancellationToken: CancellationToken()).toList();
    expect(assistantOutput.single.isError, isTrue);
    expect(assistantOutput.single.terminalState, InferenceTerminalState.modelUnavailable);
    final cancelled = CancellationToken()..cancel();
    final cancelledOutput = await provider.streamInference(request: request,
      cancellationToken: cancelled).toList();
    expect(cancelledOutput.single.terminalState, InferenceTerminalState.cancelled);
  });
}
