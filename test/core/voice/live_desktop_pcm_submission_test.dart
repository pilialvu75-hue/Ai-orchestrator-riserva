import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mp_audio_stream/mp_audio_stream.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_orchestrator/core/ai/providers/local_ai_repository.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/core/voice/audio_stream_player.dart';
import 'package:ai_orchestrator/core/voice/isolated_kokoro_voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_loop_manager.dart';
import 'package:ai_orchestrator/core/voice/live_next_turn_gate.dart';
import 'package:ai_orchestrator/core/voice/live_voice_phase.dart';
import 'package:ai_orchestrator/core/voice/voice_tts_preference.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    SharedPreferences.setMockInitialValues({
      VoiceTtsPreference.key: TtsBackend.kokoro.name,
    });
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    SharedPreferences.setMockInitialValues({});
  });

  test('Live passes selected language through the existing delegate for each turn', () async {
    var selected = 'fr';
    final fixture = _Fixture(_FakeAudioStream(), sttLocaleId: () => selected);
    addTearDown(fixture.dispose);
    await fixture.turn();
    selected = 'en';
    await fixture.turn();
    expect(fixture.recognizer.locales, ['fr', 'en']);
    expect(fixture.runtime.requests.map((request) => request.systemPrompt), [
      'Tu es AIVEXUS en conversation vocale. Réponds en français '
          'avec des phrases courtes et naturelles. Ne change de langue '
          "que si l'utilisateur le demande explicitement. Ne répète pas la réponse.",
      'You are AIVEXUS in a spoken conversation. Reply in English '
          'with short, natural sentences. Do not change language unless '
          'the user explicitly asks. Do not repeat the answer.',
    ]);
    expect(fixture.runtime.requests.every((request) => request.isOffline), isTrue);
    expect(fixture.userTexts, ['Domanda.', 'Domanda.']);
    expect(fixture.errors, isEmpty);
  });

  test('Live keeps the Italian default and honors explicit system prompt', () async {
    var selected = 'it-IT';
    final fixture = _Fixture(_FakeAudioStream(), sttLocaleId: () => selected);
    addTearDown(fixture.dispose);
    await fixture.turn();
    selected = 'fr';
    const explicit = 'Respond in the explicitly requested test language.';
    await fixture.turn(systemPrompt: explicit);
    expect(fixture.runtime.requests.map((request) => request.systemPrompt), [
      'Sei AIVEXUS in conversazione vocale. Rispondi in italiano '
          'con frasi brevi e naturali. Non cambiare lingua a meno che '
          "l'utente non lo chieda esplicitamente. Non ripetere la risposta.",
      explicit,
    ]);
    expect(fixture.recognizer.locales, ['it-IT', 'fr']);
    expect(fixture.errors, isEmpty);
  });

  test('Live selects Spanish, German and explicit automatic reply language', () async {
    var selected = 'es-ES';
    final fixture = _Fixture(_FakeAudioStream(), sttLocaleId: () => selected);
    addTearDown(fixture.dispose);
    await fixture.turn();
    selected = 'de_DE';
    await fixture.turn();
    selected = 'auto';
    await fixture.turn();
    expect(fixture.runtime.requests.map((request) => request.systemPrompt), [
      'Eres AIVEXUS en una conversación de voz. Responde en español '
          'con frases cortas y naturales. No cambies de idioma salvo que '
          'el usuario lo pida explícitamente. No repitas la respuesta.',
      'Du bist AIVEXUS in einem Sprachgespräch. Antworte auf Deutsch '
          'mit kurzen, natürlichen Sätzen. Wechsle die Sprache nur, wenn '
          'der Nutzer ausdrücklich darum bittet. Wiederhole die Antwort nicht.',
      'You are AIVEXUS in a spoken conversation. Reply in the '
          'language spoken by the user, using short, natural sentences. '
          'Change language only if explicitly asked. Do not repeat the answer.',
    ]);
    expect(fixture.recognizer.locales, ['es-ES', 'de_DE', 'auto']);
    expect(fixture.errors, isEmpty);
  });

  test('final result delivered before stream closes is accepted', () async {
    final fixture = _Fixture(_FakeAudioStream());
    fixture.recognizer.closeAfterFinal = true;
    addTearDown(fixture.dispose);
    await fixture.turn();
    expect(fixture.errors, isEmpty);
    expect(fixture.userTexts, ['Domanda.']);
    expect(fixture.recognizer.stopCalls, 1);
  });

  test('microphone startup failure always stops the input', () async {
    final fixture = _Fixture(_FakeAudioStream());
    fixture.recognizer.failStart = true;
    addTearDown(fixture.dispose);
    await fixture.turn();
    expect(fixture.errors, hasLength(1));
    expect(fixture.userTexts, isEmpty);
    expect(fixture.recognizer.stopCalls, 1);
  });

  test('stream end with partial text reports failure and next turn works', () async {
    final fixture = _Fixture(_FakeAudioStream());
    fixture.recognizer.emitPartial = true;
    addTearDown(fixture.dispose);
    final first = fixture.turn();
    await fixture.recognizer.inputStarted.future;
    // Allow startListening to return and the waiting monitor to arm.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final staleResult = fixture.recognizer.lastResult!;
    fixture.recognizer.endInput();
    await first.timeout(const Duration(seconds: 2));
    expect(fixture.errors, [
      'Microfono o riconoscimento vocale interrotto. Riprova.',
    ]);
    expect(fixture.userTexts, isEmpty);
    expect(fixture.assistantTexts, isEmpty);
    expect(fixture.recognizer.stopCalls, 1);
    staleResult('Risultato tardivo', true);
    expect(fixture.userTexts, isEmpty);
    fixture.errors.clear();
    fixture.recognizer.emitPartial = false;
    await fixture.turn();
    expect(fixture.errors, isEmpty);
    expect(fixture.userTexts, ['Domanda.']);
  });

  test('silent timeout preserves explicit next-turn UX', () async {
    final fixture = _Fixture(_FakeAudioStream(),
      sttTimeout: const Duration(milliseconds: 150));
    fixture.recognizer.emitSilence = true;
    final gate = LiveNextTurnGate();
    addTearDown(fixture.dispose);
    addTearDown(gate.close);
    await fixture.turn().timeout(const Duration(seconds: 2));
    // Overlay terminates its loop on any onError. A normal quiet turn
    // must return without one and expose idle for the existing gate.
    expect(fixture.errors, isEmpty);
    expect(fixture.loop.phase, LiveVoicePhase.idle);
    expect(fixture.loop.isSessionActive, isFalse);
    expect(fixture.userTexts, isEmpty);
    expect(fixture.assistantTexts, isEmpty);
    expect(fixture.recognizer.stopCalls, 1);
    fixture.recognizer.emitSilence = false;
    final next = gate.waitForUser().then((_) => fixture.turn());
    await Future<void>.delayed(Duration.zero);
    expect(fixture.recognizer.stopCalls, 1);
    expect(gate.isWaiting, isTrue);
    expect(gate.requestNextTurn(), isTrue);
    await next.timeout(const Duration(seconds: 3));
    expect(fixture.errors, isEmpty);
    expect(fixture.userTexts, ['Domanda.']);
    expect(fixture.assistantTexts, ['Risposta.']);
  });

  test('recognition timeout is visible without inventing a transcript', () async {
    final fixture = _Fixture(_FakeAudioStream(),
      sttTimeout: const Duration(milliseconds: 150));
    fixture.recognizer.emitPartial = true;
    addTearDown(fixture.dispose);
    await fixture.turn().timeout(const Duration(seconds: 2));
    expect(fixture.errors, [
      'Frase non completata entro il tempo previsto. Riprova.',
    ]);
    expect(fixture.userTexts, isEmpty);
    expect(fixture.assistantTexts, isEmpty);
    expect(fixture.recognizer.stopCalls, 1);
  });

  test('Stop while awaiting recognition stays quiet', () async {
    final fixture = _Fixture(_FakeAudioStream());
    fixture.recognizer.emitPartial = true;
    addTearDown(fixture.dispose);
    final first = fixture.turn();
    await fixture.recognizer.inputStarted.future;
    await fixture.loop.stopLiveSession();
    await first.timeout(const Duration(seconds: 2));
    expect(fixture.errors, isEmpty);
    expect(fixture.userTexts, isEmpty);
    expect(fixture.assistantTexts, isEmpty);
    expect(fixture.loop.isSessionActive, isFalse);
  });

  test('token-only EOF fails instead of saving or speaking unfinished text', () async {
    final native = _FakeAudioStream();
    final fixture = _Fixture(native);
    fixture.runtime.emitIncomplete = true;
    addTearDown(fixture.dispose);
    await fixture.turn().timeout(const Duration(seconds: 2));
    expect(fixture.errors, [
      'Risposta Live interrotta prima del completamento. Riprova.',
    ]);
    expect(fixture.userTexts, ['Domanda.']);
    expect(fixture.assistantTexts, isEmpty);
    expect(native.pushes, 0);
    expect(fixture.loop.phase, LiveVoicePhase.idle);
    expect(fixture.loop.isSessionActive, isFalse);

    fixture.runtime.emitIncomplete = false;
    fixture.errors.clear();
    await fixture.turn();
    expect(fixture.errors, isEmpty);
    expect(fixture.assistantTexts, ['Risposta.']);
    expect(native.successfulPushes, 1);
  });

  for (final whitespace in [false, true]) {
    test('successful EOS without usable Live text is not a completed turn: whitespace=$whitespace', () async {
      final native = _FakeAudioStream();
      final fixture = _Fixture(native);
      fixture.runtime.successfulTokens = whitespace ? [' ', '\n', '\t'] : [];
      fixture.runtime.terminalText = whitespace ? ' \n\t ' : '';
      addTearDown(fixture.dispose);

      await fixture.turn().timeout(const Duration(seconds: 2));
      expect(fixture.errors, ['Risposta Live vuota. Riprova.']);
      expect(fixture.userTexts, ['Domanda.']);
      expect(fixture.assistantTexts, isEmpty);
      expect(native.pushes, 0);
      expect(fixture.phases, isNot(contains(LiveVoicePhase.playing)));
      expect(fixture.loop.phase, LiveVoicePhase.idle);
      expect(fixture.loop.isSessionActive, isFalse);

      fixture.runtime.successfulTokens = null;
      fixture.runtime.terminalText = 'Risposta.';
      fixture.errors.clear();
      await fixture.turn();
      expect(fixture.errors, isEmpty);
      expect(fixture.assistantTexts, ['Risposta.']);
      expect(native.successfulPushes, 1);
    });
  }

  for (final useTokens in [false, true]) {
    test('successful Live terminal-only or token-only content: tokens=$useTokens', () async {
      final native = _FakeAudioStream();
      final fixture = _Fixture(native);
      fixture.runtime.successfulTokens = useTokens ? ['Risposta.'] : [];
      fixture.runtime.terminalText = useTokens ? '' : 'Risposta.';
      addTearDown(fixture.dispose);
      await fixture.turn();
      expect(fixture.errors, isEmpty);
      expect(fixture.assistantTexts, ['Risposta.']);
      expect(native.successfulPushes, 1);
      expect(fixture.loop.phase, LiveVoicePhase.idle);
    });
  }

  test('Stop before a terminal result does not persist a partial answer', () async {
    final native = _FakeAudioStream();
    final fixture = _Fixture(native);
    fixture.runtime.emitIncomplete = true;
    fixture.runtime.blockAfterPartial = true;
    addTearDown(fixture.dispose);
    final firstTurn = fixture.turn();
    await fixture.runtime.partialDelivered.future.timeout(const Duration(seconds: 2));
    await fixture.loop.stopLiveSession();
    expect(fixture.runtime.lastToken!.isCancelled, isTrue,
        reason: 'explicit owner Stop still reaches the local runtime');
    fixture.runtime.releasePartial.complete();
    await firstTurn.timeout(const Duration(seconds: 2));
    expect(fixture.errors, isEmpty);
    expect(fixture.userTexts, ['Domanda.']);
    expect(fixture.assistantTexts, isEmpty);
    expect(native.pushes, 0);
    expect(fixture.loop.phase, LiveVoicePhase.idle);

    fixture.runtime.emitIncomplete = false;
    fixture.runtime.blockAfterPartial = false;
    await fixture.turn();
    expect(fixture.errors, isEmpty);
    expect(fixture.assistantTexts, ['Risposta.']);
    expect(native.successfulPushes, 1);
  });

  test('provider subscription teardown after EOS must not cancel pending Live TTS', () async {
    final native = _FakeAudioStream();
    final generationStarted = Completer<void>();
    final releaseGeneration = Completer<void>();
    final fixture = _Fixture(native, beforeGeneration: () async {
      if (!generationStarted.isCompleted) generationStarted.complete();
      await releaseGeneration.future;
    });
    fixture.runtime.cancelRequestOnClose = true;
    addTearDown(fixture.dispose);
    final firstTurn = fixture.turn();
    try {
      await fixture.runtime.requestCancelled.future.timeout(const Duration(seconds: 2));
      await generationStarted.future.timeout(const Duration(seconds: 2));
      expect(fixture.runtime.lastToken!.isCancelled, isTrue);
      expect(fixture.loop.isSessionActive, isTrue);
      expect(native.successfulPushes, 0);
    } finally {
      releaseGeneration.complete();
    }
    await firstTurn.timeout(const Duration(seconds: 5));
    expect(fixture.assistantTexts, ['Risposta.']);
    expect(native.successfulPushes, 1);
    expect(fixture.phases, contains(LiveVoicePhase.playing));
    expect(fixture.errors, isEmpty);
    expect(fixture.loop.isSessionActive, isFalse);

    // Every new turn owns a fresh inference token and speech sequence.
    await fixture.turn();
    expect(fixture.assistantTexts, ['Risposta.', 'Risposta.']);
    expect(native.successfulPushes, 2);
    expect(fixture.errors, isEmpty);
  });

  test('explicit Stop after provider EOS still cancels held voice output', () async {
    final native = _FakeAudioStream();
    final generationStarted = Completer<void>();
    final releaseGeneration = Completer<void>();
    final fixture = _Fixture(native, beforeGeneration: () async {
      if (!generationStarted.isCompleted) generationStarted.complete();
      await releaseGeneration.future;
    });
    fixture.runtime.cancelRequestOnClose = true;
    addTearDown(fixture.dispose);
    final firstTurn = fixture.turn();
    try {
      await fixture.runtime.requestCancelled.future.timeout(const Duration(seconds: 2));
      await generationStarted.future.timeout(const Duration(seconds: 2));
      await fixture.assistantSaved.future.timeout(const Duration(seconds: 2));
      await fixture.loop.stopLiveSession();
    } finally {
      releaseGeneration.complete();
    }
    await firstTurn.timeout(const Duration(seconds: 5));
    expect(fixture.assistantTexts, ['Risposta.']);
    expect(native.successfulPushes, 0);
    expect(fixture.errors, isEmpty);
    expect(fixture.loop.isSessionActive, isFalse);
  });

  test('provider-cancelled EOF without successful terminal is still an error', () async {
    final native = _FakeAudioStream();
    final fixture = _Fixture(native);
    fixture.runtime.cancelRequestOnClose = true;
    fixture.runtime.emitIncomplete = true;
    addTearDown(fixture.dispose);
    await fixture.turn().timeout(const Duration(seconds: 2));
    expect(fixture.runtime.lastToken!.isCancelled, isTrue);
    expect(fixture.errors, ['Risposta Live interrotta prima del completamento. Riprova.']);
    expect(fixture.assistantTexts, isEmpty);
    expect(native.successfulPushes, 0);
  });

  test('provider failure followed by subscription cancellation remains visible', () async {
    final native = _FakeAudioStream();
    final fixture = _Fixture(native);
    fixture.runtime.cancelRequestOnClose = true;
    fixture.runtime.emitIncomplete = true;
    fixture.runtime.emitFailedTerminal = true;
    addTearDown(fixture.dispose);
    await fixture.turn().timeout(const Duration(seconds: 2));
    expect(fixture.runtime.lastToken!.isCancelled, isTrue);
    expect(fixture.errors, ['Voice inference error']);
    expect(fixture.assistantTexts, isEmpty);
    expect(native.successfulPushes, 0);
  });

  test('unsuccessful terminal state is rejected even without the error flag', () async {
    final native = _FakeAudioStream();
    final fixture = _Fixture(native);
    fixture.runtime.emitIncomplete = true;
    fixture.runtime.emitFailedTerminal = true;
    addTearDown(fixture.dispose);
    await fixture.turn().timeout(const Duration(seconds: 2));
    expect(fixture.errors, ['Voice inference error']);
    expect(fixture.assistantTexts, isEmpty);
    expect(native.pushes, 0);
    expect(fixture.loop.phase, LiveVoicePhase.idle);
  });

  for (final failure in ['eof', 'error', 'stop']) {
    test('plain VoiceEngine aborts queued punctuation on $failure before next turn', () async {
      final voice = _PlainVoice()..holdFirstStop = failure == 'stop';
      final runtime = _Runtime()
        ..emitIncomplete = true
        ..incompleteText = 'Parziale.'
        ..secondIncompleteText = ' Altra.'
        ..blockAfterPartial = true
        ..emitFailedTerminal = failure == 'error';
      final loop = VoiceLoopManager(
        engine: voice, runtimeProvider: runtime, localAiRepository: _Repository(),
      );
      addTearDown(() async {
        if (!runtime.releasePartial.isCompleted) runtime.releasePartial.complete();
        if (!voice.releaseSpeak.isCompleted) voice.releaseSpeak.complete();
        if (!voice.releaseStop.isCompleted) voice.releaseStop.complete();
        await loop.dispose();
        await voice.dispose();
      });
      final assistant = <String>[], errors = <String>[];
      Future<void> turn() => loop.startLiveSession(
        modelPath: '/fixture/model.gguf', modelId: 'fixture-local',
        onAssistantTranscript: (text) async { assistant.add(text); },
        onError: errors.add,
      );

      final first = turn();
      await runtime.partialDelivered.future.timeout(const Duration(seconds: 2));
      await voice.firstSpeak.future.timeout(const Duration(seconds: 2));
      final stop = failure == 'stop' ? loop.stopLiveSession() : null;
      if (stop != null) await voice.firstStop.future.timeout(const Duration(seconds: 2));
      runtime.releasePartial.complete();
      await voice.firstStop.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(Duration.zero);
      // A non-sequence engine may still be unwinding its speak Future
      // after stopSpeaking completes. No overlapping session is admitted.
      expect(loop.isSessionActive, isTrue);
      expect(voice.speechStopCalls, 1, reason: 'initial Stop is shared');
      if (stop != null) {
        voice.releaseStop.complete();
        await stop.timeout(const Duration(seconds: 2));
      }
      await turn().timeout(const Duration(seconds: 2));
      expect(voice.spoken, ['Parziale.']);
      voice.releaseSpeak.complete();
      await first.timeout(const Duration(seconds: 2));
      expect(assistant, isEmpty);
      expect(voice.spoken, ['Parziale.']);
      expect(voice.isSpeaking, isFalse);
      expect(voice.speechStopCalls, 2, reason: 'one initial and one late-output stop');
      expect(errors, switch (failure) {
        'eof' => ['Risposta Live interrotta prima del completamento. Riprova.'],
        'error' => ['Voice inference error'],
        _ => <String>[],
      });
      expect(loop.isSessionActive, isFalse);
      expect(loop.phase, LiveVoicePhase.idle);

      runtime.emitIncomplete = false;
      errors.clear();
      await turn().timeout(const Duration(seconds: 3));
      expect(assistant, ['Risposta.']);
      expect(voice.spoken, ['Parziale.', 'Risposta.']);
      expect(voice.speechStopCalls, 2, reason: 'successful next turn does not stop');
      expect(errors, isEmpty);
      expect(loop.isSessionActive, isFalse);
    });
  }

  test('plain engine Stop before speech invokes only one native stop', () async {
    final voice = _PlainVoice();
    final runtime = _Runtime()..emitIncomplete = true..blockAfterPartial = true;
    final loop = VoiceLoopManager(
      engine: voice, runtimeProvider: runtime, localAiRepository: _Repository(),
    );
    addTearDown(() async {
      if (!runtime.releasePartial.isCompleted) runtime.releasePartial.complete();
      await loop.dispose();
      await voice.dispose();
    });
    final assistant = <String>[], errors = <String>[];
    final turn = loop.startLiveSession(
      modelPath: '/fixture/model.gguf', modelId: 'fixture-local',
      onAssistantTranscript: (text) async { assistant.add(text); },
      onError: errors.add,
    );
    await runtime.partialDelivered.future.timeout(const Duration(seconds: 2));
    await loop.stopLiveSession();
    runtime.releasePartial.complete();
    await turn.timeout(const Duration(seconds: 2));
    expect(voice.speechStopCalls, 1);
    expect(voice.spoken, isEmpty);
    expect(assistant, isEmpty);
    expect(errors, isEmpty);
    expect(loop.isSessionActive, isFalse);
  });

  test('plain engine Stop during playback preserves completed text without third stop', () async {
    final voice = _PlainVoice();
    final runtime = _Runtime();
    final loop = VoiceLoopManager(
      engine: voice, runtimeProvider: runtime, localAiRepository: _Repository(),
    );
    addTearDown(() async {
      if (!voice.releaseSpeak.isCompleted) voice.releaseSpeak.complete();
      await loop.dispose();
      await voice.dispose();
    });
    final assistant = <String>[], errors = <String>[];
    final turn = loop.startLiveSession(
      modelPath: '/fixture/model.gguf', modelId: 'fixture-local',
      onAssistantTranscript: (text) async { assistant.add(text); },
      onError: errors.add,
    );
    await voice.firstSpeak.future.timeout(const Duration(seconds: 2));
    await runtime.terminalDelivered.future.timeout(const Duration(seconds: 2));
    await loop.stopLiveSession();
    expect(voice.speechStopCalls, 1);
    voice.releaseSpeak.complete();
    await turn.timeout(const Duration(seconds: 2));
    expect(voice.speechStopCalls, 2);
    expect(voice.isSpeaking, isFalse);
    expect(assistant, ['Risposta.']);
    expect(errors, isEmpty);
    expect(loop.isSessionActive, isFalse);
  });

  test('repeated explicit Stop shares microphone teardown before next Live turn', () async {
    final voice = _PlainVoice();
    final runtime = _Runtime();
    final loop = VoiceLoopManager(
      engine: voice, runtimeProvider: runtime, localAiRepository: _Repository(),
    );
    addTearDown(() async {
      if (!voice.releaseExplicitInputStop.isCompleted) voice.releaseExplicitInputStop.complete();
      if (!voice.releaseSpeak.isCompleted) voice.releaseSpeak.complete();
      await loop.dispose();
      await voice.dispose();
    });
    final assistant = <String>[], errors = <String>[];
    Future<void> turn() => loop.startLiveSession(
      modelPath: '/fixture/model.gguf', modelId: 'fixture-local',
      onAssistantTranscript: (text) async { assistant.add(text); },
      onError: errors.add,
    );
    final firstTurn = turn();
    await voice.firstSpeak.future.timeout(const Duration(seconds: 2));
    await runtime.terminalDelivered.future.timeout(const Duration(seconds: 2));
    expect(voice.stopCalls, 1, reason: 'normal recognition already stopped');
    voice.holdExplicitInputStop = true;
    final firstStop = loop.stopLiveSession();
    await voice.explicitInputStopStarted.future.timeout(const Duration(seconds: 2));
    final duplicateStop = loop.stopLiveSession();
    await Future<void>.delayed(Duration.zero);
    expect(voice.stopCalls, 2, reason: 'duplicate Stop must not dispatch another microphone teardown');
    expect(voice.speechStopCalls, 0, reason: 'explicit speech stop follows microphone teardown');
    expect(loop.isSessionActive, isTrue);
    voice.releaseExplicitInputStop.complete();
    await Future.wait([firstStop, duplicateStop]).timeout(const Duration(seconds: 2));
    expect(voice.speechStopCalls, 1);
    voice.releaseSpeak.complete();
    await firstTurn.timeout(const Duration(seconds: 2));
    expect(voice.stopCalls, 2);
    expect(voice.speechStopCalls, 2, reason: 'late native speak still receives cleanup stop');
    expect(voice.isSpeaking, isFalse);
    expect(loop.isSessionActive, isFalse);
    expect(errors, isEmpty);
    voice.holdExplicitInputStop = false;
    await turn().timeout(const Duration(seconds: 3));
    expect(voice.stopCalls, 3);
    expect(voice.spoken, ['Risposta.', 'Risposta.']);
    expect(assistant, ['Risposta.', 'Risposta.']);
    expect(errors, isEmpty);
  });

  test('explicit microphone stop during earlier error cleanup blocks idle until settled', () async {
    final voice = _PlainVoice()..holdFirstStop = true;
    final runtime = _Runtime()
      ..emitIncomplete = true
      ..incompleteText = 'Parziale.'
      ..blockAfterPartial = true;
    final loop = VoiceLoopManager(
      engine: voice, runtimeProvider: runtime, localAiRepository: _Repository(),
    );
    addTearDown(() async {
      if (!runtime.releasePartial.isCompleted) runtime.releasePartial.complete();
      if (!voice.releaseStop.isCompleted) voice.releaseStop.complete();
      if (!voice.releaseSpeak.isCompleted) voice.releaseSpeak.complete();
      if (!voice.releaseExplicitInputStop.isCompleted) voice.releaseExplicitInputStop.complete();
      await loop.dispose();
      await voice.dispose();
    });
    final errors = <String>[];
    final turn = loop.startLiveSession(
      modelPath: '/fixture/model.gguf', modelId: 'fixture-local',
      onError: errors.add,
    );
    await voice.firstSpeak.future.timeout(const Duration(seconds: 2));
    await runtime.partialDelivered.future.timeout(const Duration(seconds: 2));
    runtime.releasePartial.complete();
    await voice.firstStop.future.timeout(const Duration(seconds: 2));
    // Error cleanup has already reserved the native speech stop. A later
    // explicit Stop must also hold the turn until its mic stop returns.
    voice.holdExplicitInputStop = true;
    final explicitStop = loop.stopLiveSession();
    await voice.explicitInputStopStarted.future.timeout(const Duration(seconds: 2));
    voice.releaseStop.complete();
    voice.releaseSpeak.complete();
    await Future<void>.delayed(Duration.zero);
    expect(voice.stopCalls, 2);
    expect(loop.isSessionActive, isTrue, reason: 'earlier speech-stop future excludes the later microphone stop');
    voice.releaseExplicitInputStop.complete();
    await explicitStop.timeout(const Duration(seconds: 2));
    await turn.timeout(const Duration(seconds: 2));
    expect(loop.isSessionActive, isFalse);
    expect(voice.isSpeaking, isFalse);
    expect(errors, ['Risposta Live interrotta prima del completamento. Riprova.']);
  });

  for (final terminalText in ['Risposta.', 'Risposta normalizzata.']) {
    test('successful terminal without new delta preserves streamed answer: $terminalText', () async {
      final native = _FakeAudioStream();
      final fixture = _Fixture(native);
      fixture.runtime.terminalText = terminalText;
      addTearDown(fixture.dispose);
      await fixture.turn();
      // The assembler's existing mismatch policy retains text already
      // streamed/spoken, instead of duplicating a divergent final wording.
      expect(fixture.assistantTexts, ['Risposta.']);
      expect(native.successfulPushes, 1);
      expect(fixture.errors, isEmpty);
    });
  }

  for (final initFailure in [true, false]) {
    test('Live native ${initFailure ? 'init' : 'push'} failure is visible; next turn succeeds', () async {
      final native = _FakeAudioStream()
        ..initResult = initFailure ? 1 : 0
        ..pushResult = initFailure ? 0 : -2;
      final fixture = _Fixture(native);
      addTearDown(fixture.dispose);
      await fixture.turn();
      expect(fixture.errors, [
        'Riproduzione vocale non riuscita. Il testo della risposta resta nella chat.',
      ]);
      expect(fixture.userTexts, ['Domanda.']);
      expect(fixture.assistantTexts, ['Risposta.']);
      expect(native.pushes, initFailure ? 0 : 1);
      expect(fixture.engine.isSpeaking, isFalse);
      expect(fixture.loop.isSessionActive, isFalse);
      native.initResult = 0;
      native.pushResult = 0;
      fixture.errors.clear();
      await fixture.turn();
      expect(fixture.errors, isEmpty);
      expect(fixture.assistantTexts, ['Risposta.', 'Risposta.']);
      expect(native.pushes, initFailure ? 1 : 2);
    });
  }

  test('partial PCM submission followed by failure is not a successful Live answer', () async {
    final native = _FakeAudioStream()..queuedPushResults.addAll([0, -2]);
    // The production player's exact 200ms slice is 4800 samples at 24kHz.
    // 4801 samples forces one accepted slice followed by one failed slice.
    final fixture = _Fixture(native, sampleCount: 4801);
    addTearDown(fixture.dispose);
    await fixture.turn();
    expect(native.pushSizes, [4800, 1]);
    expect(native.successfulPushes, 1);
    expect(fixture.errors, [
      'Riproduzione vocale non riuscita. Il testo della risposta resta nella chat.',
    ]);
    expect(fixture.assistantTexts, ['Risposta.']);
    expect(fixture.loop.isSessionActive, isFalse);
    expect(fixture.engine.isSpeaking, isFalse);

    fixture.errors.clear();
    await fixture.turn();
    expect(native.pushSizes, [4800, 1, 4800, 1]);
    expect(native.successfulPushes, 3);
    expect(fixture.errors, isEmpty);
    expect(fixture.assistantTexts, ['Risposta.', 'Risposta.']);
    expect(fixture.loop.isSessionActive, isFalse);
    expect(fixture.engine.isSpeaking, isFalse);
  });

  test('ordinary read-aloud failure does not contaminate the next Live sequence', () async {
    final native = _FakeAudioStream()..initResult = 1;
    final fixture = _Fixture(native);
    addTearDown(fixture.dispose);
    await fixture.engine.speak('Lettura normale.');
    // Ordinary read-aloud remains an asynchronous, non-throwing enqueue.
    final wait = Stopwatch()..start();
    while (fixture.engine.isSpeaking && wait.elapsed < const Duration(seconds: 2)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(fixture.engine.isSpeaking, isFalse);
    expect(fixture.engine.liveOutputSubmissionFailed, isFalse);
    native.initResult = 0;
    await fixture.turn();
    expect(fixture.errors, isEmpty);
    expect(native.pushes, 1);
  });

  test('Stop invalidates a native backpressure retry without failing the next Live turn', () async {
    final native = _FakeAudioStream()..pushResult = -1;
    final fixture = _Fixture(native);
    addTearDown(fixture.dispose);
    final firstTurn = fixture.turn();
    await native.firstPush.future.timeout(const Duration(seconds: 2));
    // Distinguish cancellation while playing a genuinely complete answer
    // from cancellation before the runtime ever delivered a terminal result.
    await fixture.runtime.terminalDelivered.future.timeout(const Duration(seconds: 2));
    await fixture.loop.stopLiveSession();
    await firstTurn;
    expect(fixture.errors, isEmpty);
    expect(fixture.engine.liveOutputSubmissionFailed, isFalse);
    expect(fixture.loop.isSessionActive, isFalse);
    expect(fixture.engine.isSpeaking, isFalse);
    expect(fixture.assistantTexts, ['Risposta.']);
    final attemptsAfterStop = native.pushes;
    final successesAfterStop = native.successfulPushes;
    expect(successesAfterStop, 0);
    native.pushResult = 0;
    await fixture.turn();
    expect(native.pushes, attemptsAfterStop + 1);
    expect(native.successfulPushes, successesAfterStop + 1);
    expect(fixture.errors, isEmpty);
    expect(fixture.assistantTexts, ['Risposta.', 'Risposta.']);
    expect(fixture.userTexts, ['Domanda.', 'Domanda.']);
    expect(fixture.loop.isSessionActive, isFalse);
    expect(fixture.engine.isSpeaking, isFalse);
    expect(fixture.engine.liveOutputSubmissionFailed, isFalse);
  });
}

