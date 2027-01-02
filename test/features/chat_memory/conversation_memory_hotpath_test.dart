import 'dart:async';
import 'dart:convert';

import 'package:ai_orchestrator/core/diagnostics/public_log_projection.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';

import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_conversation_recall.dart';
import 'package:ai_orchestrator/features/chat_memory/conversation_memory_service.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/memory_window_config.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/token_estimator.dart';
import 'package:ai_orchestrator/features/chat_memory/memory_window_manager.dart';
import 'package:ai_orchestrator/features/chat_memory/rolling_context_builder.dart';
import 'package:ai_orchestrator/features/semantic_index/semantic_workspace_index.dart';
import 'package:ai_orchestrator/features/semantic_index/workspace_embedding_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailIfQueriedSemanticIndex extends SemanticWorkspaceIndex {
  _FailIfQueriedSemanticIndex()
      : super(databaseHelper: DatabaseHelper.instance);

  @override
  Future<List<SemanticChunkMatch>> search({
    required List<double> queryVector,
    String? workspaceId,
    int topK = 6,
  }) {
    throw StateError('semantic recall must not run on the response hot path');
  }
}

class _FailIfQueriedEmbeddingService extends WorkspaceEmbeddingService {
  const _FailIfQueriedEmbeddingService();

  @override
  Future<List<double>> embedTextAsync(String text) {
    throw StateError('query embedding must not run on the response hot path');
  }
}

class _BlockingEmbeddingService extends WorkspaceEmbeddingService {
  _BlockingEmbeddingService();

  final Completer<List<double>> blocker = Completer<List<double>>();
  int calls = 0;

  @override
  Future<List<double>> embedTextAsync(String text) {
    calls++;
    return blocker.future;
  }
}

class _RecordingSemanticIndex extends SemanticWorkspaceIndex {
  _RecordingSemanticIndex() : super(databaseHelper: DatabaseHelper.instance);

  int upsertCalls = 0;
  int clearCalls = 0;

  @override
  Future<void> upsertChunk({
    required String workspaceId,
    required String documentPath,
    String? documentTitle,
    required int chunkIndex,
    required String chunkText,
    required List<double> vector,
  }) async {
    upsertCalls++;
  }

  @override
  Future<void> clearWorkspace(String workspaceId) async {
    clearCalls++;
  }
}

ConversationMemoryService _createService({
  required SemanticWorkspaceIndex semanticIndex,
  required WorkspaceEmbeddingService embeddingService,
  MemoryWindowConfig? config,
}) {
  return ConversationMemoryService(
    rollingContextBuilder: RollingContextBuilder(
      windowManager: MemoryWindowManager(
        tokenEstimator: const CharacterLengthEstimator(),
        configProvider: () =>
            config ?? MemoryWindowConfig.standard(isWeb: false),
      ),
    ),
    semanticWorkspaceIndex: semanticIndex,
    embeddingService: embeddingService,
  );
}

List<ChatMessage> _completeExchanges(String sessionId, int count) {
  return List<ChatMessage>.generate(count * 2, (index) {
    final exchange = (index ~/ 2) + 1;
    final user = index.isEven;
    return ChatMessage(
      id: '${user ? 'u' : 'a'}$exchange',
      sessionId: sessionId,
      role: user ? 'user' : 'assistant',
      content: user ? 'question-$exchange' : 'answer-$exchange',
      timestamp: index + 1,
    );
  });
}

