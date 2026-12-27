import 'package:ai_orchestrator/core/ai/providers/local_ai_repository.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/core/voice/live_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_loop_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('non-Windows uses the exact existing local provider', () async {
    final services = GetIt.asNewInstance();
    addTearDown(services.reset);
    final canonical = _Spy('canonical');
    services.registerSingleton<LocalRuntimeProvider>(canonical);
    final selected = createLiveLocalRuntimeProvider(services, windowsNative: false);
    expect(selected, same(canonical));
  });

  test('modern Windows Live refuses before bootstrap instead of starting CLI', () async {
    final services = GetIt.asNewInstance();
    addTearDown(services.reset);
    final canonical = _Spy('canonical');
    services.registerSingleton<LocalRuntimeProvider>(canonical);
    final provider = createLiveLocalRuntimeProvider(services, windowsNative: true,
      windowsModernForTesting: true);
    const request = InferenceRequest(sessionId: 'fixture', prompt: 'fixture',
      modelId: 'fixture-local', modelPath: '/fixture/selected.gguf', isOffline: true);
    final result = await provider.streamInference(request: request,
      cancellationToken: CancellationToken()).toList();
    expect(result.single.isError, isTrue);
    expect(result.single.errorMessage, contains('non ancora pronto'));
    expect(canonical.requests, isEmpty);
    // Register the singleton after constructing the selector: strict mode
    // must use it and expose its refusal, not try the old CLI.
    final delegate = _Spy('resident');
    final resident = AssistantResidentLocalRuntimeProvider(delegate: delegate,
      runtime: ResidentCompletionRuntime(),
      executable: () => null, isWindowsHost: () => true,
      isModernWindowsHost: () => true);
    services.registerSingleton<AssistantResidentLocalRuntimeProvider>(resident);
    addTearDown(resident.dispose);
    final after = await provider.streamInference(request: request,
      cancellationToken: CancellationToken()).toList();
    expect(after.single.isError, isTrue);
    expect(after.single.errorMessage, contains('misure di memoria'));
    expect(canonical.requests, isEmpty);
    expect(delegate.requests, isEmpty);
  });

  test('legacy Windows existing Live session resolves resident at next turn', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final services = GetIt.asNewInstance();
    addTearDown(services.reset);
    final canonical = _Spy('canonical');
    final residentDelegate = _Spy('resident');
    services.registerSingleton<LocalRuntimeProvider>(canonical);
    final provider = createLiveLocalRuntimeProvider(services, windowsNative: true, windowsModernForTesting: false);
    final loop = VoiceLoopManager(engine: _Voice(),
      runtimeProvider: provider, localAiRepository: _Repository());
    addTearDown(loop.dispose);
    final errors = <String>[];
    Future<void> turn() => loop.startLiveSession(
      modelPath: '/fixture/selected.gguf', modelId: 'fixture-local',
      onError: errors.add,
    );
    // No routing bootstrap yet: retain the existing raw local route.
    await turn();
    expect(canonical.requests, hasLength(1));
    expect(residentDelegate.requests, isEmpty);
    expect(errors, ['canonical']);
    // Register the same shared object used by ordinary Chat; an unavailable
    // synthetic executable proves delegation, not actual GPU inference.
    final resident = AssistantResidentLocalRuntimeProvider(
      delegate: residentDelegate, executable: () => null,
    );
    services.registerSingleton<AssistantResidentLocalRuntimeProvider>(resident);
    addTearDown(resident.dispose);
    expect(createLiveLocalRuntimeProvider(services, windowsNative: false), same(canonical));
    errors.clear();
    await turn();
    expect(canonical.requests, hasLength(1), reason: 'no second raw fallback at caller');
    expect(residentDelegate.requests, hasLength(1));
    expect(errors, ['resident']);
    expect(loop.isSessionActive, isFalse);
    for (final request in [canonical.requests.single, residentDelegate.requests.single]) {
      expect(request.isOffline, isTrue);
      expect(request.modelId, 'fixture-local');
      expect(request.modelPath, '/fixture/selected.gguf');
      expect(request.prompt, 'Domanda.');
      expect(request.maxTokens, 256);
      expect(request.temperature, 0.7);
    }
    expect(residentDelegate.requests.single.sessionId,
      isNot(canonical.requests.single.sessionId));
  });

  test('selector passes same request and cancellation, does not retry resident errors', () async {
    final services = GetIt.asNewInstance();
    addTearDown(services.reset);
    final canonical = _Spy('canonical');
    final residentDelegate = _Spy('resident');
    services.registerSingleton<LocalRuntimeProvider>(canonical);
    final resident = AssistantResidentLocalRuntimeProvider(
      delegate: residentDelegate, executable: () => null,
    );
    services.registerSingleton<AssistantResidentLocalRuntimeProvider>(resident);
    addTearDown(resident.dispose);
    final provider = createLiveLocalRuntimeProvider(services, windowsNative: true, windowsModernForTesting: false);
    const request = InferenceRequest(sessionId: 'fixture', prompt: 'fixture',
      modelId: 'fixture-local', modelPath: '/fixture/selected.gguf', isOffline: true);
    final token = CancellationToken();
    final output = await provider.streamInference(request: request,
      cancellationToken: token).toList();
    expect(output.single.isError, isTrue);
    expect(canonical.requests, isEmpty);
    expect(residentDelegate.requests.single, same(request));
    expect(residentDelegate.tokens.single, same(token));
  });
}

final class _Spy implements LocalRuntimeProvider {
  _Spy(this.marker);
  final String marker;
  final requests = <InferenceRequest>[];
  final tokens = <CancellationToken>[];

  @override
  TokenStream streamInference({required InferenceRequest request,
    required CancellationToken cancellationToken}) async* {
    requests.add(request);
    tokens.add(cancellationToken);
    yield InferenceResponse.error(marker);
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Repository implements LocalAiRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Voice implements VoiceEngine {
  bool _listening = false;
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
  @override Future<void> speak(String text) async { fail('unexpected speech on error'); }
  @override Future<void> dispose() async {}
  @override dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
