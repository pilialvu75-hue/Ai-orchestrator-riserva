import 'dart:async';
import 'dart:io';

import 'package:ai_orchestrator/app/integrations/assistant_workshop_public_web_reader.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_pinned_dns_resolver.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_public_web_page_fetcher.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ai_orchestrator/core/orchestrator/assistant_web_aware_orchestrator.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';
import 'package:ai_orchestrator/features/chat/data/services/chat_file_context_service.dart';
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

class _Files extends Mock implements ChatFileContextService {}

void main() {
  setUpAll(() {
    registerFallbackValue(() => true);
    registerFallbackValue(const <ChatAttachment>[]);
    registerFallbackValue(
        const InferenceRequest(sessionId: 'fixture', prompt: 'fixture'));
  });
  test('real Chat protected direct URL revoke has no outbound GET or late reply; next turn succeeds', () async {
    final store = _Store(), memory = _Memory(), mode = _Mode(),
        runtime = _Runtime(), web = _Web(), cloud = _Cloud();
    const prior = 'Earlier saved fixture answer';
    store.rows.add(const ChatMessageModel(id:'old-message',sessionId:'direct-link',
        role:'assistant',content:prior,timestamp:1));
    when(() => mode.runtimeMode).thenReturn(AiRuntimeMode.hybrid);
    when(() => mode.automaticPublicWeb).thenReturn(false);
    when(() => cloud.consentGated).thenReturn(true);
    when(() => memory.buildContext(
      sessionId:any(named:'sessionId'), messages:any(named:'messages'),
      userPrompt:any(named:'userPrompt'), systemPrompt:any(named:'systemPrompt'),
      excludedMessageId:any(named:'excludedMessageId')))
        .thenAnswer((_) async => const <ChatTurn>[]);
    when(() => memory.storeMessageEmbedding(
      sessionId:any(named:'sessionId'),messageId:any(named:'messageId'),
      role:any(named:'role'),content:any(named:'content'),timestamp:any(named:'timestamp')))
        .thenAnswer((_) async {});
    var gets = 0, dnsCalls = 0;
    var permission = true;
    final reviewQueries = <String>[];
    final started = Completer<void>();
    final pending = Completer<void>();
    final client = MockClient((req) async {
      gets++;
      expect(req.url.toString(),'https://example.org/release');
      expect(req.headers['cookie'],isNull);
      expect(req.headers['authorization'],isNull);
      return http.Response('<main>Retrieved public fixture text</main>',200,
          headers:{'content-type':'text/html'});
    });
    addTearDown(client.close);
    final dns = WorkshopPinnedDnsResolver(lookup: (_) async {
      if (++dnsCalls == 1) {
        started.complete();
        await pending.future;
      }
      return [InternetAddress('93.184.216.34')];
    });
    final reader = AssistantWorkshopPublicWebReader.forTesting(
        WorkshopPublicWebPageFetcher(client:client,resolver:dns.resolve,
          timeout:const Duration(seconds:2), preferMainContent:true));
    final assistant = AssistantWebAwareOrchestrator(
      intentAnalyzer:const IntentAnalyzer(),executor:_Executor(),
      inferenceService:runtime,webSearchTool:web,runtimeSettingsService:mode,
      cloudRuntimeProvider:cloud,publicWebReader:reader,
      hybridPublicLinkReview:({required chatSessionId,required query}) async {
        expect(chatSessionId,'direct-link');
        reviewQueries.add(query);
        return ()=>permission;
      });
    final repository = ChatRepositoryImpl(localDataSource:store,
        conversationMemoryService:memory,orchestrator:assistant,
        inferenceService:runtime,runtimeSettingsService:mode,
        consentGatedAssistantCloud:true);
    const question = 'leggi https://example.org/release';
    final provisional = <String>[];
    final first = repository.sendMessage(sessionId:'direct-link',userPrompt:question,
        onPartialResponse:provisional.add).then<Object>((result)=>result,
          onError:(Object error)=>error);
    await started.future;
    permission = false;
    pending.complete();
    final outcome = await first;
    expect(gets,0);
    expect(outcome,isA<ServerFailure>().having((f)=>f.message,'message',
        contains('approval or mode changed')));
    expect(store.rows.map((r)=>r.content),[prior,question]);
    expect(provisional.every((s)=>!s.contains('Retrieved public fixture text')),isTrue);
    permission = true;
    final next = await repository.sendMessage(sessionId:'direct-link',userPrompt:question);
    expect(gets,1);
    expect(reviewQueries,['https://example.org/release','https://example.org/release']);
    expect(next.content,contains('Retrieved public fixture text'));
    expect(store.rows.map((r)=>r.content),[prior,question,question,next.content]);
    verifyNever(()=>runtime.stream(any()));
    verifyNever(()=>web.execute(any()));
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
  for (final (runtimeMode, gated, allowed, prior, automatic, revoke, file)
      in const <(
    AiRuntimeMode,
    bool,
    bool,
    List<ChatTurn>,
    bool,
    bool,
    String
  )>[
    (AiRuntimeMode.local, false, true, history, true, false, 'none'),
    (AiRuntimeMode.hybrid, false, true, history, true, false, 'none'),
    (AiRuntimeMode.hybrid, true, true, history, true, false, 'none'),
    (AiRuntimeMode.hybrid, true, false, history, true, false, 'none'),
    (
      AiRuntimeMode.hybrid,
      true,
      true,
      [
        ChatTurn(
            role: ChatRole.user,
            content:
                'dove posso comprare pere in promozione vicino al mio indirizzo?')
      ],
      true,
      false,
      'none'
    ),
    (AiRuntimeMode.local, false, true, history, false, false, 'none'),
    (AiRuntimeMode.hybrid, false, true, history, false, false, 'none'),
    (AiRuntimeMode.hybrid, true, true, history, false, false, 'none'),
    (AiRuntimeMode.hybrid, true, false, history, false, false, 'none'),
    (AiRuntimeMode.local, false, true, history, true, true, 'none'),
    (AiRuntimeMode.hybrid, false, true, history, true, true, 'none'),
    (AiRuntimeMode.local, false, true, history, true, false, 'empty'),
    (AiRuntimeMode.local, false, true, history, true, false, 'document'),
    (
      AiRuntimeMode.hybrid,
      false,
      true,
      [
        ...history,
        ChatTurn(
            role: ChatRole.system, content: 'PRIVATE_SYSTEM_SOURCE_SENTINEL'),
        ChatTurn(
            role: ChatRole.assistant,
            content: 'PRIVATE_ASSISTANT_SOURCE_SENTINEL',
            excludeFromContext: true)
      ],
      true,
      false,
      'none'
    ),
    (
      AiRuntimeMode.hybrid,
      true,
      true,
      [
        ...history,
        ChatTurn(
            role: ChatRole.user,
            content: 'dove posso comprare pere in promozione?',
            excludeFromContext: true)
      ],
      true,
      false,
      'none'
    ),
  ]) {
    test(
        'real Chat #1264 mode=$runtimeMode gated=$gated allowed=$allowed context=${prior.length} auto=$automatic revoke=$revoke file=$file',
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
      var currentAutomatic = automatic;
      bool? afterRevoke, afterReenable;
      when(() => mode.automaticPublicWeb).thenAnswer((_) => currentAutomatic);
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
        final active = call.namedArguments[#isRequestActive] as bool Function();
        expect(active(), isTrue);
        if (revoke) {
          currentAutomatic = false;
          afterRevoke = active();
          currentAutomatic = true;
          afterReenable = active();
        }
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
      final fileService = _Files();
      final attachments = file == 'none'
          ? const <ChatAttachment>[]
          : const [
              ChatAttachment(
                  id: 'file',
                  type: ChatAttachmentType.file,
                  path: '/fixture/file.txt',
                  name: 'file.txt'),
            ];
      when(() => fileService.buildContext(
              sessionId: any(named: 'sessionId'),
              userPrompt: any(named: 'userPrompt'),
              attachments: any(named: 'attachments'),
              compactForLocal: any(named: 'compactForLocal')))
          .thenAnswer((_) async => file == 'document'
              ? const ChatFileContext(
                  prompt: 'Synthetic untrusted document evidence', sources: 1)
              : null);
      if (file == 'document') {
        when(() => runtime.stream(any())).thenAnswer((_) => Stream.value(
            InferenceResponse.finalChunk(
                text: 'Document fixture answer', tokensGenerated: 3)));
      }
      final repository = ChatRepositoryImpl(
          localDataSource: store,
          conversationMemoryService: memory,
          orchestrator: orchestrator,
          inferenceService: runtime,
          runtimeSettingsService: mode,
          consentGatedAssistantCloud: gated,
          fileContextService: file == 'none' ? null : fileService,
          answerVerifier: AssistantParallelAnswerVerifier(web));
      final provisional = <String>[];
      final delivery = repository.sendMessage(
          sessionId: 'shopping',
          userPrompt: question,
          systemPrompt: 'PRIVATE_SYSTEM_PROMPT_SENTINEL',
          attachments: attachments,
          onPartialResponse: provisional.add);
      if (revoke) {
        await expectLater(delivery, throwsA(isA<ServerFailure>()));
        expect(afterRevoke, isFalse);
        expect(afterReenable, isFalse);
        expect(store.rows.length, previous.length + 1);
        expect(provisional.every((text) => !text.contains('example.test')),
            isTrue);
        verify(() => web.executeApprovedQuery(
            query: topic,
            isRequestActive: any(named: 'isRequestActive'))).called(1);
        verifyNever(() => web.execute(any()));
        verifyNever(() => runtime.stream(any()));
        return;
      }
      final reply = await delivery;
      expect(store.rows.take(previous.length), previous);
      expect(store.rows[previous.length].content, question);
      expect(store.rows[previous.length + 1].content, reply.content);
      expect(store.rows.length, previous.length + 2);
      final safe = prior.length >= history.length &&
          !prior.any(
              (turn) => turn.role == ChatRole.user && turn.excludeFromContext);
      expect(reviews, gated && safe ? [topic] : isEmpty);
      if (file == 'document') {
        expect(reply.content, 'Document fixture answer');
        final request = verify(() => runtime.stream(captureAny()))
            .captured
            .single as InferenceRequest;
        expect(request.allowWebSearchTool, isFalse);
        expect(request.trustedDocumentWebQuery, isNull);
        expect(request.context, isEmpty);
        verifyNever(() => web.execute(any()));
        verifyNever(() => web.executeApprovedQuery(
            query: any(named: 'query'),
            isRequestActive: any(named: 'isRequestActive')));
        return;
      }
      if (safe && allowed && (automatic || gated) && file == 'none') {
        expect(reply.content, contains('https://example.test/fruit'));
        expect(reply.content, contains('Non posso confermare'));
        expect(reply.content, isNot(contains('799')));
        final queries = verify(() => web.executeApprovedQuery(
            query: captureAny(named: 'query'),
            isRequestActive: any(named: 'isRequestActive'))).captured;
        expect(queries, [topic]);
      } else {
        if (!automatic && !gated) {
          expect(reply.content, contains('Cerca in internet'));
        }
        if (file == 'empty') expect(reply.content, contains('documento'));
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