final class _Fixture {
  _Fixture(_FakeAudioStream native, {int sampleCount = 2,
      Duration sttTimeout = const Duration(seconds: 30),
      String Function()? sttLocaleId,
      Future<void> Function()? beforeGeneration}) {
    engine = IsolatedKokoroVoiceEngine(
      delegate: recognizer,
      assetsProvider: () async => const {
        'model': '/fixture/model.onnx',
        'voices': '/fixture/voices.bin',
        'tokens': '/fixture/tokens.txt',
        'data': '/fixture/espeak-ng-data',
      },
      audioSink: AudioStreamTtsAudioSink(
        playerFactory: () => AudioStreamPlayer(audioStream: native),
      ),
      generationRunner: (_) async {
        if (beforeGeneration != null) await beforeGeneration();
        return KokoroTtsGeneratedAudio(
          samples: Float32List(sampleCount)
            ..[0] = 0.2
            ..[sampleCount - 1] = -0.2,
          sampleRate: 24000,
        );
      },
    );
    loop = VoiceLoopManager(
      engine: engine,
      runtimeProvider: runtime,
      localAiRepository: _Repository(),
      sttTimeout: sttTimeout,
      sttLocaleId: sttLocaleId,
    );
  }
  final recognizer = _Recognizer();
  final runtime = _Runtime();
  late final IsolatedKokoroVoiceEngine engine;
  late final VoiceLoopManager loop;
  final errors = <String>[];
  final assistantTexts = <String>[];
  final userTexts = <String>[];
  final phases = <LiveVoicePhase>[];
  final assistantSaved = Completer<void>();

