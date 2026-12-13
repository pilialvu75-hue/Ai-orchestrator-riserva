import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/core/voice/live_voice_phase.dart';
import 'package:ai_orchestrator/core/voice/voice_loop_manager.dart';
import 'package:ai_orchestrator/core/voice/voice_model_downloader.dart';
import 'package:ai_orchestrator/presentation/chat/components/live_voice_overlay.dart';

import 'package:ai_orchestrator/core/voice/isolated_kokoro_voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/read_aloud_transport.dart';

void main() {
  const assets = <String, String>{
    'model': '/test/model.onnx',
    'voices': '/test/voices.bin',
    'tokens': '/test/tokens.txt',
    'data': '/test/espeak-ng-data',
  };


  test('Live opens input without checking optional voice synthesis assets', () async {
    var optionalAssetChecks = 0;
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () async {
        optionalAssetChecks++;
        throw StateError('Optional TTS unavailable');
      },
      audioSink: _FakeReadAloudSink(),
    );
    final status = await initializeLiveVoiceInput(engine);
    expect(status.readyForInput, isTrue);
    expect(optionalAssetChecks, 0);
    await engine.dispose();
  });

  test('Live asset repair is independent of TTS and requires confirmed ASR files', () {
    final status = _FakeVoiceEngine().status.copyWith(
      offlineAsrAvailable: false,
      offlineTtsAvailable: true,
      sttAssetsMissing: true,
    );
    expect(status.readyForInput, isFalse);
    expect(status.canRecoverLiveInputAssets, isTrue);
    expect(status.copyWith(microphonePermissionGranted: false)
        .canRecoverLiveInputAssets, isFalse);
    expect(status.copyWith(nativeLibrariesLoaded: false)
        .canRecoverLiveInputAssets, isFalse);
    expect(status.copyWith(sttAssetsMissing: false)
        .canRecoverLiveInputAssets, isFalse);
  });

  testWidgets('opening Live recovers ASR alone, then starts the listening loop',
      (tester) async {
    final delegate = _FakeVoiceEngine();
    final ready = delegate.status;
    delegate.status = ready.copyWith(
      offlineAsrAvailable: false,
      offlineTtsAvailable: true,
      initialized: false,
      sttAssetsMissing: true,
    );
    final engine = IsolatedKokoroVoiceEngine(
      delegate: delegate,
      assetsProvider: () async => throw StateError('Optional output lookup'),
      audioSink: _FakeReadAloudSink(),
    );
    final loop = _LiveLoopFake();
    final downloader = _RecognitionOnlyDownloader(() => delegate.status = ready);
    await tester.pumpWidget(MaterialApp(home: LiveVoiceOverlay(
      voiceLoopManager: loop, voiceEngine: engine, voiceModelDownloader: downloader,
    )));
    await tester.pump();
    expect(downloader.recognitionDownloads, 1);
    expect(loop.starts, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await engine.dispose();
  });

  testWidgets('opening Live reports a denied microphone without a download',
      (tester) async {
    final delegate = _FakeVoiceEngine();
    delegate.status = delegate.status.copyWith(
      microphonePermissionGranted: false, audioSessionReady: false,
      offlineAsrAvailable: false, sttAssetsMissing: true,
    );
    final loop = _LiveLoopFake();
    final downloader = _RecognitionOnlyDownloader(() => fail('must not download'));
    await tester.pumpWidget(MaterialApp(home: LiveVoiceOverlay(
      voiceLoopManager: loop, voiceEngine: delegate, voiceModelDownloader: downloader,
    )));
    await tester.pump();
    expect(find.text('Live richiede il permesso di usare il microfono.'), findsOneWidget);
    expect(downloader.recognitionDownloads, 0);
    expect(loop.starts, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  test('native PCM prepare failure releases service and permits replay',
      () async {
    final sink = _FakeReadAloudSink()..failBegin = true;
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (_) async => KokoroTtsGeneratedAudio(
        samples: Float32List.fromList(<double>[0.2]),
        sampleRate: 24000,
      ),
    );

    engine.beginLiveSpeechSequence();
    await expectLater(
      engine.speak('Preparazione audio non disponibile.'),
      throwsStateError,
    );
    expect(sink.beginCount, 1);
    expect(sink.stopCount, 1, reason: 'Failed prepare must clean service');
    expect(sink.pushCount, 0);
    expect(sink.finishCount, 0);

    await engine.endLiveSpeechSequence(completed: false);
    sink.failBegin = false;
    await engine.speak('Nuova lettura normale.');
    expect(sink.beginCount, 2);
    expect(sink.pushCount, 1);
    expect(sink.finishCount, 1);
    await engine.dispose();
  });

  test('Live Stop mid-synthesis discards old PCM and allows fresh replay',
      () async {
    final sink = _FakeReadAloudSink();
    final started = Completer<void>();
    final pending = Completer<KokoroTtsGeneratedAudio>();
    var calls = 0;
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (_) {
        calls++;
        if (calls == 1) {
          started.complete();
          return pending.future;
        }
        return Future.value(KokoroTtsGeneratedAudio(
          samples: Float32List.fromList(<double>[0.3]),
          sampleRate: 24000,
        ));
      },
    );
    engine.beginLiveSpeechSequence();
    final speaking = engine.speak('Primo testo in sintesi.');
    await started.future;
    await engine.stopSpeaking();
    pending.complete(KokoroTtsGeneratedAudio(
      samples: Float32List.fromList(<double>[0.9]),
      sampleRate: 24000,
    ));
    await speaking;
    await engine.endLiveSpeechSequence(completed: false);
    expect(sink.pushCount, 0, reason: 'Stale Live PCM must be discarded');
    expect(sink.stopCount, 1);
    expect(sink.finishCount, 0);
    await engine.speak('Seconda lettura.');
    expect(sink.beginCount, 2);
    expect(sink.pushCount, 1);
    expect(sink.finishCount, 1);
    await engine.dispose();
  });

  test('Live multi-chunk output stays in one native PCM timeline', () async {
    final sink = _FakeReadAloudSink();
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () async => assets,
      languageCode: () => 'it',
      audioSink: sink,
      generationRunner: (_) async => KokoroTtsGeneratedAudio(
        samples: Float32List.fromList(<double>[0.1, -0.1]),
        sampleRate: 24000,
      ),
    );
    engine.beginLiveSpeechSequence();
    await engine.speak('Prima frase.');
    await engine.speak('Seconda frase.');
    expect(sink.beginCount, 1, reason: 'Live must not erase previous PCM');
    expect(sink.pushCount, 2);
    expect(sink.finishCount, 0, reason: 'Only the final Live chunk finishes');
    await engine.endLiveSpeechSequence(completed: true);
    expect(sink.finishCount, 1);
    await engine.speak('Lettura di un normale messaggio.');
    expect(sink.beginCount, 2, reason: 'Normal read-aloud starts fresh');
    expect(sink.finishCount, 2);
    await engine.dispose();
  });

  test('aborted Live output stops native PCM and keeps next replay clean',
      () async {
    final sink = _FakeReadAloudSink();
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (_) async => KokoroTtsGeneratedAudio(
        samples: Float32List.fromList(<double>[0.2]),
        sampleRate: 24000,
      ),
    );
    engine.beginLiveSpeechSequence();
    await engine.speak('Risposta interrotta.');
    await engine.endLiveSpeechSequence(completed: false);
    expect(sink.stopCount, 1);
    expect(sink.finishCount, 0);
    await engine.speak('Nuova lettura normale.');
    expect(sink.beginCount, 2);
    expect(sink.finishCount, 1);
    await engine.dispose();
  });

  test('plays the first phrase before the next synthesis finishes', () async {
    final sink = _FakeTtsAudioSink();
    final secondStarted = Completer<void>();
    final second = Completer<KokoroTtsGeneratedAudio>();
    final requests = <KokoroTtsGenerationRequest>[];
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      languageCode: () => 'it',
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (request) async {
        requests.add(request);
        if (requests.length == 2) {
          secondStarted.complete();
          return second.future;
        }
        return KokoroTtsGeneratedAudio(
          samples: Float32List.fromList([0.1, -0.1]), sampleRate: 24000);
      },
    );
    final speaking = engine.speak('Bonjour, comment allez-vous? Voici votre réponse.');
    await secondStarted.future;
    expect(sink.pushCount, 1);
    expect(requests.map((r) => r.lang), everyElement('fr'));
    expect(requests.map((r) => r.sid), everyElement(30));
    await engine.stopSpeaking();
    second.complete(KokoroTtsGeneratedAudio(
      samples: Float32List.fromList([0.2]), sampleRate: 24000));
    await speaking;
    expect(sink.pushCount, 1);
    await engine.dispose();
  });

  test('routes Kokoro generation through injected background runner', () async {
    final delegate = _FakeVoiceEngine();
    final sink = _FakeTtsAudioSink();
    KokoroTtsGenerationRequest? captured;

    final engine = IsolatedKokoroVoiceEngine(
      delegate: delegate,
      languageCode: () => 'it-IT',
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (request) async {
        captured = request;
        return KokoroTtsGeneratedAudio(
          samples: Float32List.fromList(<double>[0.1, -0.1, 0.0]),
          sampleRate: 22050,
        );
      },
    );

    await engine.speak('  Ciao Roberto  ');

    expect(delegate.speakCalls, 0);
    expect(captured, isNotNull);
    expect(captured!.text, 'Ciao Roberto');
    expect(captured!.lang, 'it');
    expect(captured!.sid, 35);
    expect(captured!.speed, 1.0);
    expect(captured!.modelPath, assets['model']);
    expect(sink.pushCount, 1);
    expect(sink.lastSampleRate, 22050);
    expect(sink.lastSamples, hasLength(3));
  });

  test('does not start a second Kokoro generation while one is active', () async {
    final delegate = _FakeVoiceEngine();
    final sink = _FakeTtsAudioSink();
    final started = Completer<void>();
    final finish = Completer<KokoroTtsGeneratedAudio>();
    var runnerCalls = 0;

    final engine = IsolatedKokoroVoiceEngine(
      delegate: delegate,
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (request) {
        runnerCalls++;
        if (!started.isCompleted) started.complete();
        return finish.future;
      },
    );

    final first = engine.speak('prima richiesta');
    await started.future;

    await engine.speak('seconda richiesta');
    expect(runnerCalls, 1);

    finish.complete(
      KokoroTtsGeneratedAudio(
        samples: Float32List.fromList(<double>[0.1, 0.2]),
        sampleRate: 22050,
      ),
    );
    await first;

    expect(sink.pushCount, 1);
  });

  test('Stop followed immediately by Replay retains the new request', () async {
    final started = Completer<void>();
    final oldResult = Completer<KokoroTtsGeneratedAudio>();
    final received = <String>[];
    final sink = _FakeTtsAudioSink();

    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (request) {
        received.add(request.text);
        if (received.length == 1) {
          started.complete();
          return oldResult.future;
        }
        return Future.value(KokoroTtsGeneratedAudio(
          samples: Float32List.fromList([0.3, -0.3]),
          sampleRate: 24000,
        ));
      },
    );

    final first = engine.speak('Prima risposta');
    await started.future;
    await engine.stopSpeaking();
    final replay = engine.speak('Seconda risposta');

    // The new reading is queued, not discarded or launched while the old
    // native worker still owns its model context.
    expect(received, ['Prima risposta']);
    oldResult.complete(KokoroTtsGeneratedAudio(
      samples: Float32List.fromList([0.1, -0.1]),
      sampleRate: 24000,
    ));
    await Future.wait([first, replay]);

    expect(received, ['Prima risposta', 'Seconda risposta']);
    expect(sink.pushCount, 1); // stale PCM never reaches the player.
    expect(sink.lastSamples, hasLength(2));
    expect(sink.lastSamples!.first, closeTo(0.3, 0.001));
    await engine.dispose();
  });

  test('only latest queued reading survives multiple rapid taps after Stop',
      () async {
    final started = Completer<void>();
    final oldResult = Completer<KokoroTtsGeneratedAudio>();
    final received = <String>[];
    final sink = _FakeTtsAudioSink();
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (request) {
        received.add(request.text);
        if (received.length == 1) {
          started.complete();
          return oldResult.future;
        }
        return Future.value(KokoroTtsGeneratedAudio(
          samples: Float32List.fromList([0.4]),
          sampleRate: 24000,
        ));
      },
    );
    final first = engine.speak('Vecchio testo');
    await started.future;
    await engine.stopSpeaking();
    final superseded = engine.speak('Messaggio intermedio');
    final latest = engine.speak('Messaggio finale');
    oldResult.complete(KokoroTtsGeneratedAudio(
      samples: Float32List.fromList([0.1]),
      sampleRate: 24000,
    ));
    await Future.wait([first, superseded, latest]);
    expect(received, ['Vecchio testo', 'Messaggio finale']);
    expect(sink.pushCount, 1);
    await engine.dispose();
  });

  test('stop invalidates audio returned later by the worker', () async {
    final delegate = _FakeVoiceEngine();
    final sink = _FakeTtsAudioSink();
    final started = Completer<void>();
    final finish = Completer<KokoroTtsGeneratedAudio>();

    final engine = IsolatedKokoroVoiceEngine(
      delegate: delegate,
      assetsProvider: () async => assets,
      audioSink: sink,
      generationRunner: (request) {
        if (!started.isCompleted) started.complete();
        return finish.future;
      },
    );

    final speaking = engine.speak('testo lungo');
    await started.future;

    await engine.stopSpeaking();
    expect(sink.stopCount, 1);

    finish.complete(
      KokoroTtsGeneratedAudio(
        samples: Float32List.fromList(<double>[0.1, 0.2]),
        sampleRate: 22050,
      ),
    );
    await speaking;

    expect(sink.pushCount, 0);
  });

  test('rapid taps during asset preparation launch only one worker', () async {
    final prepared = Completer<Map<String, String>?>();
    var runnerCalls = 0;
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () => prepared.future,
      audioSink: _FakeTtsAudioSink(),
      generationRunner: (_) async {
        runnerCalls++;
        return KokoroTtsGeneratedAudio(
          samples: Float32List.fromList([0.1, -0.1]), sampleRate: 24000,
        );
      },
    );
    final first = engine.speak('prima');
    await engine.speak('seconda');
    prepared.complete(assets);
    await first;
    expect(runnerCalls, 1);
  });

  test('stop during preparation prevents synthesis and allows the next tap', () async {
    final prepared = Completer<Map<String, String>?>();
    var runnerCalls = 0;
    final sink = _FakeTtsAudioSink();
    final engine = IsolatedKokoroVoiceEngine(
      delegate: _FakeVoiceEngine(),
      assetsProvider: () => prepared.future,
      audioSink: sink,
      generationRunner: (_) async {
        runnerCalls++;
        return KokoroTtsGeneratedAudio(
          samples: Float32List.fromList([0.1, -0.1]), sampleRate: 24000,
        );
      },
    );
    final first = engine.speak('annulla questa');
    await engine.stopSpeaking();
    prepared.complete(assets);
    await first;
    expect(runnerCalls, 0);
    expect(sink.pushCount, 0);
    await engine.speak('nuova lettura');
    expect(runnerCalls, 1);
    expect(sink.pushCount, 1);
  });

  test('inspect exposes Kokoro output readiness without native TTS init', () async {
    final delegate = _FakeVoiceEngine();
    final engine = IsolatedKokoroVoiceEngine(
      delegate: delegate,
      assetsProvider: () async => assets,
      audioSink: _FakeTtsAudioSink(),
      generationRunner: (request) async => KokoroTtsGeneratedAudio(
        samples: Float32List.fromList(<double>[0.1]),
        sampleRate: 22050,
      ),
    );

    final status = await engine.inspect();

    expect(status.speakerOutputReady, isTrue);
    expect(status.offlineTtsAvailable, isTrue);
    expect(delegate.speakCalls, 0);
  });
}

