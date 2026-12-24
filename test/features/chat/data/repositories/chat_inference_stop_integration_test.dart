import 'dart:async';
import 'dart:io';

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

Future<void> _turn() => Future<void>.delayed(Duration.zero);

Future<ChatLoaded> _waitLoaded(OrchestratorStateEngine engine) async {
  final state = engine.state;
  if (state is ChatLoaded) return state;
  return (await engine.stream.firstWhere((state) => state is ChatLoaded)
      .timeout(const Duration(seconds: 5))) as ChatLoaded;
}

void main() {
  setUpAll(() {
    registerFallbackValue(const InferenceRequest(
      sessionId: 'fallback', prompt: 'fallback',
    ));
  });

  for (final startedStreaming in [false, true]) {
    test('exact stop before or during stream (streaming=$startedStreaming) waits for cleanup',
        () async {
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
      await _turn();
      expect(entered, true);
      expect(store.rows.map((r) => r.role), ['user']);
      final pending = engine.state as ChatSending;
      final requestId = pending.requestId!;
      expect(pending.stopRequested, false);
      if (startedStreaming) expect(pending.messages.last.content, 'Partial');

      engine.add(StopChatInferenceEvent(sessionId: 'other', requestId: requestId));
      engine.add(const StopChatInferenceEvent(sessionId: 'test', requestId: 'stale'));
      await _turn();
      expect(stopCalls, 0);
      engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
      await _turn();
      expect(stopCalls, 1);
      expect((engine.state as ChatSending).stopRequested, true);
      expect((engine.state as ChatSending).runtimeMessage,
          OrchestratorStateEngine.stopRequestedNotice);
      expect((engine.state as ChatSending).messages.last.content, isNot(contains('LATE')));
      expect(store.rows.map((r) => r.role), ['user']);

      engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
      engine.add(event);
      engine.add(const RecoverFromStuckUiEvent(sessionId: 'test', runtimeMessage: 'UI recovered'));
      await _turn();
      expect(stopCalls, 1);
      expect(calls, 1);
      expect(engine.state, isA<ChatSending>());
      cleanup.complete();
      await _turn();
      final loaded = await _waitLoaded(engine);
      expect(loaded.runtimeMessage, OrchestratorStateEngine.responseStoppedNotice);
      expect(loaded.messages.map((r) => r.role), ['user']);
      expect(store.rows.map((r) => r.role), ['user']);

      engine.add(event);
      await _turn();
      expect(calls, 2);
      expect((await _waitLoaded(engine)).messages.last.content, 'Independent reply');
      expect(store.rows.map((r) => r.role), ['user', 'user', 'assistant']);
      expect(stopCalls, 1);
      await engine.close();
    });
  }

  test('unbound device action is not falsely cancelled', () async {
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
    await _turn();
    final requestId = (engine.state as ChatSending).requestId!;
    engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
    await _turn();
    expect((engine.state as ChatSending).stopRequested, false);
    expect((engine.state as ChatSending).runtimeMessage,
        OrchestratorStateEngine.stopUnavailableNotice);
    command.complete('Action completed');
    await _turn();
    expect((await _waitLoaded(engine)).messages.last.content, 'Action completed');
    verifyNever(() => runtime.stream(any()));
    await engine.close();
  });

  for (final scenario in ['explicit-stop', 'no-stop', 'different-error', 'remote-error']) {
    test('loopback transport cancellation contract ($scenario)', () async {
      final store = _Store();
      final memory = _Memory();
      final runtime = _Runtime();
      final executor = _Executor();
      _stubMemory(memory);
      final emitError = Completer<void>();
      final cleanup = Completer<void>();
      final cleanupEntered = Completer<void>();
      final socket = SocketException(
        scenario == 'different-error' ? 'Connection refused' :
            'Connection attempt cancelled',
        address: scenario == 'remote-error'
            ? InternetAddress('192.0.2.1') : InternetAddress.loopbackIPv4,
        port: 43210,
      );
      when(() => runtime.stream(any())).thenAnswer((invocation) async* {
        final request = invocation.positionalArguments.single as InferenceRequest;
        final token = request.callerCancellationToken!;
        void cancelListener() => emitError.complete();
        token.onCancel(cancelListener);
        try {
          await emitError.future;
          yield* Stream<InferenceResponse>.error(socket);
          cleanupEntered.complete();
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
      engine.add(const SendMessageEvent(sessionId: 'test', userPrompt: 'Hello'));
      await _turn();
      final requestId = (engine.state as ChatSending).requestId!;
      if (scenario == 'no-stop') {
        emitError.complete();
      } else {
        engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
      }
      await _turn();
      if (scenario == 'explicit-stop') {
        await cleanupEntered.future.timeout(const Duration(seconds: 5));
        expect(engine.state, isA<ChatSending>());
        expect((engine.state as ChatSending).runtimeMessage,
            OrchestratorStateEngine.stopRequestedNotice);
      }
      cleanup.complete();
      final loaded = await _waitLoaded(engine);
      if (scenario == 'explicit-stop') {
        expect(loaded.runtimeMessage, OrchestratorStateEngine.responseStoppedNotice);
      } else {
        expect(loaded.runtimeMessage, contains(socket.message));
        expect(loaded.runtimeMessage, isNot(OrchestratorStateEngine.responseStoppedNotice));
      }
      expect(store.rows.map((r) => r.role), ['user']);
      await engine.close();
    });
  }

  test('expected synchronous stop transport exception requires typed terminal and cleanup', () async {
    final store = _Store();
    final memory = _Memory();
    final runtime = _Runtime();
    final executor = _Executor();
    _stubMemory(memory);
    final cancelled = Completer<void>();
    final cleanup = Completer<void>();
    when(() => runtime.stream(any())).thenAnswer((invocation) async* {
      final request = invocation.positionalArguments.single as InferenceRequest;
      final token = request.callerCancellationToken!;
      void cancelListener() {
        cancelled.complete();
        throw SocketException('Connection attempt cancelled',
            address: InternetAddress.loopbackIPv4, port: 43210);
      }
      token.onCancel(cancelListener);
      try {
        await cancelled.future;
        yield InferenceResponse.error('Inference cancelled.',
            state: InferenceTerminalState.cancelled);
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
    engine.add(const SendMessageEvent(sessionId: 'test', userPrompt: 'Hello'));
    await _turn();
    final requestId = (engine.state as ChatSending).requestId!;
    engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
    await _turn();
    expect(engine.state, isA<ChatSending>());
    cleanup.complete();
    final loaded = await _waitLoaded(engine);
    expect(loaded.runtimeMessage, OrchestratorStateEngine.responseStoppedNotice);
    expect(store.rows.map((r) => r.role), ['user']);
    await engine.close();
  });

  test('unexpected terminal failure after Stop remains an error', () async {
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
    await _turn();
    final requestId = (engine.state as ChatSending).requestId!;
    engine.add(StopChatInferenceEvent(sessionId: 'test', requestId: requestId));
    await _turn();
    final failed = await _waitLoaded(engine);
    expect(failed.runtimeMessage, contains('Synthetic cleanup failure'));
    expect(failed.runtimeMessage, isNot(OrchestratorStateEngine.responseStoppedNotice));
    expect(store.rows.map((r) => r.role), ['user']);
    await engine.close();
  });
}
