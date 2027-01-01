import 'dart:async';
import 'dart:io';
import 'package:ai_orchestrator/app/integrations/assistant_workshop_public_web_reader.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_pinned_dns_resolver.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_public_web_page_fetcher.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_event.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_state.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/orchestrator_state_engine.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/tools/tool.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/features/chat/data/repositories/cloud_web_enriching_chat_repository.dart';
import 'package:ai_orchestrator/features/chat/domain/repositories/chat_repository.dart';

void main() {
  group('CloudWebEnrichingChatRepository', () {
    for (final revokeDuringDns in [true, false]) {
      test('revoked explicit Cloud direct URL stops before second route (DNS=$revokeDuringDns)', () async {
        var mode = AiRuntimeMode.cloud;
        final pending = Completer<void>();
        final started = Completer<void>();
        var gets = 0;
        final client = MockClient((req) async {
          gets++;
          expect(req.url.toString(), 'https://example.com/');
          expect(req.method, 'GET');
          if (!revokeDuringDns) {
            started.complete();
            await pending.future;
          }
          return http.Response('<main>Late public fixture content</main>', 200,
              headers: {'content-type':'text/html'});
        });
        addTearDown(client.close);
        final dns = WorkshopPinnedDnsResolver(lookup: (_) async {
          if (revokeDuringDns) {
            started.complete();
            await pending.future;
          }
          return [InternetAddress('93.184.216.34')];
        });
        final reader = AssistantWorkshopPublicWebReader.forTesting(
          WorkshopPublicWebPageFetcher(client:client, resolver:dns.resolve,
            timeout:const Duration(seconds:2), preferMainContent:true));
        final delegate = _CapturingChatRepository();
        final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search', output:'unused'));
        final repository = CloudWebEnrichingChatRepository(delegate:delegate,
          webSearchTool:tool, runtimeMode:() => mode, publicWebReader:reader);
        final send = repository.sendMessage(sessionId:'direct-url-revoked',
          userPrompt:'Leggi https://example.com/');
        final outcome = send.then<Object>((value) => value, onError: (Object error) => error);
        await started.future;
        mode = AiRuntimeMode.hybrid;
        pending.complete();
        final result = await outcome;
        expect(gets, revokeDuringDns ? 0 : 1, reason:'Revocation during DNS must stop the initial GET');
        expect(delegate.sendCalls,0,reason:'Do not re-enter the newly selected mode with the old URL');
        expect(delegate.lastSystemPrompt,isNull);
        expect(tool.calls,0);
        expect(result, isA<Failure>().having((f) => f.message, 'message', contains('AI mode changed')));
      });
    }

    for (final status in [200, 503]) {
      test('active explicit Cloud direct URL preserves existing delegate path ($status)', () async {
        var gets = 0;
        final client = MockClient((req) async {
          gets++;
          expect(req.url.toString(),'https://example.com/');
          expect(req.method,'GET');
          return http.Response('<main>Active public fixture content</main>',status,
              headers:{'content-type':'text/html'});
        });
        addTearDown(client.close);
        final dns = WorkshopPinnedDnsResolver(lookup: (_) async =>
            [InternetAddress('93.184.216.34')]);
        final reader = AssistantWorkshopPublicWebReader.forTesting(
          WorkshopPublicWebPageFetcher(client:client,resolver:dns.resolve,
            timeout:const Duration(seconds:2), preferMainContent:true));
        final delegate = _CapturingChatRepository();
        final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search', output:'unused'));
        final repository = CloudWebEnrichingChatRepository(delegate:delegate,
          webSearchTool:tool, runtimeMode:() => AiRuntimeMode.cloud, publicWebReader:reader);
        await repository.sendMessage(sessionId:'direct-url-active',
          userPrompt:'Leggi https://example.com/');
        expect(gets,1);
        expect(delegate.sendCalls,1);
        expect(tool.calls,0);
        if (status == 200) {
          expect(delegate.lastSystemPrompt,contains('Active public fixture content'));
        } else {
          expect(delegate.lastSystemPrompt,contains('could not be read'));
          expect(delegate.lastSystemPrompt,isNot(contains('Active public fixture content')));
        }
      });
    }

    test('actual state engine exposes cancelled direct URL and recovers persisted history', () async {
      var mode = AiRuntimeMode.cloud;
      final pending = Completer<void>();
      final started = Completer<void>();
      final client = MockClient((req) async {
        started.complete();
        await pending.future;
        return http.Response('<main>Late public fixture content</main>',200,
            headers:{'content-type':'text/html'});
      });
      addTearDown(client.close);
      final dns = WorkshopPinnedDnsResolver(lookup: (_) async =>
          [InternetAddress('93.184.216.34')]);
      final reader = AssistantWorkshopPublicWebReader.forTesting(
        WorkshopPublicWebPageFetcher(client:client,resolver:dns.resolve,
          timeout:const Duration(seconds:2), preferMainContent:true));
      const earlier = ChatMessage(id:'old',sessionId:'direct-url-ui',role:'assistant',content:'Earlier saved answer',timestamp:1);
      final delegate = _CapturingChatRepository(messages:const [earlier]);
      final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search', output:'unused'));
      final repository = CloudWebEnrichingChatRepository(delegate:delegate,
        webSearchTool:tool, runtimeMode:() => mode, publicWebReader:reader);
      final engine = OrchestratorStateEngine(chatRepository:repository);
      addTearDown(engine.close);
      final initial = engine.stream.firstWhere((s) => s is ChatLoaded);
      engine.add(const LoadMessagesEvent(sessionId:'direct-url-ui'));
      await initial;
      final recovered = engine.stream.firstWhere((s) => s is ChatLoaded &&
          (s.runtimeMessage?.contains('AI mode changed') ?? false) &&
          s.messages.length == 1 && s.messages.single.id == earlier.id);
      engine.add(const SendMessageEvent(sessionId:'direct-url-ui',
        userPrompt:'Leggi https://example.com/'));
      await started.future;
      mode = AiRuntimeMode.hybrid;
      pending.complete();
      final terminal = await recovered.timeout(const Duration(seconds:3)) as ChatLoaded;
      expect(terminal.messages, [earlier]);
      expect(terminal.messages.any((m)=>m.isPending), isFalse);
      expect(terminal.runtimeMessage, 'Web request cancelled because the AI mode changed. Please resend.');
      expect(terminal.suggestOpeningSettings,isFalse);
      expect(delegate.sendCalls,0);
      expect(delegate.lastSystemPrompt,isNull);
      expect(tool.calls,0);
    });

    const verification = 'cerca in internet e conferma l’ultima risposta';
    const topic = 'Chi è il presidente attuale degli Stati Uniti?';
    List<ChatMessage> history(String user, {List<ChatAttachment> attachments = const []}) => [
      ChatMessage(id:'user1',sessionId:'s1',role:'user',content:user,timestamp:1,attachments:attachments),
      const ChatMessage(id:'assistant1',sessionId:'s1',role:'assistant',content:'Fixture WRONG assistant answer',timestamp:2),
    ];
    for (final (label, messages, expectedQuery) in [
      ('prior public topic', history(topic), topic),
      ('no prior topic', <ChatMessage>[], null),
      ('private previous question', history('Qual è il mio indirizzo?'), null),
      ('attached previous question', history(topic, attachments: const [ChatAttachment(id:'file',type:ChatAttachmentType.file,path:'fixture.txt',name:'fixture.txt')]), null),
      ('ambiguous latest user turn', [...history(topic), ...history('ciao')], null),
      ('verification bridge', [...history(topic), ...history('fonti')], topic),
      ('already persisted identical verification bridge', [...history(topic), ...history(verification)], topic),
      ('exactly three bridges', [...history(topic), ...history('fonti'), ...history(verification), ...history('cerca in internet')], topic),
      ('four bridges refuse stale topic', [...history(topic), ...history('fonti'), ...history(verification), ...history('cerca in internet'), ...history('fonti')], null),
      ('pending UI row is not a trusted persisted topic', [...history(topic), const ChatMessage(id:'pending-user-fixture',sessionId:'s1',role:'user',content:verification,timestamp:3)], null),
      ('foreign session row is a boundary', [...history(topic), const ChatMessage(id:'foreign',sessionId:'s2',role:'user',content:topic,timestamp:3)], null),
      ('debug row is a boundary', [...history(topic), const ChatMessage(id:'debug-lab-fixture',sessionId:'s1',role:'user',content:topic,timestamp:3)], null),
    ]) {
      test('cloud explicit verification $label rejects bare discovery', () async {
        final delegate = _CapturingChatRepository(messages:messages);
        final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search', output:'Unopened fixture snippet'));
        final repository = CloudWebEnrichingChatRepository(delegate:delegate, webSearchTool:tool, runtimeMode:()=>AiRuntimeMode.cloud);
        await repository.sendMessage(sessionId:'s1',userPrompt:verification);
        expect(tool.lastQuery,expectedQuery);
        expect(tool.calls,expectedQuery==null?0:1);
        expect(delegate.lastSystemPrompt,contains('[WEB SEARCH UNAVAILABLE]'));
        expect(delegate.lastSystemPrompt,isNot(contains('Fixture WRONG assistant answer')));
        expect(delegate.lastUserPrompt,verification);
      });
    }

    for (final command in [
      'cerca in internet',
      'search the web',
      'Recherche sur Internet',
      'Busca en internet',
    ]) {
      test('Cloud bare command resolves preceding public topic: $command', () async {
        final delegate = _CapturingChatRepository(messages: history(topic));
        final tool = _FakeWebSearchTool(result: const ToolResult(
          toolId: 'web_search', output: 'Opened synthetic evidence',
          metadata: {'source_pages': [
            {'url': 'https://example.test/office', 'text': 'Synthetic evidence'},
          ]},
        ));
        final repository = CloudWebEnrichingChatRepository(
          delegate: delegate, webSearchTool: tool,
          runtimeMode: () => AiRuntimeMode.cloud,
        );
        await repository.sendMessage(sessionId: 's1', userPrompt: command);
        expect(tool.calls, 1);
        expect(tool.lastQuery, topic);
        expect(delegate.lastSystemPrompt, contains('[WEB SEARCH RESULTS]'));
        expect(delegate.lastUserPrompt, command);
      });
    }

    for (final (label, messages) in [
      ('no topic', <ChatMessage>[]),
      ('private topic', history('Qual è il mio indirizzo?')),
      ('ambiguous recent turn', [...history(topic), ...history('ciao')]),
      ('attached topic', history(topic, attachments: const [
        ChatAttachment(id: 'file', type: ChatAttachmentType.file,
          path: 'fixture.txt', name: 'fixture.txt'),
      ])),
      ('too many bridges', [
        ...history(topic), ...history('fonti'), ...history('fonti'),
        ...history(verification), ...history('cerca in internet'),
      ]),
    ]) {
      test('Cloud bare command never transmits literal or unsafe topic ($label)', () async {
        final delegate = _CapturingChatRepository(messages: messages);
        final tool = _FakeWebSearchTool(result: const ToolResult(
          toolId: 'web_search', output: 'Must not search',
        ));
        final repository = CloudWebEnrichingChatRepository(
          delegate: delegate, webSearchTool: tool,
          runtimeMode: () => AiRuntimeMode.cloud,
        );
        await repository.sendMessage(sessionId: 's1', userPrompt: 'cerca in internet');
        expect(tool.calls, 0);
        expect(delegate.lastSystemPrompt, contains('[WEB SEARCH UNAVAILABLE]'));
        expect(delegate.lastSystemPrompt, isNot(contains('Must not search')));
      });
    }

    test('Cloud contextual search retains original consent, attachment and offline gates', () async {
      for (final (mode, gated, systemPrompt, attachments) in [
        (AiRuntimeMode.cloud, true, null, <ChatAttachment>[]),
        (AiRuntimeMode.local, false, null, <ChatAttachment>[]),
        (AiRuntimeMode.hybrid, false, null, <ChatAttachment>[]),
        (AiRuntimeMode.cloud, false,
          '[AI_ORCHESTRATOR_WEB_ACCESS_DISABLED_OFFLINE]', <ChatAttachment>[]),
        (AiRuntimeMode.cloud, false, null, [
          const ChatAttachment(id: 'file', type: ChatAttachmentType.file,
            path: 'input.txt', name: 'input.txt'),
        ]),
      ]) {
        final delegate = _CapturingChatRepository(messages: history(topic));
        final tool = _FakeWebSearchTool(result: const ToolResult(
          toolId: 'web_search', output: 'Must not search',
        ));
        final repository = CloudWebEnrichingChatRepository(
          delegate: delegate, webSearchTool: tool,
          runtimeMode: () => mode, consentGatedAssistantCloud: gated,
          automaticPublicWeb: () => true,
        );
        await repository.sendMessage(sessionId: 's1',
          userPrompt: 'cerca in internet', systemPrompt: systemPrompt,
          attachments: attachments);
        expect(tool.calls, 0);
        expect(delegate.historyReads, 0);
        expect(delegate.sendCalls, 1);
      }
    });

    test('Cloud contextual current fact does not use a bare discovery snippet', () async {
      final delegate = _CapturingChatRepository(messages: history(topic));
      final tool = _FakeWebSearchTool(result: const ToolResult(
        toolId: 'web_search', output: 'Unopened synthetic claim',
      ));
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
      );
      await repository.sendMessage(sessionId: 's1', userPrompt: 'cerca in internet');
      expect(tool.lastQuery, topic);
      expect(delegate.lastSystemPrompt, contains('[WEB SEARCH UNAVAILABLE]'));
      expect(delegate.lastSystemPrompt, isNot(contains('Unopened synthetic claim')));
    });

    test('cloud explicit verification accepts opened synthetic source only', () async {
      final delegate = _CapturingChatRepository(messages:history(topic));
      final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search', output:'Synthetic opened receipt', metadata:{'source_pages':[{'url':'https://example.test/office','text':'Synthetic evidence'}]}));
      final repository = CloudWebEnrichingChatRepository(delegate:delegate, webSearchTool:tool, runtimeMode:()=>AiRuntimeMode.cloud);
      await repository.sendMessage(sessionId:'s1',userPrompt:verification);
      expect(tool.lastQuery,topic);
      expect(delegate.lastSystemPrompt,contains('[WEB SEARCH RESULTS]'));
      expect(delegate.lastSystemPrompt,isNot(contains('[WEB SEARCH UNAVAILABLE]')));
      expect(delegate.lastUserPrompt,verification);
    });

    test('cloud explicit verification respects existing consent and mode gates', () async {
      for (final (mode, gated) in [(AiRuntimeMode.cloud,true),(AiRuntimeMode.local,false),(AiRuntimeMode.hybrid,false)]) {
        final delegate = _CapturingChatRepository(messages:history(topic));
        final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search', output:'not used'));
        final repository = CloudWebEnrichingChatRepository(delegate:delegate, webSearchTool:tool, runtimeMode:()=>mode,consentGatedAssistantCloud:gated);
        await repository.sendMessage(sessionId:'s1',userPrompt:verification);
        expect(tool.calls,0);
        expect(delegate.historyReads,0);
        expect(delegate.lastUserPrompt,verification);
      }
    });

    test('cloud explicit verification mode revoked while history is pending', () async {
      var mode = AiRuntimeMode.cloud;
      final pendingHistory = Completer<List<ChatMessage>>();
      final delegate = _CapturingChatRepository(historyFuture:pendingHistory.future);
      final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search', output:'not used'));
      final repository = CloudWebEnrichingChatRepository(delegate:delegate, webSearchTool:tool, runtimeMode:()=>mode);
      final send = repository.sendMessage(sessionId:'s1',userPrompt:verification);
      final outcome = expectLater(send, throwsA(isA<Failure>().having(
        (f) => f.message, 'message', contains('AI mode changed'))));
      expect(delegate.historyReads,1);
      expect(delegate.sendCalls,0);
      mode = AiRuntimeMode.hybrid;
      pendingHistory.complete(history(topic));
      await outcome;
      expect(tool.calls,0);
      expect(delegate.sendCalls,0);
      expect(delegate.lastSystemPrompt,isNull);
    });

    test('cloud explicit verification mode revoked during source lookup', () async {
      var mode = AiRuntimeMode.cloud;
      final delegate = _CapturingChatRepository(messages:history(topic));
      final tool = _LeaseSearchTool();
      final repository = CloudWebEnrichingChatRepository(delegate:delegate, webSearchTool:tool, runtimeMode:()=>mode);
      final send = repository.sendMessage(sessionId:'s1',userPrompt:verification);
      final outcome = expectLater(send, throwsA(isA<Failure>().having(
        (f) => f.message, 'message', contains('AI mode changed'))));
      await tool.started.future;
      expect(tool.active!(),true);
      mode = AiRuntimeMode.local;
      expect(tool.active!(),false);
      tool.result.complete(const ToolResult(toolId:'web_search', output:'Late source must not be used', metadata:{'source_pages':[{'url':'https://example.test/office','text':'Synthetic evidence'}]}));
      await outcome;
      expect(delegate.sendCalls,0);
      expect(delegate.lastSystemPrompt,isNull);
    });

    test('Cloud observed mode revocation cannot be reactivated', () async {
      var mode = AiRuntimeMode.cloud;
      final delegate = _CapturingChatRepository(messages: history(topic));
      final tool = _LeaseSearchTool();
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool, runtimeMode: () => mode,
      );
      final send = repository.sendMessage(sessionId: 's1', userPrompt: verification);
      final outcome = expectLater(send, throwsA(isA<Failure>()));
      await tool.started.future;
      mode = AiRuntimeMode.hybrid;
      expect(tool.active!(), isFalse);
      mode = AiRuntimeMode.cloud;
      expect(tool.active!(), isFalse, reason: 'Old request must stay revoked');
      tool.result.complete(const ToolResult(toolId: 'web_search', output: 'Late source'));
      await outcome;
      expect(delegate.sendCalls, 0);
    });

    test('actual state engine recovers history after Cloud search mode switch', () async {
      var mode = AiRuntimeMode.cloud;
      const earlier = ChatMessage(id: 'old', sessionId: 'search-ui',
        role: 'assistant', content: 'Earlier saved answer', timestamp: 1);
      final delegate = _CapturingChatRepository(messages: const [earlier]);
      final tool = _LeaseSearchTool();
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool, runtimeMode: () => mode,
      );
      final engine = OrchestratorStateEngine(chatRepository: repository);
      addTearDown(engine.close);
      final initial = engine.stream.firstWhere((s) => s is ChatLoaded);
      engine.add(const LoadMessagesEvent(sessionId: 'search-ui'));
      await initial;
      final recovered = engine.stream.firstWhere((s) => s is ChatLoaded &&
        (s.runtimeMessage?.contains('AI mode changed') ?? false) &&
        s.messages.length == 1 && s.messages.single.id == earlier.id);
      engine.add(const SendMessageEvent(sessionId: 'search-ui',
        userPrompt: 'Cerca in internet le ultime notizie'));
      await tool.started.future;
      mode = AiRuntimeMode.hybrid;
      tool.result.complete(const ToolResult(toolId: 'web_search', output: 'Late source'));
      final terminal = await recovered.timeout(const Duration(seconds: 3)) as ChatLoaded;
      expect(terminal.messages, [earlier]);
      expect(terminal.messages.any((m) => m.isPending), isFalse);
      expect(terminal.suggestOpeningSettings, isFalse);
      expect(delegate.sendCalls, 0);
    });

    test('cloud explicit verification DB lookup failure is fail closed', () async {
      final pendingHistory = Completer<List<ChatMessage>>();
      final delegate = _CapturingChatRepository(historyFuture:pendingHistory.future);
      final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search', output:'not used'));
      final repository = CloudWebEnrichingChatRepository(delegate:delegate, webSearchTool:tool, runtimeMode:()=>AiRuntimeMode.cloud);
      final send = repository.sendMessage(sessionId:'s1',userPrompt:verification);
      pendingHistory.completeError(StateError('Synthetic database failure'));
      await send;
      expect(tool.calls,0);
      expect(delegate.lastSystemPrompt,contains('[WEB SEARCH UNAVAILABLE]'));
      expect(delegate.lastSystemPrompt,isNot(contains('database failure')));
    });

    test('historical July Flutter plural versions uses public Web before Cloud inference', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(result: const ToolResult(
        toolId:'web_search', output:'SYNTHETIC_RELEASE_OPENED_FIXTURE',
        metadata:{'source_pages': [{'url':'https://example.test/releases','text':'Synthetic release evidence'}]},
      ));
      final repository = CloudWebEnrichingChatRepository(delegate:delegate,
        webSearchTool:tool, runtimeMode:()=>AiRuntimeMode.cloud, automaticPublicWeb:()=>true);
      const question = 'Cerca le ultime versioni di Flutter';
      await repository.sendMessage(sessionId:'s1',userPrompt:question);
      expect(tool.calls,1);
      expect(tool.lastQuery,'le ultime versioni di Flutter');
      expect(delegate.lastSystemPrompt,contains('SYNTHETIC_RELEASE_OPENED_FIXTURE'));
      expect(delegate.lastUserPrompt,question);
    });

    test('historical July Flutter plural versions explicit internet preserves existing consent semantics', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(result: const ToolResult(
        toolId:'web_search', output:'SYNTHETIC_RELEASE_OPENED_FIXTURE',
        metadata:{'source_pages': [{'url':'https://example.test/releases','text':'Synthetic evidence'}]},
      ));
      final repository = CloudWebEnrichingChatRepository(delegate:delegate,
        webSearchTool:tool, runtimeMode:()=>AiRuntimeMode.cloud, automaticPublicWeb:()=>false);
      await repository.sendMessage(sessionId:'s1',userPrompt:'Cerca in internet le ultime versioni di Flutter');
      expect(tool.calls,1);
      expect(tool.lastQuery,'le ultime versioni di Flutter');
      expect(delegate.lastSystemPrompt,contains('SYNTHETIC_RELEASE_OPENED_FIXTURE'));
    });

    test('plural release Cloud respects opt-in, private query and attachment/offline boundaries', () async {
      for (final (question, optIn, sys, files) in [
        ('Cerca le ultime versioni di Flutter',false,null,<ChatAttachment>[]),
        ('Cerca le ultime versioni di token',true,null,<ChatAttachment>[]),
        ('Cerca le ultime versioni di Flutter. Il mio token è sintetico',true,null,<ChatAttachment>[]),
        ('Cerca le ultime versioni del mio progetto',true,null,<ChatAttachment>[]),
        ('Cerca le ultime versioni di Flutter',true,'[AI_ORCHESTRATOR_WEB_ACCESS_DISABLED_OFFLINE]',<ChatAttachment>[]),
        ('Cerca le ultime versioni di Flutter',true,null,[const ChatAttachment(id:'file',type:ChatAttachmentType.file,path:'fixture.txt',name:'fixture.txt')]),
      ]) {
        final delegate = _CapturingChatRepository();
        final tool = _FakeWebSearchTool(result: const ToolResult(toolId:'web_search',output:'not used'));
        final repository = CloudWebEnrichingChatRepository(delegate:delegate,
          webSearchTool:tool,runtimeMode:()=>AiRuntimeMode.cloud,automaticPublicWeb:()=>optIn);
        await repository.sendMessage(sessionId:'s1',userPrompt:question,systemPrompt:sys,attachments:files);
        expect(tool.calls,0,reason:question);
        if (!optIn && question == 'Cerca le ultime versioni di Flutter') {
          expect(delegate.lastSystemPrompt,contains('[WEB SEARCH UNAVAILABLE]'));
        }
      }
    });

    test('injects fresh web context before explicit Cloud inference', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(
        result: const ToolResult(
          toolId: 'web_search',
          output: '1. Meteo Parigi\nURL: https://example.test/weather',
          metadata: {'source_pages': [
            {'url': 'https://example.test/weather', 'text': 'Synthetic opened weather page.'},
          ]},
        ),
      );
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate,
        webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => true,
      );

      await repository.sendMessage(
        sessionId: 's1',
        userPrompt: 'Che tempo fa oggi a Parigi?',
        systemPrompt: 'Base assistant prompt.',
      );

      expect(tool.calls, 1);
      expect(tool.lastQuery, contains('oggi a Parigi'));
      expect(delegate.lastSystemPrompt, contains('Base assistant prompt.'));
      expect(delegate.lastSystemPrompt, contains('[WEB SEARCH RESULTS]'));
      expect(delegate.lastSystemPrompt, contains('https://example.test/weather'));
    });

    test("consent-gated Cloud never pre-searches the user's private question",
        () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(
        result: const ToolResult(
          toolId: 'web_search',
          output: 'Would have leaked external query',
        ),
      );
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate,
        webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => true,
        consentGatedAssistantCloud: true,
      );
      await repository.sendMessage(
        sessionId: 's-consent',
        userPrompt: 'Che tempo fa oggi a Parigi? Il mio codice e 731',
        systemPrompt: 'Base assistant prompt.',
      );
      expect(tool.calls, 0);
      expect(delegate.sendCalls, 1);
      expect(delegate.lastSystemPrompt, 'Base assistant prompt.');
    });

    test('edited or repeated fixture question requires a lookup each turn', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(
        result: const ToolResult(toolId: 'web_search',
          output: 'Fixtures URL: https://example.test/fixtures',
          metadata: {'source_pages': [
            {'url': 'https://example.test/fixtures', 'text': 'Synthetic opened fixture page.'},
          ]}),
      );
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => true,
      );
      for (var i = 0; i < 2; i++) {
        await repository.sendMessage(sessionId: 'repeat-fixtures',
          userPrompt: 'Quali partite ci sono stasera?');
      }
      expect(tool.calls, 2);
      expect(delegate.lastSystemPrompt, contains('[WEB SEARCH RESULTS]'));
    });

    test('failed fixture search marks the answer unavailable', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(result: const ToolResult(
        toolId: 'web_search', output: '', success: false,
      ));
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => true,
      );
      await repository.sendMessage(sessionId: 'failed-fixtures',
        userPrompt: 'Quali partite ci sono stasera?');
      expect(tool.calls, 1);
      expect(delegate.lastSystemPrompt, contains('[WEB SEARCH UNAVAILABLE]'));
    });

    test('failed current news search marks verification unavailable', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(
        result: const ToolResult(
          toolId: 'web_search',
          output: '',
          success: false,
          error: 'network unavailable',
        ),
      );
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate,
        webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => true,
      );

      await repository.sendMessage(
        sessionId: 's2',
        userPrompt: 'Quali sono le ultime notizie?',
        systemPrompt: 'Base assistant prompt.',
      );

      expect(tool.calls, 1);
      expect(delegate.sendCalls, 1);
      expect(delegate.lastSystemPrompt, contains('[WEB SEARCH UNAVAILABLE]'));
      expect(delegate.lastSystemPrompt, contains('Base assistant prompt.'));
    });

    test('fresh query without an opened source does not become verified', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(result: const ToolResult(
        toolId: 'web_search',
        output: 'Snippet: current GitHub CLI version 999.0',
        metadata: {'source_pages_read': 1, 'results': [
          {'url': 'https://example.test/release', 'snippet': 'unverified 999.0'},
        ]},
      ));
      final notices = <String>[];
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => true,
      );
      await repository.sendMessage(
        sessionId: 'no-opened-source',
        userPrompt: 'Qual è l ultima versione stabile di GitHub CLI?',
        onRuntimeNotice: notices.add,
      );
      expect(tool.calls, 1);
      expect(delegate.lastSystemPrompt, contains('[WEB SEARCH UNAVAILABLE]'));
      expect(delegate.lastSystemPrompt, isNot(contains('999.0')));
      expect(notices, contains('Web verification unavailable.'));
    });

    test('Cloud automatic search requires opt-in and public query admission', () async {
      for (final (question, allowed) in [
        ('Quali notizie ci sono oggi?', false),
        ('Quali notizie ci sono oggi? Il mio token e privato', true),
      ]) {
        final delegate = _CapturingChatRepository();
        final tool = _FakeWebSearchTool(result: const ToolResult(
          toolId: 'web_search', output: 'Never sent',
        ));
        final repository = CloudWebEnrichingChatRepository(
          delegate: delegate, webSearchTool: tool,
          runtimeMode: () => AiRuntimeMode.cloud,
          automaticPublicWeb: () => allowed,
        );
        await repository.sendMessage(sessionId: 'blocked-query', userPrompt: question);
        expect(tool.calls, 0);
        expect(delegate.lastSystemPrompt, contains('[WEB SEARCH UNAVAILABLE]'));
      }
    });

    test('revoked Cloud automatic Web lease discards late results', () async {
      final delegate = _CapturingChatRepository();
      final tool = _LeaseSearchTool();
      var allowed = true;
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => allowed,
      );
      final done = repository.sendMessage(
        sessionId: 'revoked-web', userPrompt: 'Quali notizie ci sono oggi?',
      );
      await tool.started.future;
      expect(tool.active!(), isTrue);
      allowed = false;
      expect(tool.active!(), isFalse);
      tool.result.complete(const ToolResult(
        toolId: 'web_search', output: 'Late source',
        metadata: {'source_pages': [
          {'url': 'https://example.test/release', 'text': 'Late evidence'},
        ]},
      ));
      await done;
      expect(delegate.lastSystemPrompt, contains('[WEB SEARCH UNAVAILABLE]'));
      expect(delegate.lastSystemPrompt, isNot(contains('Late source')));
    });

    test('Observed Cloud automatic Web preference revocation is irreversible for this turn', () async {
      var allowed = true;
      final delegate = _CapturingChatRepository();
      final tool = _LeaseSearchTool();
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => allowed,
      );
      final send = repository.sendMessage(sessionId: 's1',
        userPrompt: 'Quali notizie ci sono oggi?');
      await tool.started.future;
      allowed = false;
      expect(tool.active!(), isFalse);
      allowed = true;
      expect(tool.active!(), isFalse, reason: 'Do not restart the old search');
      tool.result.complete(const ToolResult(toolId: 'web_search', output: 'Late source',
        metadata: {'source_pages': [
          {'url': 'https://example.test/release', 'text': 'Late evidence'},
        ]}));
      await send;
      expect(delegate.sendCalls, 1, reason: 'Same Cloud mode may continue without Web');
      expect(delegate.lastSystemPrompt, contains('[WEB SEARCH UNAVAILABLE]'));
      expect(delegate.lastSystemPrompt, isNot(contains('Late source')));
    });

    test('explicit public search retains discovery but does not claim verification', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(result: const ToolResult(
        toolId: 'web_search', output: 'Synthetic NOAA search result',
      ));
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate, webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
      );
      await repository.sendMessage(
        sessionId: 'explicit-public', userPrompt: 'Cerca sul web la spiegazione NOAA del cielo blu',
      );
      expect(tool.calls, 1);
      expect(delegate.lastSystemPrompt, contains('no public source page was opened'));
      expect(delegate.lastSystemPrompt, contains('Synthetic NOAA search result'));
    });

    test('does not pre-search ordinary Cloud conversation', () async {
      final delegate = _CapturingChatRepository();
      final tool = _FakeWebSearchTool(
        result: const ToolResult(
          toolId: 'web_search',
          output: 'unused',
        ),
      );
      final repository = CloudWebEnrichingChatRepository(
        delegate: delegate,
        webSearchTool: tool,
        runtimeMode: () => AiRuntimeMode.cloud,
        automaticPublicWeb: () => true,
      );

      await repository.sendMessage(
        sessionId: 's3',
        userPrompt: 'Spiegami la fotosintesi.',
      );

      expect(tool.calls, 0);
      expect(delegate.sendCalls, 1);
    });

    test('leaves Local and Hybrid routing untouched', () async {
      for (final mode in <AiRuntimeMode>[
        AiRuntimeMode.local,
        AiRuntimeMode.hybrid,
      ]) {
        final delegate = _CapturingChatRepository();
        final tool = _FakeWebSearchTool(
          result: const ToolResult(
            toolId: 'web_search',
            output: 'unused',
          ),
        );
        final repository = CloudWebEnrichingChatRepository(
          delegate: delegate,
          webSearchTool: tool,
          runtimeMode: () => mode,
        );

        await repository.sendMessage(
          sessionId: 's-$mode',
          userPrompt: 'Meteo oggi a Lione',
        );

        expect(tool.calls, 0);
        expect(delegate.sendCalls, 1);
      }
    });
  });
}