final class _FakeVoiceEngine implements VoiceEngine {
  int speakCalls = 0;
  bool listening = false;
  bool speaking = false;

  VoiceEngineStatus status = const VoiceEngineStatus(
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
  bool get isListening => listening;

  @override
  bool get isSpeaking => speaking;

  @override
  Future<VoiceEngineStatus> inspect() async => status;

  @override
  Future<VoiceEngineStatus> initialize() async => status;

  @override
  Future<void> startListening({
    required VoiceRecognitionResultCallback onResult,
    String localeId = 'it-IT',
  }) async {
    listening = true;
  }

  @override
  Future<void> stopListening() async {
    listening = false;
  }

  @override
  Future<void> speak(String text) async {
    speakCalls++;
    speaking = true;
  }

  @override
  Future<void> stopSpeaking() async {
    speaking = false;
  }

  @override
  Future<void> dispose() async {
    listening = false;
    speaking = false;
  }
}

final class _FakeTtsAudioSink implements TtsAudioSink {
  int pushCount = 0;
  int stopCount = 0;
  int disposeCount = 0;
  Float32List? lastSamples;
  int? lastSampleRate;

  @override
  bool get isPlaying => pushCount > 0 && stopCount == 0;

  @override
  void push(Float32List samples, int sampleRate) {
    pushCount++;
    lastSamples = samples;
    lastSampleRate = sampleRate;
  }

