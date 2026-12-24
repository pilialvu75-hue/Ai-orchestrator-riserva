import 'dart:async';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/tools/tool.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/features/chat/data/repositories/cloud_web_enriching_chat_repository.dart';
import 'package:ai_orchestrator/features/chat/domain/repositories/chat_repository.dart';

void main() {
  group('CloudWebEnrichingChatRepository', () {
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
  int sendCalls = 0;
  String? lastSystemPrompt;

  @override
  Future<List<ChatMessage>> getMessages(String sessionId) async {
    return const <ChatMessage>[];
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