final class _LeaseSearchTool extends WebSearchTool {
  final started = Completer<void>();
  final result = Completer<ToolResult>();
  bool Function()? active;

  @override
  Future<ToolResult> executeApprovedQuery({
    required String query,
    required bool Function() isRequestActive,
  }) async {
    active = isRequestActive;
    started.complete();
    return result.future;
  }
}

final class _FakeWebSearchTool implements Tool {
  _FakeWebSearchTool({required this.result});

  final ToolResult result;
  int calls = 0;
  String? lastQuery;

  @override
  String get id => 'web_search';

  @override
  String get name => 'Fake web search';

  @override
  String get description => 'Fake';

  @override
  Future<ToolResult> execute(Map<String, dynamic> params) async {
    calls++;
    lastQuery = params['query']?.toString();
    return result;
  }
}

final class _CapturingChatRepository implements ChatRepository {
  _CapturingChatRepository({this.messages = const [], this.historyFuture});
  final List<ChatMessage> messages;
  final Future<List<ChatMessage>>? historyFuture;
  int sendCalls = 0;
  int historyReads = 0;
  String? lastUserPrompt;
  String? lastSystemPrompt;

  @override
  Future<List<ChatMessage>> getMessages(String sessionId) async {
    historyReads++;
    return historyFuture == null ? messages : await historyFuture!;
  }

  @override
  Future<ChatMessage> sendMessage({
    required String sessionId,
    required String userPrompt,
    String? systemPrompt,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
    void Function(String partialText)? onPartialResponse,
    void Function(String notice)? onRuntimeNotice,
  }) async {
    sendCalls++;
    lastUserPrompt = userPrompt;
    lastSystemPrompt = systemPrompt;
    return ChatMessage(
      id: 'assistant-$sendCalls',
      sessionId: sessionId,
      role: 'assistant',
      content: 'ok',
      timestamp: sendCalls,
    );
  }

  @override
  Future<int> pruneHistory({
    int maxAgeDays = 30,
    int maxRows = 500,
  }) async {
    return 0;
  }

  @override
  Future<void> clearSession(String sessionId) async {}

  @override
  Future<int> deleteMessagesFrom(
    String sessionId,
    String messageId,
  ) async {
    return 0;
  }
}