  @override
  void stop() {
    stopCount++;
  }

  @override
  void dispose() {
    disposeCount++;
  }
}



final class _FakeReadAloudSink implements TtsAudioSink, ReadAloudSink {
  bool failBegin = false;
  int beginCount = 0;
  int finishCount = 0;
  int stopCount = 0;
  int pushCount = 0;

  @override
  bool get isPlaying => false;
  @override
  ReadAloudSnapshot get snapshot => const ReadAloudSnapshot(supported: true);
  @override
  Future<void> beginReadAloud() async {
    beginCount++;
    if (failBegin) throw StateError('prepare failed');
  }
  @override
  Future<void> finishReadAloud() async { finishCount++; }
  @override
  Future<void> stopReadAloud() async { stopCount++; }
  @override
  Future<ReadAloudSnapshot> refreshReadAloud() async => snapshot;
  @override
  Future<void> pauseReadAloud() async {}
  @override
  Future<void> resumeReadAloud() async {}
  @override
  Future<void> seekReadAloud(Duration position) async {}
  @override
  Future<void> skipReadAloud(Duration offset) async {}
  @override
  void push(Float32List samples, int sampleRate) { pushCount++; }
  @override
  void stop() { stopCount++; }
  @override
  void dispose() {}
}


class _LiveLoopFake implements VoiceLoopManager {
  final Completer<void> _ended = Completer<void>();
  int starts = 0;