  Future<void> turn({String? systemPrompt}) => loop.startLiveSession(
    systemPrompt: systemPrompt,
    modelPath: '/fixture/model.gguf',
    modelId: 'fixture-local',
    onError: errors.add,
    onPhase: phases.add,
    onUserTranscript: (text) async { userTexts.add(text); },
    onAssistantTranscript: (text) async {
      assistantTexts.add(text);
      if (!assistantSaved.isCompleted) assistantSaved.complete();
    },
  );
  Future<void> dispose() async {
    await loop.dispose();
    await engine.dispose();
  }
}

final class _Recognizer implements VoiceEngine {
  bool _listening = false;
  bool closeAfterFinal = false;
  bool failStart = false;
  int stopCalls = 0;
  final locales = <String>[];
  bool emitPartial = false;
  bool emitSilence = false;
  final inputStarted = Completer<void>();
  VoiceRecognitionResultCallback? lastResult;
  void endInput() { _listening = false; }
  static const status = VoiceEngineStatus(
    engineId: sherpaOnnxEngineId,
    supportedPlatform: true,
    nativeLibrariesLoaded: true,
    microphonePermissionGranted: true,
    audioSessionReady: true,
    speakerOutputReady: false,
    initialized: true,
    offlineAsrAvailable: true,
    offlineTtsAvailable: false,
    speechRate: 1.0,
  );
  @override
  bool get isListening => _listening;
  @override
  bool get isSpeaking => false;
  @override
  Future<VoiceEngineStatus> initialize() async => status;
  @override
  Future<VoiceEngineStatus> inspect() async => status;
  @override
  Future<void> startListening({
    required VoiceRecognitionResultCallback onResult,
    String localeId = 'it-IT',
  }) async {
    _listening = true;
    locales.add(localeId);
    lastResult = onResult;
    if (failStart) throw StateError('fixture input failed');
    if (!inputStarted.isCompleted) inputStarted.complete();
    if (emitSilence) return;
    if (emitPartial) { onResult('Parziale', false); return; }
    onResult('Domanda.', true);
    if (closeAfterFinal) _listening = false;
  }
  @override
  Future<void> stopListening() async { stopCalls++; _listening = false; }
  @override
  Future<void> speak(String text) async { throw StateError('Unexpected delegate TTS'); }
  @override
  Future<void> stopSpeaking() async {}
  @override
  Future<void> dispose() async {}
}

