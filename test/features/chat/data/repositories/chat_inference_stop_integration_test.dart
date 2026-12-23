import 'dart:async';

import 'package:ai_orchestrator/core/orchestrator/execution_engine.dart';
import 'package:ai_orchestrator/core/orchestrator/intent_analyzer.dart';
import 'package:ai_orchestrator/core/orchestrator/orchestrator.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_event.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_state.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/orchestrator_state_engine.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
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
  Future<void> insertMessage(ChatMessageModel message) async => rows.add(message);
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

final class _Memory extends Mock implements ConversationMemoryService {}
final class _Runtime extends Mock implements InferenceService {}
final class _Executor extends Mock implements ExecutionEngine {}

void _stubMemory(_Memory memory) {
  when(() => memory.buildContext(
    sessionId: any(named: 'sessionId'),
    messages: any(named: 'messages'),
    userPrompt: any(named: 'userPrompt'),
    systemPrompt: any(named: 'systemPrompt'),
    excludedMessageId: any(named: 'excludedMessageId'),
  )).thenAnswer((_) async => <ChatTurn>[]);
  when(() => memory.storeMessageEmbedding(
    sessionId: any(named: 'sessionId'),
    messageId: any(named: 'messageId'),
    role: any(named: 'role'),
    content: any(named: 'content'),
    timestamp: any(named: 'timestamp'),
  )).thenAnswer((_) async {});
}

