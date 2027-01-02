import 'package:ai_orchestrator/core/orchestrator/assistant_web_aware_orchestrator.dart';
import 'package:ai_orchestrator/core/orchestrator/execution_engine.dart';
import 'package:ai_orchestrator/core/orchestrator/intent_analyzer.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_parallel_answer_verifier.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/tools/tool.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/features/chat/data/datasources/chat_local_datasource.dart';
import 'package:ai_orchestrator/features/chat/data/models/chat_message_model.dart';
import 'package:ai_orchestrator/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:ai_orchestrator/features/chat_memory/conversation_memory_service.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _Store implements ChatLocalDataSource {
  final rows = <ChatMessageModel>[];
  @override
  Future<void> insertMessage(ChatMessageModel message) async =>
      rows.add(message);
  @override
  Future<List<ChatMessageModel>> getMessages(String id) async =>
      rows.where((row) => row.sessionId == id).toList();
  @override
  Future<int> clearSession(String id) async => 0;
  @override
  Future<int> countMessages() async => rows.length;
  @override
  Future<int> deleteOldMessages(DateTime cutoff) async => 0;
  @override
  Future<int> deleteExcessMessages(int max) async => 0;
  @override
  Future<int> deleteMessagesFrom(String sessionId, String messageId) async => 0;
}

class _Memory extends Mock implements ConversationMemoryService {}

class _Mode extends Mock implements AiRuntimeSettingsService {}

class _Runtime extends Mock implements InferenceService {}

class _Executor extends Mock implements ExecutionEngine {}

class _Cloud extends Mock implements CloudRuntimeProvider {}

class _Web extends Mock implements WebSearchTool {}

void main() {
  setUpAll(() {
    registerFallbackValue(() => true);
    registerFallbackValue(
        const InferenceRequest(sessionId: 'fixture', prompt: 'fixture'));
  });
  for (final (prompt, expected, history, guarded)
      in const <(String, String, List<ChatTurn>, bool)>[
    (
      'where are we exactly?',
      'I cannot verify your current GPS location from this device.',
      [],
      true
    ),
    (
      'where am I exactly?',
      'I cannot verify your current GPS location from this device.',
      [],
      true
    ),
    (
      'dove siamo esattamente?',
      'Non posso verificare la tua posizione GPS attuale dal dispositivo.',
      [],
      true
    ),
    (
      'Coordinate GPS?',
      'Non posso verificare la tua posizione GPS attuale dal dispositivo.',
      [],
      true
    ),
    (
      'Coordinate GPS?',
      'Non posso verificare la tua posizione GPS attuale dal dispositivo.',
      [ChatTurn(role: ChatRole.user, content: 'Siamo a Roma.')],
      true
    ),
    (
      'dove siamo esattamente?',
      'You are in Rome. https://example.test/rome',
      [ChatTurn(role: ChatRole.user, content: 'Siamo a Roma.')],
      false
    ),
    (
      'What is a triangle?',
      'You are in Rome. https://example.test/rome',
      [],
      false
    ),
  ]) {
    test(
        'actual Local Chat with automatic Web guard=$guarded history=${history.length}: $prompt',
        () async {
      final store = _Store(),
          memory = _Memory(),
          mode = _Mode(),
          runtime = _Runtime(),
          web = _Web(),
          cloud = _Cloud();
      when(() => mode.runtimeMode).thenReturn(AiRuntimeMode.local);
      when(() => mode.automaticPublicWeb).thenReturn(true);
      when(() => memory.buildContext(
              sessionId: any(named: 'sessionId'),
              messages: any(named: 'messages'),
              userPrompt: any(named: 'userPrompt'),
              systemPrompt: any(named: 'systemPrompt'),
              excludedMessageId: any(named: 'excludedMessageId')))
          .thenAnswer((_) async => history);
      when(() => memory.storeMessageEmbedding(
          sessionId: any(named: 'sessionId'),
          messageId: any(named: 'messageId'),
          role: any(named: 'role'),
          content: any(named: 'content'),
          timestamp: any(named: 'timestamp'))).thenAnswer((_) async {});
      when(() => web.executeApprovedQuery(
              query: any(named: 'query'),
              isRequestActive: any(named: 'isRequestActive')))
          .thenAnswer((_) async => const ToolResult(
                  toolId: 'web_search',
                  output: 'Synthetic unrelated place',
                  metadata: {
                    'source_pages': [
                      {
                        'url': 'https://example.test/rome',
                        'text':
                            'Synthetic page about Rome, not device location.'
                      },
                    ]
                  }));
      when(() => runtime.stream(any())).thenAnswer((_) => Stream.value(
          InferenceResponse.finalChunk(
              text: 'You are in Rome. https://example.test/rome',
              tokensGenerated: 4,
              model: 'fixture')));
      final orchestrator = AssistantWebAwareOrchestrator(
          intentAnalyzer: const IntentAnalyzer(),
          executor: _Executor(),
          inferenceService: runtime,
          webSearchTool: web,
          runtimeSettingsService: mode,
          cloudRuntimeProvider: cloud);
      final repository = ChatRepositoryImpl(
          localDataSource: store,
          conversationMemoryService: memory,
          orchestrator: orchestrator,
          inferenceService: runtime,
          runtimeSettingsService: mode,
          answerVerifier: AssistantParallelAnswerVerifier(web));
      final provisional = <String>[];
      final reply = await repository.sendMessage(
          sessionId: 'gps',
          userPrompt: prompt,
          onPartialResponse: provisional.add);
      expect(reply.content, expected);
      expect(store.rows.map((row) => row.role), ['user', 'assistant']);
      expect(store.rows.last.content, expected);
      if (guarded) {
        expect(
            provisional.every((text) =>
                !text.contains('Rome') &&
                !text.contains('Bozza non verificata')),
            isTrue);
        verifyNever(() => web.executeApprovedQuery(
            query: any(named: 'query'),
            isRequestActive: any(named: 'isRequestActive')));
        verifyNever(() => runtime.stream(any()));
      } else {
        // Ambiguous conversation reference and normal public question still
        // follow the original verifier path. The model sees the same history.
        verify(() => web.executeApprovedQuery(
            query: prompt,
            isRequestActive: any(named: 'isRequestActive'))).called(1);
        final requests = verify(() => runtime.stream(captureAny()))
            .captured
            .cast<InferenceRequest>();
        expect(requests, hasLength(2));
        expect(requests.first.context, history);
        expect(requests.last.context, isEmpty);
      }
      verifyNever(() => web.execute(any()));
      verifyNever(() => runtime.infer(any()));
    });
  }
}