void main() {
  test('actual rebuilt memory receipt reports admitted recall without content', () async {
    final service = _createService(
      semanticIndex: _FailIfQueriedSemanticIndex(),
      embeddingService: const _FailIfQueriedEmbeddingService(),
    );
    RuntimeEventLog.instance.clear();
    const id = 'private-session-fixture';
    final messages = _completeExchanges(id, 15);
    final context = await service.buildContext(
      sessionId: id, messages: messages, userPrompt: 'Come avevamo deciso?');
    expect(context, hasLength(24));
    final entries = RuntimeEventLog.instance.entries
        .where((entry) => entry.tag == 'CONTEXT_REBUILD');
    expect(entries, hasLength(1));
    final raw = entries.single.toString();
    expect(raw, isNot(contains(id)));
    expect(raw, isNot(contains('question-')));
    final row = jsonDecode(publicLogProjection(raw)!);
    expect(row['history_turns'], 30);
    expect(row['selected_turns'], 24);
    expect(row['trimmed_recent_turns'], 10);
    expect(row['recall_candidate_turns'], 4);
    expect(row['recall_selected_turns'], 4);
    expect(row['recall_requested'], true);
    final ordinary = await service.buildContext(
      sessionId: id, messages: messages, userPrompt: 'Spiegami la fotosintesi.');
    expect(ordinary, hasLength(30));
    final ordinaryRow = jsonDecode(publicLogProjection(RuntimeEventLog.instance.entries
        .lastWhere((entry) => entry.tag == 'CONTEXT_REBUILD').toString())!);
    expect(ordinaryRow['selected_turns'], 30);
    expect(ordinaryRow['trimmed_recent_turns'], 0);
    expect(ordinaryRow['recall_selected_turns'], 0);
    final compactService = _createService(
      semanticIndex: _FailIfQueriedSemanticIndex(),
      embeddingService: const _FailIfQueriedEmbeddingService(),
      config: MemoryWindowConfig.custom(maxContextLines: 16, maxTotalSize: 1024),
    );
    final compact = await compactService.buildContext(
      sessionId: id, messages: messages, userPrompt: 'Spiegami la fotosintesi.');
    expect(compact, hasLength(16));
    final compactRow = jsonDecode(publicLogProjection(RuntimeEventLog.instance.entries
        .lastWhere((entry) => entry.tag == 'CONTEXT_REBUILD').toString())!);
    expect(compactRow['history_turns'], 30);
    expect(compactRow['selected_turns'], 16);
    expect(compactRow['trimmed_recent_turns'], 14);
    final empty = await service.buildContext(
        sessionId: 'other-fixture', messages: const [],
        userPrompt: 'Come avevamo deciso?');
    expect(empty, isEmpty);
    final emptyRow = jsonDecode(publicLogProjection(RuntimeEventLog.instance.entries
        .lastWhere((entry) => entry.tag == 'CONTEXT_REBUILD').toString())!);
    expect(emptyRow['history_turns'], 0);
    expect(emptyRow['selected_turns'], 0);
    expect(emptyRow['recall_intent'], true);
    expect(emptyRow['recall_requested'], false);
  });

  test('reloaded same-session history reaches LOCAL recall without embeddings',
      () async {
    final service = _createService(
      semanticIndex: _FailIfQueriedSemanticIndex(),
      embeddingService: const _FailIfQueriedEmbeddingService(),
    );
    const messages = <ChatMessage>[
      ChatMessage(id: 'etienne-user', sessionId: 'etienne-session',
          role: 'user', content: 'Per questa prova, il mio amico si chiama Étienne.',
          timestamp: 1),
      ChatMessage(id: 'etienne-answer', sessionId: 'etienne-session',
          role: 'assistant', content: 'Capito. Il tuo amico si chiama Étienne.',
          timestamp: 2),
      ChatMessage(id: 'etienne-french', sessionId: 'etienne-session',
          role: 'user', content: "Comment s'appelle mon ami ?",
          timestamp: 3),
      ChatMessage(id: 'etienne-french-answer', sessionId: 'etienne-session',
          role: 'assistant', content: "Ton ami s'appelle Étienne.",
          timestamp: 4),
    ];
    const question = 'Ti ricordi come si chiama il mio amico?';
    // Simulate reopening the session: there is no in-memory chat history.
    // The source of truth is the stored chronological message list.
    final context = await service.buildContext(
      sessionId: 'etienne-session', messages: messages, userPrompt: question);
    expect(AssistantConversationRecall.answer(question, context),
        'Il tuo amico si chiama Étienne.');
    expect(context.first.content, contains('Étienne'));
    // The same question against a distinct empty session must not leak.
    final otherContext = await service.buildContext(
      sessionId: 'mika-session', messages: const <ChatMessage>[],
      userPrompt: question);
    expect(AssistantConversationRecall.answer(question, otherContext), isNull);
  });

  test('#839 rebuilt same-session questions cannot replace an asserted name', () async {
    final service = _createService(
      semanticIndex: _FailIfQueriedSemanticIndex(),
      embeddingService: const _FailIfQueriedEmbeddingService(),
    );
    const sessionId = 'synthetic-recall';
    const question = 'Come mi chiamo?';
    const messages = <ChatMessage>[
      ChatMessage(id: 'u1', sessionId: sessionId, role: 'user',
          content: 'Mi chiamo Aurora.', timestamp: 1),
      ChatMessage(id: 'a1', sessionId: sessionId, role: 'assistant',
          content: 'Ciao Aurora.', timestamp: 2),
      ChatMessage(id: 'u2', sessionId: sessionId, role: 'user',
          content: 'Mi chiamo Bianca?', timestamp: 3),
      ChatMessage(id: 'a2', sessionId: sessionId, role: 'assistant',
          content: 'Forse Bianca.', timestamp: 4),
    ];
    final context = await service.buildContext(
      sessionId: sessionId, messages: messages, userPrompt: question);
    expect(context.map((turn) => turn.content), messages.map((message) => message.content));
    expect(AssistantConversationRecall.answer(question, context), 'Ti chiami Aurora.');
    final questionOnly = await service.buildContext(
      sessionId: sessionId, messages: messages.sublist(2), userPrompt: question);
    expect(AssistantConversationRecall.answer(question, questionOnly), isNull);
  });

  test('buildContext keeps semantic recall off the response hot path', () async {
    final service = _createService(
      semanticIndex: _FailIfQueriedSemanticIndex(),
      embeddingService: const _FailIfQueriedEmbeddingService(),
    );

    final context = await service.buildContext(
      sessionId: 'assistant-hotpath',
      messages: const <ChatMessage>[
        ChatMessage(
          id: 'u1',
          sessionId: 'assistant-hotpath',
          role: 'user',
          content: 'prima domanda',
          timestamp: 1,
        ),
        ChatMessage(
          id: 'a1',
          sessionId: 'assistant-hotpath',
          role: 'assistant',
          content: 'prima risposta',
          timestamp: 2,
        ),
      ],
      userPrompt: 'continua',
    );

    expect(
      context,
      const <ChatTurn>[
        ChatTurn(role: ChatRole.user, content: 'prima domanda'),
        ChatTurn(role: ChatRole.assistant, content: 'prima risposta'),
      ],
    );
  });

  test(
      'contextual reference recalls at most two older exchanges in chronology '
      'without semantic search', () async {
    const sessionId = 'assistant-chronological';
    final service = _createService(
      semanticIndex: _FailIfQueriedSemanticIndex(),
      embeddingService: const _FailIfQueriedEmbeddingService(),
    );

    final context = await service.buildContext(
      sessionId: sessionId,
      messages: _completeExchanges(sessionId, 15),
      userPrompt: 'Come avevamo deciso?',
    );

    expect(context, hasLength(24));
    expect(
      context.take(4),
      const <ChatTurn>[
        ChatTurn(role: ChatRole.user, content: 'question-2'),
        ChatTurn(role: ChatRole.assistant, content: 'answer-2'),
        ChatTurn(role: ChatRole.user, content: 'question-3'),
        ChatTurn(role: ChatRole.assistant, content: 'answer-3'),
      ],
    );
    expect(context[4], const ChatTurn(role: ChatRole.user, content: 'question-6'));
    expect(
      context.last,
      const ChatTurn(role: ChatRole.assistant, content: 'answer-15'),
    );
  });

  test('ordinary chat preserves runtime-owned history and performs no recall',
      () async {
    const sessionId = 'assistant-recent-only';
    final service = _createService(
      semanticIndex: _FailIfQueriedSemanticIndex(),
      embeddingService: const _FailIfQueriedEmbeddingService(),
    );

    final context = await service.buildContext(
      sessionId: sessionId,
      messages: _completeExchanges(sessionId, 15),
      userPrompt: 'Spiegami la fotosintesi.',
    );

    expect(context, hasLength(30));
    expect(
      context.first,
      const ChatTurn(role: ChatRole.user, content: 'question-1'),
    );
    expect(
      context.last,
      const ChatTurn(role: ChatRole.assistant, content: 'answer-15'),
    );
  });

  test('storeMessageEmbedding returns after queueing instead of awaiting work',
      () async {
    final embedding = _BlockingEmbeddingService();
    final index = _RecordingSemanticIndex();
    final service = _createService(
      semanticIndex: index,
      embeddingService: embedding,
    );

    await service
        .storeMessageEmbedding(
          sessionId: 'assistant-hotpath',
          messageId: 'u1',
          role: 'user',
          content: 'messaggio da indicizzare',
          timestamp: 1,
        )
        .timeout(const Duration(milliseconds: 100));

    await pumpEventQueue();
    expect(embedding.calls, 1);
    expect(index.upsertCalls, 0);

    embedding.blocker.complete(const <double>[1, 0, 0]);
    await pumpEventQueue();

    expect(index.upsertCalls, 1);
  });

  test('clear invalidates an embedding still in flight before index mutation',
      () async {
    final embedding = _BlockingEmbeddingService();
    final index = _RecordingSemanticIndex();
    final service = _createService(
      semanticIndex: index,
      embeddingService: embedding,
    );

    await service.storeMessageEmbedding(
      sessionId: 'assistant-clear',
      messageId: 'u1',
      role: 'user',
      content: 'dato da cancellare',
      timestamp: 1,
    );
    await pumpEventQueue();
    expect(embedding.calls, 1);

    final clearFuture = service.clearSessionMemory('assistant-clear');
    await pumpEventQueue();

    expect(index.clearCalls, 0);
    expect(index.upsertCalls, 0);

    embedding.blocker.complete(const <double>[1, 0, 0]);
    await clearFuture;

    expect(index.upsertCalls, 0);
    expect(index.clearCalls, 1);
  });

  test('session purge invalidates a pending embedding and blocks future writes',
      () async {
    final embedding = _BlockingEmbeddingService();
    final index = _RecordingSemanticIndex();
    final service = _createService(
      semanticIndex: index,
      embeddingService: embedding,
    );

    await service.storeMessageEmbedding(
      sessionId: 'assistant-purge',
      messageId: 'old',
      role: 'user',
      content: 'informazione da eliminare',
      timestamp: 1,
    );
    await pumpEventQueue();
    expect(embedding.calls, 1);

    var transactionCompleted = false;
    final purge = service.runWithSessionPurgeBarrier(
      'assistant-purge',
      () async {
        transactionCompleted = true;
        return 1;
      },
    );
    await pumpEventQueue();
    expect(transactionCompleted, isFalse);
    expect(index.upsertCalls, 0);

    // A fresh enqueue while deletion is pending must never enter the queue.
    await service.storeMessageEmbedding(
      sessionId: 'assistant-purge',
      messageId: 'during',
      role: 'user',
      content: 'nessun nuovo indice',
      timestamp: 2,
    );
    expect(embedding.calls, 1);

    embedding.blocker.complete(const <double>[1, 0, 0]);
    expect(await purge, 1);
    await pumpEventQueue();
    expect(index.upsertCalls, 0);

    // The successfully deleted session is tombstoned in this running service.
    await service.storeMessageEmbedding(
      sessionId: 'assistant-purge',
      messageId: 'after',
      role: 'assistant',
      content: 'non resuscitare',
      timestamp: 3,
    );
    await pumpEventQueue();
    expect(index.upsertCalls, 0);
    expect(embedding.calls, 1);
    await expectLater(
      service.runWithSessionPurgeBarrier('assistant-purge', () async => 1),
      throwsStateError,
    );

    // Unrelated sessions are not blocked by this per-session barrier.
    await service.storeMessageEmbedding(
      sessionId: 'other-session',
      messageId: 'kept',
      role: 'user',
      content: 'dato da conservare',
      timestamp: 4,
    );
    await pumpEventQueue();
    expect(index.upsertCalls, 1);
  });

  test('failed purge does not tombstone an existing session', () async {
    final embedding = _BlockingEmbeddingService();
    embedding.blocker.complete(const <double>[0, 1]);
    final index = _RecordingSemanticIndex();
    final service = _createService(
      semanticIndex: index,
      embeddingService: embedding,
    );

    await expectLater(
      service.runWithSessionPurgeBarrier<int>(
        'still-here',
        () async => throw StateError('SQLite transaction refused'),
      ),
      throwsStateError,
    );
    await service.storeMessageEmbedding(
      sessionId: 'still-here',
      messageId: 'valid',
      role: 'user',
      content: 'ricordo dopo purge rifiutata',
      timestamp: 5,
    );
    await pumpEventQueue();
    expect(index.upsertCalls, 1);
  });

}