void main() {
  setUpAll(() {
    registerFallbackValue(const InferenceRequest(
      sessionId: 'fallback', prompt: 'fallback',
    ));
  });

  for (final startedStreaming in [false, true]) {
    testWidgets('exact stop before or during stream (streaming=$startedStreaming) waits for cleanup',
        (tester) async {
      final store = _Store();
      final memory = _Memory();
      final runtime = _Runtime();
      final executor = _Executor();
      _stubMemory(memory);
      final cancelled = Completer<void>();
      final cleanup = Completer<void>();
      var calls = 0;
      var stopCalls = 0;
      var entered = false;
      when(() => runtime.stream(any())).thenAnswer((invocation) async* {
        calls++;
        final request = invocation.positionalArguments.single as InferenceRequest;
        final token = request.callerCancellationToken!;
        expect(request.sessionId, 'test');
        expect(token.isCancelled, false);
        if (calls > 1) {
          yield InferenceResponse.finalChunk(text: 'Independent reply', tokensGenerated: 2);
          return;
        }
        void cancelListener() {
          stopCalls++;
          cancelled.complete();
        }
        token.onCancel(cancelListener);
        entered = true;
        try {
          if (startedStreaming) yield InferenceResponse.token(text: 'Partial');
          await cancelled.future;
          // Even a broken transport's late tokens/success must never become
          // an answer or reopen the send gate before its cleanup has ended.
          yield InferenceResponse.token(text: 'LATE_TOKEN');
          yield InferenceResponse.finalChunk(text: 'LATE_SUCCESS', tokensGenerated: 2);
          await cleanup.future;
        } finally {
          token.removeOnCancel(cancelListener);
        }
      });
      final orchestrator = Orchestrator(intentAnalyzer: const IntentAnalyzer(),
          executor: executor, inferenceService: runtime);
      final repo = ChatRepositoryImpl(localDataSource: store,
          conversationMemoryService: memory, orchestrator: orchestrator);
      final engine = OrchestratorStateEngine(chatRepository: repo);
      const event = SendMessageEvent(sessionId: 'test', userPrompt: 'Hello');
      engine.add(event);
      await tester.pump();
      expect(entered, true);
      expect(store.rows.map((r) => r.role), ['user']);
      final pending = engine.state as ChatSending;
      final requestId = pending.requestId!;
      expect(pending.stopRequested, false);
      if (startedStreaming) expect(pending.messages.last.content, 'Partial');

      engine.add(StopChatInferenceEvent(sessionId: 'other', requestId: requestId));
      engine.add(const StopChatInferenceEvent(sessionId: 'test', requestId: 'stale'));
      await tester.pump();
      expect(stopCalls, 0);
      engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
      await tester.pump();
      expect(stopCalls, 1);
      expect((engine.state as ChatSending).stopRequested, true);
      expect((engine.state as ChatSending).runtimeMessage,
          OrchestratorStateEngine.stopRequestedNotice);
      expect((engine.state as ChatSending).messages.last.content, isNot(contains('LATE')));
      expect(store.rows.map((r) => r.role), ['user']);

      engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
      engine.add(event);
      engine.add(const RecoverFromStuckUiEvent(sessionId: 'test', runtimeMessage: 'UI recovered'));
      await tester.pump();
      expect(stopCalls, 1);
      expect(calls, 1);
      expect(engine.state, isA<ChatSending>());
      cleanup.complete();
      await tester.pump();
      final loaded = engine.state as ChatLoaded;
      expect(loaded.runtimeMessage, OrchestratorStateEngine.responseStoppedNotice);
      expect(loaded.messages.map((r) => r.role), ['user']);
      expect(store.rows.map((r) => r.role), ['user']);

      engine.add(event);
      await tester.pump();
      expect(calls, 2);
      expect((engine.state as ChatLoaded).messages.last.content, 'Independent reply');
      expect(store.rows.map((r) => r.role), ['user', 'user', 'assistant']);
      expect(stopCalls, 1);
      await tester.runAsync(engine.close);
    });
  }

  testWidgets('unbound device action is not falsely cancelled', (tester) async {
    final store = _Store();
    final memory = _Memory();
    final runtime = _Runtime();
    final executor = _Executor();
    _stubMemory(memory);
    final command = Completer<String>();
    when(() => executor.execute(any())).thenAnswer((_) => command.future);
    final orchestrator = Orchestrator(intentAnalyzer: const IntentAnalyzer(),
        executor: executor, inferenceService: runtime);
    final repo = ChatRepositoryImpl(localDataSource: store,
        conversationMemoryService: memory, orchestrator: orchestrator);
    final engine = OrchestratorStateEngine(chatRepository: repo);
    engine.add(const SendMessageEvent(sessionId: 'test', userPrompt: 'Apri prova'));
    await tester.pump();
    final requestId = (engine.state as ChatSending).requestId!;
    engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
    await tester.pump();
    expect((engine.state as ChatSending).stopRequested, false);
    expect((engine.state as ChatSending).runtimeMessage,
        OrchestratorStateEngine.stopUnavailableNotice);
    command.complete('Action completed');
    await tester.pump();
    expect((engine.state as ChatLoaded).messages.last.content, 'Action completed');
    verifyNever(() => runtime.stream(any()));
    await tester.runAsync(engine.close);
  });

  testWidgets('unexpected terminal failure after Stop remains an error', (tester) async {
    final store = _Store();
    final memory = _Memory();
    final runtime = _Runtime();
    final executor = _Executor();
    _stubMemory(memory);
    final cancelled = Completer<void>();
    when(() => runtime.stream(any())).thenAnswer((invocation) async* {
      final request = invocation.positionalArguments.single as InferenceRequest;
      final token = request.callerCancellationToken!;
      void cancelListener() => cancelled.complete();
      token.onCancel(cancelListener);
      try {
        await cancelled.future;
        yield InferenceResponse.error('Synthetic cleanup failure',
            state: InferenceTerminalState.failed);
      } finally {
        token.removeOnCancel(cancelListener);
      }
    });
    final orchestrator = Orchestrator(intentAnalyzer: const IntentAnalyzer(),
        executor: executor, inferenceService: runtime);
    final repo = ChatRepositoryImpl(localDataSource: store,
        conversationMemoryService: memory, orchestrator: orchestrator);
    final engine = OrchestratorStateEngine(chatRepository: repo);
    engine.add(const SendMessageEvent(sessionId: 'test', userPrompt: 'Hello'));
    await tester.pump();
    final requestId = (engine.state as ChatSending).requestId!;
    engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
    await tester.pump();
    final failed = engine.state as ChatLoaded;
    expect(failed.runtimeMessage, contains('Synthetic cleanup failure'));
    expect(failed.runtimeMessage, isNot(OrchestratorStateEngine.responseStoppedNotice));
    expect(store.rows.map((r) => r.role), ['user']);
    await tester.runAsync(engine.close);
  });
}
