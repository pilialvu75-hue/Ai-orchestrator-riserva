import 'dart:io';

import 'package:ai_orchestrator/core/ai/providers/local_ai_repository.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/live_resident_session_scope.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_loop_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('overlay key is opaque, isolated by open, model change and explicit interruption', () {
    final first = LiveResidentSessionScope.forChat('fixture-private-chat');
    final second = LiveResidentSessionScope.forChat('fixture-private-chat');
    final otherChat = LiveResidentSessionScope.forChat('another-private-chat');
    final a = first.keyForModel('model-a', '/fixture/a.gguf');
    expect(first.keyForModel('model-a', '/fixture/a.gguf'), same(a));
    expect(a.isValidFor('model-a', '/fixture/a.gguf'), isTrue);
    expect(a.isValidFor('model-b', '/fixture/a.gguf'), isFalse);
    expect(a.nativeSessionId, isNot(contains('fixture-private-chat')));
    final b = first.keyForModel('model-b', '/fixture/a.gguf');
    expect(b.nativeSessionId, isNot(a.nativeSessionId));
    expect(a.isValidFor('model-a', '/fixture/a.gguf'), isFalse);
    final c = first.keyForModel('model-b', '/fixture/b.gguf');
    expect(c.nativeSessionId, isNot(b.nativeSessionId));
    expect(first.keyForModel('model-a', '/fixture/a.gguf').nativeSessionId,
      isNot(a.nativeSessionId));
    expect(second.keyForModel('model-a', '/fixture/a.gguf').nativeSessionId,
      isNot(a.nativeSessionId));
    expect(otherChat.keyForModel('model-a', '/fixture/a.gguf').nativeSessionId,
      isNot(a.nativeSessionId));

    final renewed = first.renew();
    expect(() => first.keyForModel('model-a', '/fixture/a.gguf'), throwsStateError);
    final afterInterrupt = renewed.keyForModel('model-a', '/fixture/a.gguf');
    expect(afterInterrupt.nativeSessionId, isNot(a.nativeSessionId));
    expect(afterInterrupt.nativeSessionId, isNot(c.nativeSessionId));
    renewed.close();
    expect(afterInterrupt.isValidFor('model-a', '/fixture/a.gguf'), isFalse);
    renewed.close(); // Closing an overlay is idempotent.
    expect(() => renewed.keyForModel('model-a', '/fixture/a.gguf'), throwsStateError);
    second.close();
    otherChat.close();
  });

  test('normal request IDs and serialization are unchanged; session replacement drops Live key', () {
    final scope = LiveResidentSessionScope.forChat('fixture-chat');
    final key = scope.keyForModel('model', '/fixture/model.gguf');
    final request = InferenceRequest(
      sessionId: 'voice_loop_fixture', prompt: 'Question',
      liveResidentSessionKey: key, isOffline: true,
      modelId: 'model', modelPath: '/fixture/model.gguf',
    );
    expect(request.copyWith().liveResidentSessionKey, same(key));
    expect(request.copyWith(sessionId: 'other-chat').liveResidentSessionKey, isNull);
    expect(request.copyWith(modelId: 'other').liveResidentSessionKey, isNull);
    expect(request.copyWith(modelPath: '/fixture/other.gguf').liveResidentSessionKey, isNull);
    expect(request.copyWith(discardModelPath: true).liveResidentSessionKey, isNull);
    expect(request.copyWith(isOffline: false).liveResidentSessionKey, isNull);
    final inconsistent = InferenceRequest(sessionId: 'voice_loop_inconsistent',
      prompt: 'Question', liveResidentSessionKey: key,
      modelId: 'model', modelPath: '/fixture/model.gguf');
    expect(inconsistent.copyWith(isOffline: true).liveResidentSessionKey, isNull);
    expect(request.copyWith(routeDirective: InferenceRouteDirective.cloudOnly).liveResidentSessionKey, isNull);
    expect(request.copyWith(routeDirective: InferenceRouteDirective.localOnly).liveResidentSessionKey, isNull);
    expect(request.copyWith(modelId: 'model', modelPath: '/fixture/model.gguf',
      isOffline: true).liveResidentSessionKey, same(key));
    expect(request.sessionId, 'voice_loop_fixture');
    expect(request.toMessageList(), [{'role': 'user', 'content': 'Question'}]);
    scope.close();
    expect(request.copyWith().liveResidentSessionKey, isNull);
  });

  test('actual Live loop keeps per-turn IDs and shares only optional Windows process key', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final cli = _RecordingCli();
    final engine = _Voice();
    final loop = VoiceLoopManager(
      engine: engine, runtimeProvider: cli, localAiRepository: _Repository(),
    );
    final scope = LiveResidentSessionScope.forChat('fixture-chat');
    final errors = <String>[];
    addTearDown(() async { scope.close(); await loop.dispose(); });
    Future<void> turn(LiveResidentSessionScope? scope) => loop.startLiveSession(
      residentSessionScope: scope, modelPath: '/fixture/model.gguf', modelId: 'fixture-local',
      onError: errors.add,
    );
    await turn(scope);
    await turn(scope);
    await turn(null);
    expect(errors, isEmpty);
    expect(cli.requests, hasLength(3));
    final first = cli.requests[0], second = cli.requests[1], raw = cli.requests[2];
    expect(first.sessionId, startsWith('voice_loop_'));
    expect(second.sessionId, startsWith('voice_loop_'));
    expect(first.sessionId, isNot(second.sessionId));
    expect(first.liveResidentSessionKey, isNotNull);
    expect(first.liveResidentSessionKey, same(second.liveResidentSessionKey));
    expect(raw.liveResidentSessionKey, isNull);
    for (final request in cli.requests) {
      expect(request.isOffline, isTrue);
      expect(request.context, isEmpty);
      expect(request.modelId, 'fixture-local');
      expect(request.modelPath, '/fixture/model.gguf');
      expect(request.prompt, 'Domanda.');
    }
    expect(engine.spoken, ['Risposta.', 'Risposta.', 'Risposta.']);
  });

  test('resident uses optional key only for local Windows Live, not Chat, verification, Workshop or fallback', () async {
    final temp = await Directory.systemTemp.createTemp('live-resident-scope-fixture-');
    final model = File('${temp.path}${Platform.pathSeparator}model.gguf');
    await model.writeAsBytes([71, 71, 85, 70]);
    final cli = _RecordingCli();
    final native = _RecordingResident();
    final resident = AssistantResidentLocalRuntimeProvider(
      delegate: cli, runtime: native, executable: () => 'fixture-server',
      isWindowsHost: () => true, isModernWindowsHost: () => false,
      windowsCpuOnly: () => true,
    );
    final otherNative = _RecordingResident();
    final nonWindows = AssistantResidentLocalRuntimeProvider(
      delegate: cli, runtime: otherNative, executable: () => 'fixture-server',
      isWindowsHost: () => false, isModernWindowsHost: () => false,
      windowsCpuOnly: () => true,
    );
    final fallback = AssistantResidentLocalRuntimeProvider(
      delegate: cli, executable: () => null,
      isWindowsHost: () => true,
    );
    final scope = LiveResidentSessionScope.forChat('fixture-chat');
    final otherScope = LiveResidentSessionScope.forChat('fixture-chat');
    try {
      final liveKey = scope.keyForModel('qwen2_5_3b_instruct', model.path);
      final newKey = otherScope.keyForModel('qwen2_5_3b_instruct', model.path);
      InferenceRequest request(String id, LiveResidentSessionKey? key, {
        bool offline = true,
        InferenceRouteDirective route = InferenceRouteDirective.runtimeDefault,
      }) =>
        InferenceRequest(sessionId: id, liveResidentSessionKey: key, isOffline: offline,
          routeDirective: route,
          prompt: 'Question', modelId: 'qwen2_5_3b_instruct', modelPath: model.path);
      Future<void> run(RuntimeInferenceProviderLike provider, InferenceRequest request) async {
        final responses = await provider(request).toList();
        expect(responses.last.terminalState, InferenceTerminalState.success);
      }
      TokenStream normal(InferenceRequest req) =>
        resident.streamInference(request: req, cancellationToken: CancellationToken());
      await run(normal, request('voice_loop_one', liveKey));
      await run(normal, request('voice_loop_two', liveKey));
      await run(normal, request('voice_loop_other_overlay', newKey));
      await run(normal, request('ordinary-chat', liveKey));
      await run(normal, request('voice_loop_not_offline', liveKey, offline: false));
      await run(normal, request('voice_loop_cloud_only', liveKey,
        route: InferenceRouteDirective.cloudOnly));
      await run(
        (req) => resident.streamVerificationInference(request: req, cancellationToken: CancellationToken()),
        request('voice_loop_verification', liveKey),
      );
      final workshop = WorkshopResidentLocalRuntimeProvider(resident: resident, role: 'engineer');
      await run(
        (req) => workshop.streamInference(request: req, cancellationToken: CancellationToken()),
        request('voice_loop_workshop', liveKey),
      );
      expect(native.sessions, [
        liveKey.nativeSessionId, liveKey.nativeSessionId, newKey.nativeSessionId,
        'ordinary-chat', 'voice_loop_not_offline', 'voice_loop_cloud_only',
        'voice_loop_verification',
        'workshop-native:engineer:voice_loop_workshop',
      ]);
      await run(
        (req) => nonWindows.streamInference(request: req, cancellationToken: CancellationToken()),
        request('voice_loop_other_platform', liveKey),
      );
      expect(otherNative.sessions, ['voice_loop_other_platform']);
      final raw = request('voice_loop_fallback', liveKey);
      await run(
        (req) => fallback.streamInference(request: req, cancellationToken: CancellationToken()),
        raw,
      );
      expect(cli.requests.single, same(raw));
      expect(cli.requests.single.sessionId, 'voice_loop_fallback');
      expect(cli.requests.single.modelPath, model.path);
      final beforeRevocation = List<String>.of(native.sessions);
      Future<void> expectRevoked(InferenceRequest req) async {
        final responses = await normal(req).toList();
        expect(responses.last.terminalState, InferenceTerminalState.cancelled);
        expect(native.sessions, beforeRevocation);
      }
      final retainedBeforeChange = request('voice_loop_retained_after_model_change', liveKey);
      scope.keyForModel('other-model', model.path);
      await expectRevoked(retainedBeforeChange);
      final active = scope.keyForModel('qwen2_5_3b_instruct', model.path);
      final retainedBeforeRenew = request('voice_loop_retained_after_renew', active);
      final renewed = scope.renew();
      await expectRevoked(retainedBeforeRenew);
      final beforeClose = renewed.keyForModel('qwen2_5_3b_instruct', model.path);
      final retainedBeforeClose = request('voice_loop_retained_after_close', beforeClose);
      renewed.close();
      await expectRevoked(retainedBeforeClose);
      expect(cli.requests, hasLength(1));

      // A revoked scope during an active stream is cancelled, not persisted
      // as complete or silently retried.
      native.beforeYield = otherScope.close;
      final late = await normal(request('voice_loop_revoked_during_stream', newKey)).toList();
      expect(late.last.terminalState, InferenceTerminalState.cancelled);
      expect(native.sessions.last, newKey.nativeSessionId);
      expect(cli.requests, hasLength(1));
    } finally {
      scope.close();
      otherScope.close();
      await resident.dispose();
      await nonWindows.dispose();
      await fallback.dispose();
      await temp.delete(recursive: true);
    }
  });
}