final class _PlainVoice extends _Recognizer {
  final spoken = <String>[];
  final firstSpeak = Completer<void>();
  final firstStop = Completer<void>();
  final releaseSpeak = Completer<void>();
  final releaseStop = Completer<void>();
  bool holdFirstStop = false;
  bool holdExplicitInputStop = false;
  final explicitInputStopStarted = Completer<void>();
  final releaseExplicitInputStop = Completer<void>();
  bool _speaking = false;
  int speechStopCalls = 0;

  @override
  bool get isSpeaking => _speaking;

  @override
  Future<void> stopListening() async {
    await super.stopListening();
    if (holdExplicitInputStop) {
      if (!explicitInputStopStarted.isCompleted) explicitInputStopStarted.complete();
      await releaseExplicitInputStop.future;
    }
  }

  @override
  Future<void> speak(String text) async {
    spoken.add(text);
    _speaking = true;
    if (!firstSpeak.isCompleted) {
      firstSpeak.complete();
      await releaseSpeak.future;
      // Simulate native enqueue after the first stop returned.
      _speaking = true;
      return;
    }
    _speaking = false;
  }

  @override
  Future<void> stopSpeaking() async {
    speechStopCalls++;
    final first = !firstStop.isCompleted;
    if (first) firstStop.complete();
    // Simulate native cancellation returning before its worker unwinds.
    _speaking = false;
    if (first && holdFirstStop) await releaseStop.future;
  }
}