  @override
  bool get isSessionActive => starts > 0 && !_ended.isCompleted;

  @override
  LiveVoicePhase get phase =>
      isSessionActive ? LiveVoicePhase.listening : LiveVoicePhase.idle;

  @override
  Future<void> startLiveSession({
    String? modelPath,
    String? modelId,
    String? systemPrompt,
    Future<void> Function(String)? onUserTranscript,
    Future<void> Function(String)? onAssistantTranscript,
    void Function(String, bool)? onSubtitle,
    void Function(String)? onError,
    void Function(LiveVoicePhase)? onPhase,
  }) {
    starts++;
    onPhase?.call(phase);
    return _ended.future;
  }

  @override
  Future<void> stopLiveSession() async {
    if (!_ended.isCompleted) _ended.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecognitionOnlyDownloader implements VoiceModelDownloader {
  _RecognitionOnlyDownloader(this.onDownload);
  final void Function() onDownload;
  int recognitionDownloads = 0;

  @override
  Future<bool> checkAndRequestPermissions() async => true;

  @override
  Future<void> downloadRecognitionModel({
    required Function(double) onProgress,
  }) async {
    recognitionDownloads++;
    onProgress(0.5);
    onDownload();
    onProgress(1);
  }

  @override
  Future<void> downloadModels({required Function(double) onProgress}) async {
    fail('Live startup must not fetch the output voice');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
