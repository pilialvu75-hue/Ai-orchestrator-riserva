export 'package:ai_orchestrator/core/voice/read_aloud_transport.dart' show TtsAudioSink;
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:ai_orchestrator/core/voice/voice_tts_preference.dart';

import 'package:ai_orchestrator/core/voice/android_pcm_tts_audio_sink.dart';
import 'package:ai_orchestrator/core/voice/read_aloud_transport.dart';
import 'package:ai_orchestrator/core/voice/live_speech_sequence.dart';

import 'package:ai_orchestrator/core/voice/kokoro_worker.dart';
import 'package:ai_orchestrator/core/voice/tts_text_plan.dart';

import 'package:flutter/foundation.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/voice/audio_stream_player.dart';
import 'package:ai_orchestrator/core/voice/kokoro_assets.dart';
import 'package:ai_orchestrator/core/voice/pcm_validation.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';

/// Plain-data request passed to the background Kokoro isolate.
final class KokoroTtsGenerationRequest {
  const KokoroTtsGenerationRequest({
    required this.modelPath,
    required this.voicesPath,
    required this.tokensPath,
    required this.dataDir,
    required this.lang,
    required this.sid,
    required this.speed,
    required this.text,
  });

  final String modelPath;
  final String voicesPath;
  final String tokensPath;
  final String dataDir;
  final String lang;
  final int sid;
  final double speed;
  final String text;

  Map<String, Object?> toMessage() => <String, Object?>{
        'modelPath': modelPath,
        'voicesPath': voicesPath,
        'tokensPath': tokensPath,
        'dataDir': dataDir,
        'lang': lang,
        'sid': sid,
        'speed': speed,
        'text': text,
      };
}

final class KokoroTtsGeneratedAudio {
  const KokoroTtsGeneratedAudio({
    required this.samples,
    required this.sampleRate,
  });

  final Float32List samples;
  final int sampleRate;
}

typedef KokoroTtsGenerationRunner = Future<KokoroTtsGeneratedAudio> Function(
  KokoroTtsGenerationRequest request,
);

typedef KokoroAssetsProvider = Future<Map<String, String>?> Function();

/// Audio sink for isolated Kokoro output.
///
/// [AudioStreamPlayer.stop] deliberately invalidates its current native
/// playback generation and leaves that instance stopped. Recreate the player
/// after every explicit stop so a later TTS request starts from a fresh native
/// lifecycle instead of inheriting a permanently stopped player.
final class AudioStreamTtsAudioSink implements TtsAudioSink {
  AudioStreamTtsAudioSink({AudioStreamPlayer Function()? playerFactory})
      : _playerFactory = playerFactory ?? AudioStreamPlayer.new,
        _player = (playerFactory ?? AudioStreamPlayer.new)();

  final AudioStreamPlayer Function() _playerFactory;
  AudioStreamPlayer _player;
  bool _disposed = false;

  @override
  bool get isPlaying => !_disposed && _player.isPlaying;

  @override
  void push(Float32List samples, int sampleRate) {
    if (_disposed) return;
    _player.push(samples, sampleRate);
  }

  void pushForLive(Float32List samples, int sampleRate,
      void Function() onSubmissionFailure) {
    if (_disposed) return;
    _player.push(samples, sampleRate,
        onSubmissionFailure: onSubmissionFailure);
  }

  @override
  void stop() {
    if (_disposed) return;

    final previous = _player;
    previous.stop();
    previous.dispose();
    _player = _playerFactory();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _player.dispose();
  }
}

