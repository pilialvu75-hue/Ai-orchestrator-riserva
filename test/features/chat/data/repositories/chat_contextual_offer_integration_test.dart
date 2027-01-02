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
  const question = "trovami l'offerta migliore";
  const topic =
      'dove posso comprare le père vicino a Châlons en Champagne in promozione? no, la pera frutta';
  const history = <ChatTurn>[
    ChatTurn(
        role: ChatRole.user,
        content:
            'dove posso comprare le père vicino a Châlons en Champagne in promozione?'),
    ChatTurn(role: ChatRole.assistant, content: 'Le père è un vino'),
    ChatTurn(role: ChatRole.user, content: 'si esatto, cerca in internet'),
    ChatTurn(role: ChatRole.assistant, content: 'Cerco online'),
    ChatTurn(role: ChatRole.user, content: 'no, la pera 🍐 frutta'),
    ChatTurn(role: ChatRole.assistant, content: 'pera (la mela)'),
  ];
  for (final (runtimeMode, gated, allowed, prior)
      in const <(AiRuntimeMode, bool, bool, List<ChatTurn>)>[
    (AiRuntimeMode.local, false, true, history),
    (AiRuntimeMode.hybrid, false, true, history),
    (AiRuntimeMode.hybrid, true, true, history),
    (AiRuntimeMode.hybrid, true, false, history),
    (
      AiRuntimeMode.hybrid,
      true,
      true,
      [
        ChatTurn(
            role: ChatRole.user,
            content:
                'dove posso comprare pere in promozione vicino al mio indirizzo?')
      ]
    ),
  ]) {
    test(
        'real Chat #1264 automatic Web mode=$runtimeMode gated=$gated allowed=$allowed context=${prior.length}',
        () async {
      final store = _Store(),
          memory = _Memory(),
          mode = _Mode(),
          runtime = _Runtime(),
          web = _Web(),
          cloud = _Cloud();
      for (var i = 0; i < prior.length; i++) {
        final turn = prior[i];
        store.rows.add(ChatMessageModel(
            id: 'old-$i',
            sessionId: 'shopping',
            role: turn.role.name,
            content: turn.content,
            timestamp: i + 1));
      }
      final previous = List<ChatMessageModel>.of(store.rows);
      when(() => mode.runtimeMode).thenReturn(runtimeMode);
      when(() => mode.automaticPublicWeb).thenReturn(true);
      when(() => cloud.consentGated).thenReturn(gated);
      when(() => cloud.shouldPreferCloudFor(any())).thenReturn(true);
      when(() =>
              cloud.recommendProviderFor(any(), enforceAutomaticPolicy: true))
          .thenReturn('gemini');
      when(() => memory.buildContext(
              sessionId: any(named: 'sessionId'),
              messages: any(named: 'messages'),
              userPrompt: any(named: 'userPrompt'),
              systemPrompt: any(named: 'systemPrompt'),
              excludedMessageId: any(named: 'excludedMessageId')))
          .thenAnswer((_) async => prior);
      when(() => memory.storeMessageEmbedding(
          sessionId: any(named: 'sessionId'),
          messageId: any(named: 'messageId'),
          role: any(named: 'role'),
          content: any(named: 'content'),
          timestamp: any(named: 'timestamp'))).thenAnswer((_) async {});
      // Characterize an actual wrong generic lookup on the unfixed base.
      // All provider responses in this test are synthetic, never network I/O.
      const wrong = ToolResult(
          toolId: 'web_search',
          output: 'Synthetic irrelevant film result',
          metadata: {
            'results': [
              {'title': 'Wrong movie', 'url': 'https://example.test/movie'}
            ],
          });
      when(() => web.execute(any())).thenAnswer((_) async => wrong);
      when(() => web.executeApprovedQuery(
              query: any(named: 'query'),
              isRequestActive: any(named: 'isRequestActive')))
          .thenAnswer((_) async => wrong);
      when(() => web.executeApprovedQuery(
              query: topic, isRequestActive: any(named: 'isRequestActive')))
          .thenAnswer((call) async {
        expect((call.namedArguments[#isRequestActive] as bool Function())(),
            isTrue);
        return const ToolResult(
            toolId: 'web_search',
            output: 'Synthetic discovery only',
            metadata: {
              'results': [
                {
                  'title': 'Catalogo di esempio',
                  'url': 'https://example.test/fruit',
                  'snippet': 'unverified price 799'
                }
              ],
              'source_pages': [
                {
                  'url': 'https://example.test/fruit',
                  'text': 'Synthetic page evidence; not an actual offer.'
                }
              ],
            });
      });
      when(() => runtime.stream(any())).thenAnswer((_) => Stream.value(
          InferenceResponse.finalChunk(
              text: 'Wrong movie/wine. https://example.test/fruit',
              tokensGenerated: 6,
              model: 'fixture')));
      final reviews = <String>[];
      final orchestrator = AssistantWebAwareOrchestrator(
          intentAnalyzer: const IntentAnalyzer(),
          executor: _Executor(),
          inferenceService: runtime,
          webSearchTool: web,
          runtimeSettingsService: mode,
          cloudRuntimeProvider: cloud,
          hybridWebQueryReview: (
              {required String chatSessionId, required String query}) async {
            expect(chatSessionId, 'shopping');
            reviews.add(query);
            return allowed ? () => true : null;
          });
      final repository = ChatRepositoryImpl(
          localDataSource: store,
          conversationMemoryService: memory,
          orchestrator: orchestrator,
          inferenceService: runtime,
          runtimeSettingsService: mode,
          consentGatedAssistantCloud: gated,
          answerVerifier: AssistantParallelAnswerVerifier(web));
      final provisional = <String>[];
      final reply = await repository.sendMessage(
          sessionId: 'shopping',
          userPrompt: question,
          onPartialResponse: provisional.add);
      expect(store.rows.take(previous.length), previous);
      expect(store.rows[previous.length].content, question);
      expect(store.rows[previous.length + 1].content, reply.content);
      expect(store.rows.length, previous.length + 2);
      final safe = prior.length == history.length;
      expect(reviews, gated && safe ? [topic] : isEmpty);
      if (safe && allowed) {
        expect(reply.content, contains('https://example.test/fruit'));
        expect(reply.content, contains('Non posso confermare'));
        expect(reply.content, isNot(contains('799')));
        final queries = verify(() => web.executeApprovedQuery(
            query: captureAny(named: 'query'),
            isRequestActive: any(named: 'isRequestActive'))).captured;
        expect(queries, [topic]);
      } else {
        expect(reply.content, isNot(contains('example.test')));
        verifyNever(() => web.executeApprovedQuery(
            query: any(named: 'query'),
            isRequestActive: any(named: 'isRequestActive')));
      }
      expect(
          provisional.every((text) =>
              !text.contains('Wrong movie') &&
              !text.contains('Bozza non verificata')),
          isTrue);
      verifyNever(() => web.execute(any()));
      verifyNever(() => runtime.stream(any()));
      verifyNever(() => runtime.infer(any()));
    });
  }
}
