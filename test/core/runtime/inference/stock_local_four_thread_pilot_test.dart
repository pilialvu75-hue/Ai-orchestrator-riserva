import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/core/runtime/inference/stock_local_chat_origin.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/live_resident_session_scope.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_runtime_source_evidence.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_search_policy.dart';

void main() {
  const session = 'chat-a', model = 'qwen3_4b', path = '/model.gguf';
  const geometry = {'gpu_layers': 5, 'context': 1536, 'batch': 64, 'micro_batch': 16};
  const threads = {'threads': 6, 'batch_threads': 6};
  InferenceRequest request({String? systemPrompt}) => InferenceRequest(
      sessionId: session, prompt: 'Question', systemPrompt: systemPrompt,
      routeDirective: InferenceRouteDirective.localOnly, stockLocalWarmPrefix: true,
      stockLocalWarmPrefixRevision: StockLocalChatOrigin.historyRevision,
      modelId: model, modelPath: path);

  setUp(() { StockLocalChatOrigin.disarmFourThread(); });
  tearDown(() { StockLocalChatOrigin.disarmFourThread(); });

  test('real provenance zone, async worker scheduling, and geometry are one-use', () async {
    StockLocalChatOrigin.armFourThread(session, model, path);
    expect(StockLocalChatOrigin.takeFourThread(session), isNull);
    var notices = 0;
    await StockLocalChatOrigin.run(eligible: true, sessionId: session,
        prompt: 'Question', systemPrompt: null,
        capturedFourThreadArm: StockLocalChatOrigin.captureFourThreadForSend(),
        onFourThreadArmDiscarded: () => notices++,
        action: () async {
          expect(StockLocalChatOrigin.takeFourThread(session), isNull);
          expect(StockLocalChatOrigin.claim(session, 'Question', null), isTrue);
          // Serial provider starts via a Future continuation in the call Zone.
          await Future<void>.delayed(Duration.zero);
          expect(StockLocalChatOrigin.takeFourThread('voice_loop_x'), isNull);
          final arm = StockLocalChatOrigin.takeFourThread(session)!;
          expect(arm.matchesRequest(request(), model, path,
              StockLocalChatOrigin.historyRevision), isTrue);
          expect(StockLocalFourThreadArm.matchesGeometry(geometry, threads), isTrue);
          expect(StockLocalChatOrigin.takeFourThread(session), isNull);
        });
    expect(notices, 0);
    expect(StockLocalChatOrigin.takeFourThread(session), isNull);
    await StockLocalChatOrigin.run(eligible: true, sessionId: session,
        prompt: 'Question', systemPrompt: null, action: () async {
          expect(StockLocalChatOrigin.claim(session, 'Question', null), isTrue);
          expect(StockLocalChatOrigin.takeFourThread(session), isNull);
        });
  });

  test('nonstock, other chat, no runtime claim and expired arms are discarded visibly', () async {
    var notices = 0;
    Future<void> run(bool eligible, String id) => StockLocalChatOrigin.run(
      eligible: eligible, sessionId: id, prompt: 'Question', systemPrompt: null,
      capturedFourThreadArm: StockLocalChatOrigin.captureFourThreadForSend(),
      onFourThreadArmDiscarded: () => notices++,
      action: () async {
        expect(StockLocalChatOrigin.takeFourThread(id), isNull);
      });
    StockLocalChatOrigin.armFourThread(session, model, path);
    await run(false, session);
    StockLocalChatOrigin.armFourThread(session, model, path);
    await run(true, 'another-chat');
    StockLocalChatOrigin.armFourThread(session, model, path);
    await run(true, session);
    StockLocalChatOrigin.armFourThread(session, model, path,
        elapsed: () => const Duration(minutes: 2));
    await run(true, session);
    expect(notices, 4);
    await run(true, session);
    expect(notices, 4);
  });

  test('captured object cannot be attached to a second Zone', () async {
    StockLocalChatOrigin.armFourThread(session, model, path);
    final captured = StockLocalChatOrigin.captureFourThreadForSend();
    var notices = 0;
    for (var attempt = 0; attempt < 2; attempt++) {
      await StockLocalChatOrigin.run(eligible: true, sessionId: session,
          prompt: 'Question', systemPrompt: null,
          capturedFourThreadArm: captured,
          onFourThreadArmDiscarded: () => notices++,
          action: () async {
            expect(StockLocalChatOrigin.claim(session, 'Question', null), isTrue);
            expect(StockLocalChatOrigin.takeFourThread(session), attempt == 0 ? isNotNull : isNull);
          });
    }
    expect(notices, 1);
  });

  test('history changes and explicit disarm revoke pending arm', () async {
    StockLocalChatOrigin.armFourThread(session, model, path);
    StockLocalChatOrigin.invalidateHistory();
    expect(StockLocalChatOrigin.disarmFourThread(), isFalse);
    StockLocalChatOrigin.armFourThread(session, model, path);
    expect(StockLocalChatOrigin.disarmFourThread(), isTrue);
    expect(StockLocalChatOrigin.disarmFourThread(), isFalse);
    StockLocalChatOrigin.armFourThread(session, model, path);
    final captured = StockLocalChatOrigin.captureFourThreadForSend()!;
    StockLocalChatOrigin.disarmFourThread();
    expect(captured.matchesRequest(request(), model, path, StockLocalChatOrigin.historyRevision), isFalse);
    await StockLocalChatOrigin.run(eligible: true, sessionId: session,
        prompt: 'Question', systemPrompt: null, action: () async {
          expect(StockLocalChatOrigin.claim(session, 'Question', null), isTrue);
          expect(StockLocalChatOrigin.takeFourThread(session), isNull);
        });
  });

  test('expired after send but before native start refuses, wrong model/path and revision refuse', () {
    var elapsed = Duration.zero;
    final arm = StockLocalFourThreadArm(session, model, path, elapsed: () => elapsed);
    final req = request();
    final rev = StockLocalChatOrigin.historyRevision;
    expect(arm.matchesRequest(req, model, path, rev), isTrue);
    expect(arm.matchesRequest(req, model, '/other', rev), isFalse);
    expect(arm.matchesRequest(req, 'qwen3_1_7b', path, rev), isFalse);
    expect(arm.matchesRequest(req, model, path, rev + 1), isFalse);
    elapsed = const Duration(minutes: 2);
    expect(arm.matchesRequest(req, model, path, rev), isFalse);
  });

  test('shared web-evidence policy rejects all markers in system prompt and other nonstock scopes', () {
    final arm = StockLocalFourThreadArm(session, model, path);
    final rev = StockLocalChatOrigin.historyRevision;
    final req = request();
    for (final marker in ['[INTERNET SEARCH RESULTS]', '[Web Search Results]',
        '[WEB SEARCH UNAVAILABLE]', 'Web search results:\nexample']) {
      expect(AssistantWebSearchPolicy.hasInjectedContext(prompt: 'Question', systemPrompt: marker), isTrue);
      expect(arm.matchesRequest(request(systemPrompt: marker), model, path, rev), isFalse);
    }
    expect(AssistantWebSearchPolicy.hasInjectedContext(prompt: '[WEB SEARCH RESULTS] quoted', systemPrompt: null), isFalse);
    expect(arm.matchesRequest(req.copyWith(routeDirective: InferenceRouteDirective.cloudOnly), model, path, rev), isFalse);
    expect(arm.matchesRequest(req.copyWith(routeDirective: InferenceRouteDirective.runtimeDefault), model, path, rev), isFalse);
    expect(arm.matchesRequest(req.copyWith(trustedDocumentWebQuery: 'doc'), model, path, rev), isFalse);
    expect(arm.matchesRequest(req.copyWith(trustedCloudSourceEvidence: HybridCloudRuntimeSourceEvidence(
        sessionId: session, originalQuestion: 'Question', baseSystemPrompt: '',
        originalHistory: const [])), model, path, rev), isFalse);
    expect(arm.matchesRequest(req.copyWith(projectId: 'project'), model, path, rev), isFalse);
    expect(arm.matchesRequest(req.copyWith(taskId: 'task'), model, path, rev), isFalse);
    expect(arm.matchesRequest(req.copyWith(preserveMaxTokens: true), model, path, rev), isFalse);
    expect(arm.matchesRequest(req.copyWith(preserveTemperature: true), model, path, rev), isFalse);
    expect(arm.matchesRequest(InferenceRequest(sessionId: session, prompt: 'Live',
        routeDirective: InferenceRouteDirective.localOnly), model, path, rev), isFalse);
    final live = LiveResidentSessionScope.forChat(session);
    expect(arm.matchesRequest(InferenceRequest(sessionId: session, prompt: 'Live',
        routeDirective: InferenceRouteDirective.localOnly, stockLocalWarmPrefix: true,
        stockLocalWarmPrefixRevision: rev, liveResidentSessionKey: live.keyForModel(model, path)),
        model, path, rev), isFalse);
    live.close();
  });

  test('only admitted ordinary 5-layer geometry and base 6/6 is allowed', () {
    expect(StockLocalFourThreadArm.matchesGeometry(geometry, threads), isTrue);
    for (final mismatch in {'gpu_layers': 6, 'context': 2048, 'batch': 128, 'micro_batch': 32}.entries) {
      expect(StockLocalFourThreadArm.matchesGeometry({...geometry, mismatch.key: mismatch.value}, threads), isFalse);
    }
    expect(StockLocalFourThreadArm.matchesGeometry(geometry, {'threads': 4, 'batch_threads': 4}), isFalse);
    expect(StockLocalFourThreadArm.matchesGeometry(geometry, {}), isFalse);
  });
}