/// VoiceEngine decorator that keeps STT on the existing Sherpa engine while
/// running Kokoro model creation and synthesis outside the UI isolate.
///
/// sherpa_onnx 1.13.x exposes synchronous Dart TTS generation. Calling that
/// API from the UI isolate can therefore make Android report an ANR while a
/// long sentence is being synthesized. This decorator moves the complete
/// native TTS ownership lifecycle into a reusable owner isolate:
///
///   init bindings -> create OfflineTts -> generate phrases -> free when idle
///
/// No native pointer crosses an isolate boundary. Only paths, generation
/// options and the generated Float32 PCM are transferred.
final class IsolatedKokoroVoiceEngine
    with RuntimeEventEmitter
    implements VoiceEngine, ReadAloudVoiceEngine, ReadAloudResumeTarget, VoiceRecognitionMemoryReclaimer, LiveSpeechSequenceEngine,
        LiveSpeechOutputFailureSource {
  IsolatedKokoroVoiceEngine({
    required VoiceEngine delegate,
    String Function()? languageCode,
    KokoroTtsGenerationRunner? generationRunner,
    KokoroAssetsProvider? assetsProvider,
    TtsAudioSink? audioSink,
  })  : _delegate = delegate,
        _languageCode = languageCode ?? (() => 'it'),
        _generationRunner =
            generationRunner,
        _assetsProvider = assetsProvider ?? KokoroAssets.verifiedPaths,
        _audioSink = audioSink ??
            (!kIsWeb && defaultTargetPlatform == TargetPlatform.android
                ? AndroidPcmTtsAudioSink()
                : AudioStreamTtsAudioSink());

  static const String _tag = 'VOICE_ENGINE';

  final VoiceEngine _delegate;
  final String Function() _languageCode;
  final KokoroTtsGenerationRunner? _generationRunner;
  KokoroWorker? _worker;
  final KokoroAssetsProvider _assetsProvider;
  final TtsAudioSink _audioSink;

  Future<KokoroTtsGeneratedAudio>? _generationInFlight;
  int _lifecycleGeneration = 0;
  bool _disposed = false;
  bool _requestBusy = false;
  int _activeRequestGeneration = -1;
  Completer<void>? _requestFinished;
  int _queuedRequestSequence = 0;
  bool _liveSequenceActive = false;
  bool _liveTimelinePrepared = false;
  int _liveSpeechSequenceId = 0;
  bool _liveOutputSubmissionFailed = false;

  @override
  bool get liveOutputSubmissionFailed => _liveOutputSubmissionFailed;

  bool _androidSpeaking = false;
  bool _usingSystemTts = false;

  @override
  void beginLiveSpeechSequence() {
    if (_disposed || _liveSequenceActive) {
      throw StateError('Live PCM sequence is unavailable or already active.');
    }
    _liveSequenceActive = true;
    _liveTimelinePrepared = false;
    _liveSpeechSequenceId++;
    _liveOutputSubmissionFailed = false;
    logEvent(_tag, '[LIVE_PCM_SEQUENCE_BEGIN]');
  }

  @override
  Future<void> endLiveSpeechSequence({required bool completed}) async {
    if (!_liveSequenceActive) return;
    _liveSequenceActive = false;
    final prepared = _liveTimelinePrepared;
    _liveTimelinePrepared = false;
    if (!prepared) return;
    if (completed && !_disposed) {
      await _readAloudSink?.finishReadAloud();
      logEvent(_tag, '[LIVE_PCM_SEQUENCE_COMPLETE]');
    } else {
      final sink = _readAloudSink;
      if (sink != null) {
        await sink.stopReadAloud();
      } else {
        _audioSink.stop();
      }
      logEvent(_tag, '[LIVE_PCM_SEQUENCE_ABORT]');
    }
  }


  /// Only forwards an explicit post-dictation handoff. Kokoro output and
  /// its worker remain untouched while the Sherpa ASR model is released.
  @override
  Future<bool> releaseRecognitionMemoryForInference() async {
    final delegate = _delegate;
    if (delegate is! VoiceRecognitionMemoryReclaimer) return false;
    return (delegate as VoiceRecognitionMemoryReclaimer)
        .releaseRecognitionMemoryForInference();
  }

  @override
  bool get isListening => _delegate.isListening;

  @override
  bool get isSpeaking => _androidSpeaking || _audioSink.isPlaying;

  ReadAloudSink? get _readAloudSink {
    final sink = _audioSink;
    return sink is ReadAloudSink ? sink as ReadAloudSink : null;
  }

  @override
  bool get supportsRealReadAloudControls => _readAloudSink != null && !_usingSystemTts;

  @override
  void setNextReadAloudPosition(Duration position) {
    final sink = _audioSink;
    if (sink is ReadAloudResumeTarget) {
      (sink as ReadAloudResumeTarget).setNextReadAloudPosition(position);
    }
  }

  @override
  ReadAloudSnapshot get readAloudSnapshot => _usingSystemTts
      ? const ReadAloudSnapshot()
      : _readAloudSink?.snapshot ?? const ReadAloudSnapshot();

  @override
  Future<void> pauseReadAloud() async {
    await _readAloudSink?.pauseReadAloud();
  }

  @override
  Future<void> resumeReadAloud() async {
    await _readAloudSink?.resumeReadAloud();
  }

  @override
  Future<void> seekReadAloud(Duration position) async {
    await _readAloudSink?.seekReadAloud(position);
  }

  @override
  Future<void> skipReadAloud(Duration offset) async {
    await _readAloudSink?.skipReadAloud(offset);
  }

  @override
  Future<ReadAloudSnapshot> refreshReadAloud() async =>
      await _readAloudSink?.refreshReadAloud() ?? const ReadAloudSnapshot();


  @override
  Future<VoiceEngineStatus> inspect() async {
    final base = await _delegate.inspect();
    if (_disposed) return base;

    final assets = await _assetsProvider();
    final androidSelected = await VoiceTtsPreference.read() == TtsBackend.androidSystem;
    final androidReady = androidSelected && await VoiceTtsPreference.hasOfflineVoice();
    return _withTtsAvailability(base, assets != null || androidReady);
  }

  @override
  Future<VoiceEngineStatus> initialize() async {
    final base = await _delegate.initialize();
    if (_disposed) return base;

    final assets = await _assetsProvider();
    return _withTtsAvailability(base, assets != null);
  }

  VoiceEngineStatus _withTtsAvailability(
    VoiceEngineStatus base,
    bool available,
  ) {
    return base.copyWith(
      speakerOutputReady: available,
      offlineTtsAvailable: available,
    );
  }

  @override
  Future<void> startListening({
    required VoiceRecognitionResultCallback onResult,
    String localeId = AppConstants.sttDefaultLocaleId,
  }) {
    return _delegate.startListening(
      onResult: onResult,
      localeId: localeId,
    );
  }

  @override
  Future<void> stopListening() => _delegate.stopListening();

  @override
  Future<void> speak(String text) async {
    final sanitized = text.trim();
    if (_disposed || sanitized.isEmpty) return;

    if (_requestBusy) {
      if (_activeRequestGeneration == _lifecycleGeneration) {
        // Repeated taps without an intervening Stop still do not launch
        // overlapping native Kokoro generation.
        logEvent(_tag, '[TTS_WORKER_BUSY] generation=$_lifecycleGeneration');
        return;
      }

      // A real Stop invalidated the older request, but its worker may still
      // be finishing a phrase. Never silently drop the next user-started
      // reading. Wait for that worker to drain before starting fresh PCM.
      final previous = _requestFinished;
      final generationAtTap = _lifecycleGeneration;
      final sequence = ++_queuedRequestSequence;
      if (previous != null) await previous.future;
      // If the user stopped again or tapped a newer message, this queued
      // request is obsolete. Only the latest queued request is admitted.
      if (_disposed ||
          generationAtTap != _lifecycleGeneration ||
          sequence != _queuedRequestSequence) {
        return;
      }
      if (_requestBusy) return;
    }

    // Acquire before the first await, including asset and delegate inspection.
    _requestBusy = true;
    final generation = _lifecycleGeneration;
    _activeRequestGeneration = generation;
    final finished = Completer<void>();
    _requestFinished = finished;
    try {
      // Claim the request before any asynchronous preference/platform access.
      // Both TTS backends share the same no-overlap and Stop/Replay contract.
      final backend = await VoiceTtsPreference.read();
      if (_disposed || generation != _lifecycleGeneration) return;
      _usingSystemTts = backend == TtsBackend.androidSystem;
      if (_usingSystemTts) {
        _androidSpeaking = true;
        try {
          final language = detectTtsLanguage(sanitized, _languageCode());
          final completed = await VoiceTtsPreference.channel.invokeMethod<bool>(
            'speak', <String, Object>{'text': sanitized, 'language': language},
          );
          if (completed != true && !_disposed &&
              generation == _lifecycleGeneration) {
            logEvent(_tag, '[TTS_FAIL] reason=android_system_not_completed');
            if (_liveSequenceActive) {
              throw StateError('La voce Android non ha completato la riproduzione Live.');
            }
          }
        } on PlatformException catch (error) {
          logEvent(_tag, '[TTS_FAIL] reason=android_system_${error.code}');
          rethrow;
        } finally {
          _androidSpeaking = false;
        }
      } else {
        await _speakRequest(sanitized, generation);
      }
    } finally {
      _requestBusy = false;
      _activeRequestGeneration = -1;
      if (identical(_requestFinished, finished)) _requestFinished = null;
      finished.complete();
    }
  }

  Future<void> _speakRequest(String sanitized, int generation) async {
    // A normal tap gets a fresh timeline; all Live chunks for the SAME
    // assistant response share one timeline until the manager calls end.
    final readAloud = _readAloudSink;
    final liveChunk = _liveSequenceActive;
    var completed = false;
    try {
    // Native prepare may throw after creating a partial playback service.
    // It must run INSIDE the cleanup guard even on the very first chunk.
    if (!liveChunk || !_liveTimelinePrepared) {
      await readAloud?.beginReadAloud();
      if (_disposed || generation != _lifecycleGeneration) return;
      if (liveChunk && _liveSequenceActive) _liveTimelinePrepared = true;
    }
    final preparation = Stopwatch()..start();
    final assets = await _assetsProvider();
    logEvent(_tag, '[TTS_PREPARE_TIMING] asset_ms=${preparation.elapsedMilliseconds}');
    if (_disposed || generation != _lifecycleGeneration) return;

    if (assets == null) {
      logEvent(
        _tag,
        '[TTS_BLOCKED] engine unavailable',
      );
      // Live must not report a silent chunk as successful. The loop's
      // existing error callback stops the turn and exposes the failure.
      if (liveChunk) {
        throw StateError('Risorse vocali Kokoro mancanti o non valide.');
      }
      return;
    }

    final baseStatus = await _delegate.inspect();
    if (_disposed || generation != _lifecycleGeneration) return;

    final speed = baseStatus.speechRate;
    if (!speed.isFinite || speed <= 0) {
      logEvent(_tag, '[TTS_FAIL] invalid_speech_rate');
      throw StateError('Invalid TTS speech rate.');
    }

    final defaultLang = detectTtsLanguage(sanitized, _languageCode());
    final phrases = ttsPhrases(sanitized);
    for (var index = 0; index < phrases.length; index++) {
      if (_disposed || generation != _lifecycleGeneration) return;
      await _speakPhrase(phrases[index], assets, speed,
          detectTtsLanguage(phrases[index], defaultLang), generation, index);
    }
    if (!_disposed && generation == _lifecycleGeneration) {
      // The Live manager finishes the native PCM timeline ONLY after all
      // streamed chunks have been appended, never after an individual chunk.
      if (!liveChunk) await readAloud?.finishReadAloud();
      completed = true;
    }
    } finally {
      // If assets are missing or a later phrase fails, never leave a
      // user-started Android mediaPlayback foreground service orphaned.
      // When another request stopped us, its stopReadAloud owns cleanup.
      if (!completed && !_disposed && generation == _lifecycleGeneration) {
        // A failed chunk invalidates the whole Live sequence.
        _liveSequenceActive = false;
        _liveTimelinePrepared = false;
        try {
          await readAloud?.stopReadAloud();
        } catch (error) {
          logEvent(_tag, '[TTS_STOP_WARN] background_audio_cleanup_failed');
        }
      }
    }
  }

  Future<void> _speakPhrase(String sanitized, Map<String, String> assets,
      double speed, String lang, int generation, int index) async {
    // IDs belong to the pinned official Kokoro v1.0 bundle:
    // Sara (IT), Siwis (FR), Heart (EN).
    final sid = lang == 'it' ? 35 : (lang == 'fr' ? 30 : 3);

    final request = KokoroTtsGenerationRequest(
      modelPath: assets['model']!,
      voicesPath: assets['voices']!,
      tokensPath: assets['tokens']!,
      dataDir: assets['data']!,
      lang: lang,
      sid: sid,
      speed: speed,
      text: sanitized,
    );

    logEvent(
      _tag,
      '[TTS_GENERATE_BEGIN] family=kokoro lang=$lang sid=$sid '
      'speed=$speed chars=${sanitized.length} phrase=$index',
    );
    logEvent(
      _tag,
      '[TTS_WORKER_BEGIN] generation=$generation',
    );

    final future = (_generationRunner ?? _runWarm)(request);
    _generationInFlight = future;

    var failureReason = 'worker_failed';
    try {
      final audio = await future;

      if (_disposed || generation != _lifecycleGeneration) {
        logEvent(
          _tag,
          '[TTS_WORKER_DISCARDED] generation=$generation',
        );
        return;
      }

      failureReason = audio.samples.any((sample) => !sample.isFinite)
          ? 'non_finite_pcm' : 'invalid_pcm';
      validatePcm(audio.samples, audio.sampleRate);
      failureReason = 'playback_failed';

      logEvent(
        _tag,
        '[TTS_WORKER_READY] generation=$generation',
      );
      logEvent(
        _tag,
        '[TTS_AUDIO_READY] '
        'samples=${audio.samples.length} '
        'sampleRate=${audio.sampleRate}',
      );

      final sink = _audioSink;
      if (_liveSequenceActive && sink is AudioStreamTtsAudioSink) {
        final sequence = _liveSpeechSequenceId;
        sink.pushForLive(audio.samples, audio.sampleRate, () {
          // The manager closes the synthesis sequence BEFORE waiting for the
          // native queue. A late submission failure still belongs to that
          // answer, never to a later sequence or cancelled generation.
          if (!_disposed && generation == _lifecycleGeneration &&
              sequence == _liveSpeechSequenceId) {
            _liveOutputSubmissionFailed = true;
            logEvent(_tag, '[LIVE_PCM_SUBMISSION_FAILED]');
          }
        });
      } else {
        sink.push(audio.samples, audio.sampleRate);
      }
    } on Object {
      logEvent(
        _tag,
        '[TTS_FAIL] reason=$failureReason',
      );
      rethrow;
    } finally {
      if (identical(_generationInFlight, future)) {
        _generationInFlight = null;
      }
    }
  }

  Future<KokoroTtsGeneratedAudio> _runWarm(
      KokoroTtsGenerationRequest request) async {
    if (_worker == null || _worker!.isClosed) _worker = KokoroWorker();
    final result = await _worker!.generate(request.toMessage());
    logEvent(_tag, '[TTS_TIMING] reused=${result['reused']} '
        'load_ms=${result['loadMs']} synthesis_ms=${result['synthesisMs']}');
    return KokoroTtsGeneratedAudio(
      samples: result['samples'] as Float32List,
      sampleRate: result['sampleRate'] as int,
    );
  }

  @override
  Future<void> stopSpeaking() async {
    _lifecycleGeneration++;
    _liveSequenceActive = false;
    _liveTimelinePrepared = false;
    _liveOutputSubmissionFailed = false;
    if (_usingSystemTts && !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      try {
        await VoiceTtsPreference.channel.invokeMethod<bool>('stop');
      } on PlatformException { /* Optional Android system voice. */ }
      on MissingPluginException { /* Unsupported older engine. */ }
      _androidSpeaking = false;
    }

    try {
      final readAloud = _readAloudSink;
      if (readAloud != null) {
        await readAloud.stopReadAloud();
      } else {
        _audioSink.stop();
      }
    } on Object {
      logEvent(_tag, '[TTS_STOP_WARN] isolated_audio_sink_failed');
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;

    _disposed = true;
    _lifecycleGeneration++;
    _liveSequenceActive = false;
    _liveTimelinePrepared = false;
    _worker?.close();
    _worker = null;

    try {
      _audioSink.dispose();
    } on Object {
      logEvent(_tag, '[TTS_FREE_WARN] isolated_audio_sink_failed');
    }

    await _delegate.dispose();
  }
}

/// Runs one complete Kokoro synthesis request in a background isolate.
///
/// Each compute invocation owns its native Sherpa state. The native TTS
/// object is always freed in the same isolate that created it. This is more
/// conservative than transferring FFI-backed objects across isolates and is
/// intentionally chosen as the first ANR-containment step.
Future<KokoroTtsGeneratedAudio> runKokoroTtsGenerationInBackground(
  KokoroTtsGenerationRequest request,
) async {
  final result = await compute<Map<String, Object?>, Map<String, Object?>>(
    _generateKokoroTtsInIsolate,
    request.toMessage(),
    debugLabel: 'kokoro-tts-generation',
  );

  final samples = result['samples'];
  final sampleRate = result['sampleRate'];

  if (samples is! Float32List || sampleRate is! int) {
    throw StateError('Kokoro worker returned an invalid audio payload.');
  }

  return KokoroTtsGeneratedAudio(
    samples: samples,
    sampleRate: sampleRate,
  );
}

Map<String, Object?> _generateKokoroTtsInIsolate(
  Map<String, Object?> message,
) {
  final modelPath = message['modelPath'] as String;
  final voicesPath = message['voicesPath'] as String;
  final tokensPath = message['tokensPath'] as String;
  final dataDir = message['dataDir'] as String;
  final lang = message['lang'] as String;
  final sid = message['sid'] as int;
  final speed = message['speed'] as double;
  final text = message['text'] as String;

  sherpa_onnx.initBindings();

  final config = sherpa_onnx.OfflineTtsConfig(
    model: sherpa_onnx.OfflineTtsModelConfig(
      kokoro: sherpa_onnx.OfflineTtsKokoroModelConfig(
        model: modelPath,
        voices: voicesPath,
        tokens: tokensPath,
        dataDir: dataDir,
        lang: 'it',
      ),
      numThreads: 1,
      debug: false,
      provider: 'cpu',
    ),
    maxNumSenetences: 1,
  );

  final tts = sherpa_onnx.OfflineTts(config);

  try {
    final audio = tts.generateWithConfig(
      text: text,
      config: sherpa_onnx.OfflineTtsGenerationConfig(
        sid: sid,
        speed: speed,
        extra: <String, Object>{'lang': lang},
      ),
    );

    return <String, Object?>{
      'samples': audio.samples,
      'sampleRate': audio.sampleRate,
    };
  } finally {
    tts.free();
  }
}