typedef RuntimeInferenceProviderLike = TokenStream Function(InferenceRequest request);

final class _RecordingCli extends LocalRuntimeProvider {
  final requests = <InferenceRequest>[];
  @override
  TokenStream streamInference({required InferenceRequest request,
    required CancellationToken cancellationToken}) async* {
    requests.add(request);
    yield InferenceResponse.finalChunk(text: 'Risposta.', tokensGenerated: 1);
  }
}

final class _RecordingResident extends ResidentCompletionRuntime {
  final sessions = <String>[];
  void Function()? beforeYield;
  @override
  Stream<String> generate({
    required String executable,
    required String modelPath,
    required String sessionId,
    required String prompt,
    required int maxTokens,
    required double temperature,
    required double topP,
    required double repeatPenalty,
    required int threads,
    int? batchSize,
    int? ubatchSize,
    bool flashAttention = false,
    String? device,
    int? gpuLayers,
    required CancellationToken cancellation,
    void Function(int cached, int evaluated)? onPromptUsage,
    bool rejectTokenLimit = false,
    // Optional on the strict Windows Live admission candidate; harmless
    // additional optional parameter on the current base interface.
    bool requireFreshCpuAdmission = false,
  }) async* {
    sessions.add(sessionId);
    beforeYield?.call();
    yield 'RESIDENT';
  }
}

final class _Repository implements LocalAiRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Voice implements VoiceEngine {
  bool _listening = false;
  final spoken = <String>[];
  @override bool get isListening => _listening;
  @override bool get isSpeaking => false;
  @override Future<void> startListening({
    required VoiceRecognitionResultCallback onResult, String localeId = 'it-IT',
  }) async {
    _listening = true;
    onResult('Domanda.', true);
  }
  @override Future<void> stopListening() async { _listening = false; }
  @override Future<void> stopSpeaking() async {}
  @override Future<void> speak(String text) async { spoken.add(text); }
  @override Future<void> dispose() async {}
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
