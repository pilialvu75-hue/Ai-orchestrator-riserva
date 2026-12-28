import 'dart:async';

import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/stt_language_prompt.dart';
import 'package:ai_orchestrator/core/voice/voice_input_service.dart';
import 'package:ai_orchestrator/features/voice/presentation/widgets/voice_input_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _UnusedVoiceEngine implements VoiceEngine {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVoiceInputService extends VoiceInputService {
  _FakeVoiceInputService() : super(engine: _UnusedVoiceEngine());

  VoiceRecognitionResultCallback? callback;
  bool listening = false;
  int stopCalls = 0;
  bool rejectLanguage = false;
  Completer<void>? startGate;
  int _epoch = 0;

  @override
  bool get isListening => listening;

  @override
  Future<void> startListening({
    required VoiceRecognitionResultCallback onResult,
    String localeId = 'it-IT',
  }) async {
    final epoch = ++_epoch;
    final gate = startGate;
    if (gate != null) await gate.future;
    if (epoch != _epoch) return;
    if (rejectLanguage) {
      throw const SttLanguageConfigurationException('Lingua non verificabile.');
    }
    listening = true;
    callback = onResult;
  }

  @override
  Future<void> stopListening() async {
    _epoch++;
    stopCalls++;
    listening = false;
  }
}

void main() {
  testWidgets('explicit ASR language failure is visible without recording',
      (tester) async {
    final input = _FakeVoiceInputService()..rejectLanguage = true;
    var stopped = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: VoiceInputButton(
        voiceInputService: input,
        onResult: (_, __) {},
        onRecordingStopped: () => stopped++,
      )),
    ));
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Lingua non verificabile.'), findsOneWidget);
    expect(input.listening, isFalse);
    expect(input.callback, isNull);
    expect(stopped, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('final dictation tears down native recorder after callback',
      (tester) async {
    final input = _FakeVoiceInputService();
    final received = <String>[];
    var stopped = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: VoiceInputButton(
          voiceInputService: input,
          onResult: (text, isFinal) => received.add('$text:$isFinal'),
          onRecordingStopped: () => stopped++,
        ),
      ),
    ));

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(input.listening, isTrue);
    input.callback!.call('Frase dettata', true);
    // Teardown happens in the next event turn, after Sherpa's onResult
    // callback has unwound and native recognizer.reset has returned.
    await tester.pump(const Duration(milliseconds: 10));
    expect(input.stopCalls, 1);
    expect(input.listening, isFalse);
    expect(received, ['Frase dettata:true']);
    expect(stopped, 1);
  });

  testWidgets('second mic tap cancels pending initialization without late capture',
      (tester) async {
    final input = _FakeVoiceInputService()..startGate = Completer<void>();
    var stopped = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: VoiceInputButton(
        voiceInputService: input,
        onResult: (_, __) {},
        onRecordingStopped: () => stopped++,
      )),
    ));
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(input.listening, isFalse);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(input.stopCalls, 1);
    input.startGate!.complete();
    await tester.pump();
    expect(input.listening, isFalse);
    expect(stopped, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving chat during pending initialization requests Stop',
      (tester) async {
    final input = _FakeVoiceInputService()..startGate = Completer<void>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: VoiceInputButton(
        voiceInputService: input,
        onResult: (_, __) {},
      )),
    ));
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(input.listening, isFalse);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Text('Another route')),
    ));
    await tester.pump();
    expect(input.stopCalls, 1);
    input.startGate!.complete();
    await tester.pump();
    expect(input.listening, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving chat during recording closes the microphone',
      (tester) async {
    final input = _FakeVoiceInputService();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: VoiceInputButton(
        voiceInputService: input,
        onResult: (_, __) {},
      )),
    ));
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    expect(input.listening, isTrue);

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Text('Another route')),
    ));
    await tester.pump();
    expect(input.stopCalls, 1);
    expect(input.listening, isFalse);
  });
}