final class _Runtime implements LocalRuntimeProvider {
  bool emitIncomplete = false;
  bool blockAfterPartial = false;
  bool emitFailedTerminal = false;
  String incompleteText = 'Incompleta';
  String? secondIncompleteText;
  String terminalText = 'Risposta.';
  List<String>? successfulTokens;
  final partialDelivered = Completer<void>();
  final releasePartial = Completer<void>();
  final terminalDelivered = Completer<void>();
  bool cancelRequestOnClose = false;
  final requestCancelled = Completer<void>();
  CancellationToken? lastToken;
  final requests = <InferenceRequest>[];

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) {
    expect(request.isOffline, isTrue);
    requests.add(request);
    lastToken = cancellationToken;
    if (cancelRequestOnClose) {
      // Mirror Android FFI StreamController.onCancel on normal EOS/close.
      late StreamController<InferenceResponse> controller;
      controller = StreamController<InferenceResponse>(
        onListen: () {
          controller.add(InferenceResponse.token(
              text: emitIncomplete ? 'Incompleta' : 'Risposta.'));
          if (!emitIncomplete) {
            controller.add(InferenceResponse.finalChunk(
                text: terminalText, tokensGenerated: 1));
          } else if (emitFailedTerminal) {
            controller.add(const InferenceResponse(
              text: 'Incompleta', timestamp: 0, isFinal: true,
              terminalState: InferenceTerminalState.failed,
            ));
          }
          unawaited(controller.close());
        },
        onCancel: () {
          cancellationToken.cancel();
          if (!requestCancelled.isCompleted) requestCancelled.complete();
        },
      );
      return controller.stream;
    }
    return _ordinaryStream(cancellationToken);
  }

  TokenStream _ordinaryStream(CancellationToken cancellationToken) async* {
    if (emitIncomplete) {
      // No punctuation: the unfinished reply is buffered until a valid
      // terminal marker, and must never be flushed on error or cancellation.
      yield InferenceResponse.token(text: incompleteText);
      if (secondIncompleteText != null) {
        yield InferenceResponse.token(text: secondIncompleteText!);
      }
      if (!partialDelivered.isCompleted) partialDelivered.complete();
      if (blockAfterPartial) await releasePartial.future;
      if (emitFailedTerminal && !cancellationToken.isCancelled) {
        yield const InferenceResponse(
          text: 'Incompleta',
          timestamp: 0,
          isFinal: true,
          terminalState: InferenceTerminalState.failed,
        );
      }
      return;
    }
    final tokens = successfulTokens ?? ['Risposta.'];
    for (final token in tokens) {
      yield InferenceResponse.token(text: token);
    }
    yield InferenceResponse.finalChunk(
        text: terminalText, tokensGenerated: tokens.length);
    if (!terminalDelivered.isCompleted) terminalDelivered.complete();
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Repository implements LocalAiRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeAudioStream implements AudioStream {
  int initResult = 0;
  int pushResult = 0;
  int pushes = 0;
  int successfulPushes = 0;
  final pushSizes = <int>[];
  final queuedPushResults = <int>[];
  final firstPush = Completer<void>();
  @override
  int init({
    int bufferMilliSec = 3000,
    int waitingBufferMilliSec = 100,
    int channels = 1,
    int sampleRate = 44100,
    bool fadeOnExhaust = false,
  }) => initResult;
  @override
  int push(Float32List buf) {
    pushes++;
    pushSizes.add(buf.length);
    if (!firstPush.isCompleted) firstPush.complete();
    final result = queuedPushResults.isEmpty
        ? pushResult : queuedPushResults.removeAt(0);
    if (result == 0) successfulPushes++;
    return result;
  }
  @override
  void uninit() {}
  @override
  void resume() {}
  @override
  void resetStat() {}
  @override
  AudioStreamStat stat() => AudioStreamStat.empty();
}
