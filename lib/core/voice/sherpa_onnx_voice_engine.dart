import 'pcm_validation.dart';
import 'stt_asset_inspection.dart';
import 'stt_language_prompt.dart';
import 'dart:async';
import 'dart:io';
import 'package:ai_orchestrator/core/voice/kokoro_assets.dart';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/storage/runtime_model_path_resolver.dart';
import 'package:ai_orchestrator/core/voice/audio_stream_player.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';

/// Request Android capture-side echo/noise processing without assuming it is
/// enabled or effective. This does NOT authorize barge-in until verified AEC
/// and VAD have been independently integrated and tested on device.
RecordConfig liveAsrRecordConfig({required bool isAndroid}) => RecordConfig(
  encoder: AudioEncoder.pcm16bits,
  sampleRate: 16000,
  numChannels: 1,
  echoCancel: isAndroid,
  noiseSuppress: isAndroid,
);

/// Separate construction-time profile for a controlled Windows endpoint trial.
/// The shipped/manual path stays standard. Changing a live singleton profile
/// would require a separately qualified recognizer ownership transition.
enum AsrEndpointProfile { standard, windowsRapidTrial }

/// Narrow preference-store contract used by production and deterministic
/// fixtures. SharedPreferences may optimistically mutate its memory cache.
class AsrEndpointPreferenceStore {
  const AsrEndpointPreferenceStore({
    required this.getString, required this.setString, required this.reload,
  });

  factory AsrEndpointPreferenceStore.fromPreferences(SharedPreferences preferences) =>
      AsrEndpointPreferenceStore(
        getString: preferences.getString,
        setString: preferences.setString,
        reload: preferences.reload,
      );

  final String? Function(String key) getString;
  final Future<bool> Function(String key, String value) setString;
  final Future<void> Function() reload;
}

/// A failed write never asserts that the attempted cached value was saved.
/// A null profile means the authoritative preference could not be reloaded.
typedef AsrEndpointSaveResult = ({bool saved, AsrEndpointProfile? profile});

/// Startup-only preference for the single shared recognizer. Settings may
/// save a choice, but must never rebuild or mutate an active recognizer.
class AsrEndpointPreference {
  static const key = 'voice_asr_endpoint_profile_v1';

  // One preference key and one app isolate: order authoritative reads and
  // writes across separate Settings widgets/adapters, even if a save's
  // original widget was disposed before the platform write finished.
  static Future<void> _tail = Future<void>.value();

  static Future<T> _ordered<T>(Future<T> Function() action) {
    final result = _tail.then<T>((_) => action());
    // An individual operation still reports its own error. Do not poison
    // the queue or prevent a later Settings reopening from reconciling.
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  static AsrEndpointProfile read(
    AsrEndpointPreferenceStore store, {required bool isWindows}
  ) {
    if (!isWindows) return AsrEndpointProfile.standard;
    try {
      return store.getString(key) == AsrEndpointProfile.windowsRapidTrial.name
          ? AsrEndpointProfile.windowsRapidTrial : AsrEndpointProfile.standard;
    } on Object {
      return AsrEndpointProfile.standard;
    }
  }

  /// Settings must not display an optimistic cache value after a failed save.
  /// Reload on each opening, including after a prior reload failure.
  static Future<AsrEndpointProfile?> reload(
    AsrEndpointPreferenceStore store, {required bool isWindows}
  ) async {
    if (!isWindows) return AsrEndpointProfile.standard;
    return _ordered<AsrEndpointProfile?>(() => _reloadNow(store));
  }

  // This method is deliberately unqueued. A failed save already owns
  // the queue and must reconcile before another read/write can begin.
  static Future<AsrEndpointProfile?> _reloadNow(AsrEndpointPreferenceStore store) async {
    try {
      await store.reload();
      return read(store, isWindows: true);
    } on Object {
      return null;
    }
  }

  static Future<AsrEndpointSaveResult> save(
    AsrEndpointPreferenceStore store, AsrEndpointProfile profile, {required bool isWindows}
  ) async {
    if (!isWindows) throw UnsupportedError('Profilo sperimentale disponibile solo su Windows.');
    return _ordered<AsrEndpointSaveResult>(() async {
      try {
        if (await store.setString(key, profile.name)) {
          return (saved: true, profile: profile);
        }
      } on Object {
        // The backend can fail after modifying the cache. Reconcile below.
      }
      return (saved: false, profile: await _reloadNow(store));
    });
  }
}

/// Build the actual native recognizer configuration. A quick endpoint still
/// requires recognizer.isEndpoint(); never treat a partial result as final.
/// This is not AEC, VAD speaker attribution, automatic reopen or barge-in.
sherpa_onnx.OnlineRecognizerConfig liveAsrRecognizerConfig({
  required sherpa_onnx.OnlineModelConfig model,
  required bool isWindows,
  AsrEndpointProfile profile = AsrEndpointProfile.standard,
}) {
  final rapid = isWindows && profile == AsrEndpointProfile.windowsRapidTrial;
  return sherpa_onnx.OnlineRecognizerConfig(
    model: model,
    enableEndpoint: true,
    rule1MinTrailingSilence: AppConstants.sttRule1MinTrailingSilence,
    // Trial: shorten only the trailing-silence rule that follows speech.
    // Preserve the no-speech and maximum-utterance rules.
    rule2MinTrailingSilence: rapid ? 0.8 : AppConstants.sttRule2MinTrailingSilence,
    rule3MinUtteranceLength: AppConstants.sttRule3MinUtteranceLength,
  );
}

class SherpaOnnxVoiceEngine with RuntimeEventEmitter implements VoiceEngine, VoiceRecognitionMemoryReclaimer {
  SherpaOnnxVoiceEngine({
    VoiceModelPaths? modelPaths,
    String Function()? languageCode,
    AsrEndpointProfile endpointProfile = AsrEndpointProfile.standard,
  }) : _endpointProfile = endpointProfile,
       _modelPaths = modelPaths ?? const VoiceModelPaths(),
       _languageCode = languageCode ?? (() => 'it');

  final String Function() _languageCode;
  final AsrEndpointProfile _endpointProfile;

  static const String _tag = 'VOICE_ENGINE';

  static const int _sampleRate = 16000;

  String? _sttFailureDetails;
  bool _sttAssetsPresent = false;
  final _sttPromptCache = NemotronLanguagePromptCache();
  NemotronLanguagePrompts? _sttLanguagePrompts;
  final _captureGate = SttCaptureGate();

  final VoiceModelPaths _modelPaths;

  final RuntimeModelPathResolver _pathResolver =
      const RuntimeModelPathResolver();

  final AudioRecorder _recorder = AudioRecorder();

  final AudioStreamPlayer _audioPlayer = AudioStreamPlayer();

  sherpa_onnx.OnlineRecognizer? _recognizer;
  sherpa_onnx.OnlineStream? _asrStream;
  sherpa_onnx.OfflineTts? _tts;

  StreamSubscription<Uint8List>? _micSubscription;

  VoiceEngineStatus _status = VoiceEngineStatus.unsupported();

  bool _isListening = false;
  bool _initialized = false;
  bool _initializing = false;
  bool _disposed = false;

  Future<bool>? _bindingsInitFuture;
  bool _bindingsReady = false;

  Future<bool>? _ttsInitFuture;

  Float32List? _pendingTtsSamples;
  int _pendingTtsSampleRate = 22050;

  @override
  bool get isListening => _isListening;

  @override
  bool get isSpeaking => _audioPlayer.isPlaying;

  Float32List? get pendingTtsSamples => _pendingTtsSamples;

  int get pendingTtsSampleRate => _pendingTtsSampleRate;

  // ---------------------------------------------------------------------------
  // FILE HELPERS
  // ---------------------------------------------------------------------------

  static bool _isReadableDirectorySync(String path) {
    try {
      return Directory(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  static int _safeFileLengthSync(String path) {
    try {
      final file = File(path);
      if (!file.existsSync()) return -1;
      return file.lengthSync();
    } catch (_) {
      return -1;
    }
  }

  static String _directorySnapshotSync(
    String path, {
    int maxEntries = 40,
  }) {
    try {
      final directory = Directory(path);

      if (!directory.existsSync()) {
        return 'missing';
      }

      final entities = directory.listSync(followLinks: false)
        ..sort(
          (a, b) => p.basename(a.path).compareTo(
                p.basename(b.path),
              ),
        );

      if (entities.isEmpty) {
        return 'empty';
      }

      final items = <String>[];

      for (final entity in entities.take(maxEntries)) {
        final name = p.basename(entity.path);

        if (entity is File) {
          var size = -1;

          try {
            size = entity.lengthSync();
          } catch (_) {}

          items.add('file:$name:$size');
        } else if (entity is Directory) {
          items.add('dir:$name');
        } else if (entity is Link) {
          items.add('link:$name');
        } else {
          items.add('other:$name');
        }
      }

      if (entities.length > maxEntries) {
        items.add(
          '...+${entities.length - maxEntries}_more',
        );
      }

      return items.join(',');
    } catch (error) {
      return 'snapshot_error:$error';
    }
  }

  // ---------------------------------------------------------------------------
  // STATUS
  // ---------------------------------------------------------------------------

  @override
  Future<VoiceEngineStatus> inspect() async {
    if (_disposed) {
      return VoiceEngineStatus.unsupported(
        details: 'Voice engine has been disposed.',
      );
    }
    return _status;
  }

  // ---------------------------------------------------------------------------
  // SHERPA BINDINGS
  // ---------------------------------------------------------------------------

  Future<bool> _ensureNativeBindings() async {
    if (_disposed) return false;
    if (_bindingsReady) return true;

    final inFlight = _bindingsInitFuture;
    if (inFlight != null) return inFlight;

    final future = _initializeNativeBindings();
    _bindingsInitFuture = future;

    try {
      final ready = await future;
      if (_disposed) return false;
      _bindingsReady = ready;
      return ready;
    } finally {
      if (identical(_bindingsInitFuture, future)) {
        _bindingsInitFuture = null;
      }
    }
  }

  Future<bool> _initializeNativeBindings() async {
    if (_disposed) return false;

    final supported = !kIsWeb &&
        (Platform.isAndroid ||
            Platform.isWindows ||
            Platform.isLinux ||
            Platform.isMacOS);

    if (!supported) {
      const message =
          'Sherpa-ONNX voice engine is not supported on this platform.';
      logEvent(_tag, '[VOICE_UNSUPPORTED] $message');
      _status = VoiceEngineStatus.unsupported(details: message);
      return false;
    }

    // ── FIX: on Object cattura sia Exception che Error nativi ──
    try {
      sherpa_onnx.initBindings();
      logEvent(_tag, '[ONNX_BIND_OK]');
      return true;
    } on Object catch (error) {
      final message = 'Failed to load Sherpa-ONNX native libraries: $error';
      logEvent(_tag, '[ONNX_BIND_FAIL] $message');
      _status = VoiceEngineStatus.unsupported(
        details: 'Librerie native Sherpa-ONNX non disponibili.',
      ).copyWith(supportedPlatform: true);
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // STT
  // ---------------------------------------------------------------------------

  Future<bool> _initializeStt() async {
    if (_disposed) return false;
    _sttFailureDetails = null;
    _sttAssetsPresent = false;
    _sttLanguagePrompts = null;

    // ── FIX: on Object cattura sia Exception che Error nativi ──
    try {
      final bindingsReady = await _ensureNativeBindings();
      if (!bindingsReady || _disposed) {
        logEvent(_tag, '[STT_BLOCKED] native bindings unavailable');
        return false;
      }

      final assets = await SttAssetInspection.resolve(
        _pathResolver,
        pathHints: {
          AppConstants.sttEncoderFile: _modelPaths.sttEncoder,
          AppConstants.sttDecoderFile: _modelPaths.sttDecoder,
          AppConstants.sttJoinerFile: _modelPaths.sttJoiner,
          AppConstants.sttTokensFile: _modelPaths.sttTokens,
        },
      );
      if (!assets.complete) {
        _sttFailureDetails = assets.allMissing
            ? 'Risorse vocali mancanti: ${assets.details}.'
            : 'Pacchetto STT incompleto o non valido: ${assets.details}. '
                'Ripara da Gestione Voice.';
        logEvent(_tag, '[STT_ASSETS_INVALID] ${assets.details}');
        return false;
      }
      _sttAssetsPresent = true;
      final sttEncoderPath = assets.files[AppConstants.sttEncoderFile]!.path;
      final sttDecoderPath = assets.files[AppConstants.sttDecoderFile]!.path;
      final sttJoinerPath = assets.files[AppConstants.sttJoinerFile]!.path;
      final sttTokensPath = assets.files[AppConstants.sttTokensFile]!.path;
      logEvent(_tag, '[STT_ASSETS_VALIDATED] ${assets.bytes}');
      final encoderFile = File(sttEncoderPath);
      final languageQualification = AppConstants.sttModelType == 'nemotron'
          ? await _sttPromptCache.qualify(encoderFile) : null;
      if (_disposed) return false;
      if (AppConstants.sttModelType == 'nemotron') {
        // Qualification is bound to the exact observed encoder identity.
        // Confirm it still holds after native creation before exposing hints.
        logEvent(_tag, '[STT_LANGUAGE_METADATA] '
            'verified=${languageQualification?.prompts != null}');
      }

      final modelConfig = sherpa_onnx.OnlineModelConfig(
        transducer: sherpa_onnx.OnlineTransducerModelConfig(
          encoder: sttEncoderPath,
          decoder: sttDecoderPath,
          joiner: sttJoinerPath,
        ),
        tokens: sttTokensPath,
        numThreads: AppConstants.sttNumThreads,
        provider: 'cpu',
        debug: false,
        modelType: AppConstants.sttModelType,
      );

      final recognizerConfig = liveAsrRecognizerConfig(
        model: modelConfig,
        isWindows: Platform.isWindows,
        profile: _endpointProfile,
      );
      logEvent(
        _tag,
        '[STT_ENDPOINT_PROFILE] '
        'rapid_windows_trial=${Platform.isWindows && _endpointProfile == AsrEndpointProfile.windowsRapidTrial} '
        'rule2_s=${recognizerConfig.rule2MinTrailingSilence}',
      );

      logEvent(
        _tag,
        '[STT_BEFORE_RECOGNIZER_CREATE] '
        'model=nemotron-3.5 provider=cpu',
      );

      final recognizer = sherpa_onnx.OnlineRecognizer(recognizerConfig);

      final identityStable = languageQualification == null ||
          await languageQualification.stillMatches(encoderFile);
      if (_disposed || !identityStable) {
        try {
          recognizer.free();
        } catch (_) {}
        if (!identityStable) {
          _sttFailureDetails = 'Il modello vocale è cambiato durante l’avvio.';
          logEvent(_tag, '[STT_LANGUAGE_METADATA] identity_changed=true');
        }
        return false;
      }

      _sttLanguagePrompts = languageQualification?.prompts;
      _recognizer = recognizer;
      logEvent(_tag, '[STT_READY] OnlineRecognizer ready');
      return true;
    } on Object catch (error) {
      final message = 'STT recognizer init failed: $error';
      logEvent(_tag, '[STT_INIT_FAIL] $message');
      _recognizer = null;
      _sttFailureDetails = _sttAssetsPresent
          ? 'File STT presenti, ma inizializzazione del riconoscitore fallita. '
              'Consulta la diagnostica.'
          : 'Impossibile verificare il pacchetto STT. Consulta la diagnostica.';
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // TTS
  // ---------------------------------------------------------------------------

  Future<bool> _initializeTts() async {
    if (_disposed || !await _ensureNativeBindings()) return false;
    final assets = await KokoroAssets.verifiedPaths();
    if (_disposed) return false;
    if (assets == null) {
      logEvent(_tag, '[TTS_ASSETS_INVALID] Scarica o ripara Kokoro dal menu modelli vocali.');
      return false;
    }
    try {
      final config = sherpa_onnx.OfflineTtsConfig(
        model: sherpa_onnx.OfflineTtsModelConfig(
          kokoro: sherpa_onnx.OfflineTtsKokoroModelConfig(
            model: assets['model']!,
            voices: assets['voices']!,
            tokens: assets['tokens']!,
            dataDir: assets['data']!,
            lang: 'it',
          ),
          numThreads: 1,
          debug: false,
          provider: 'cpu',
        ),
        maxNumSenetences: 1,
      );
      logEvent(_tag, '[TTS_NATIVE_CREATE_BEGIN] family=kokoro archive_verified=true');
      _tts = sherpa_onnx.OfflineTts(config);
      logEvent(_tag, '[TTS_NATIVE_CREATE_RETURNED] family=kokoro');
      return true;
    } on Object catch (error) {
      logEvent(_tag, '[TTS_INIT_FAIL] $error');
      return false;
    }
  }

  Future<bool> _ensureTtsInitialized() async {
    if (_disposed) return false;
    if (_tts != null) return true;

    final inFlight = _ttsInitFuture;
    if (inFlight != null) return inFlight;

    logEvent(_tag, '[TTS_LAZY_INIT]');

    final future = _initializeTts();
    _ttsInitFuture = future;

    try {
      final ready = await future;
      if (_disposed) return false;

      if (ready) {
        _status = _status.copyWith(
          speakerOutputReady: true,
          offlineTtsAvailable: true,
        );
        logEvent(_tag, '[TTS_LAZY_READY]');
      } else {
        logEvent(_tag, '[TTS_LAZY_FAIL]');
      }

      return ready;
    } finally {
      if (identical(_ttsInitFuture, future)) {
        _ttsInitFuture = null;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // MICROPHONE
  // ---------------------------------------------------------------------------

  Future<bool> _initializeMic() async {
    if (_disposed) return false;

    try {
      final hasPermission = await _recorder.hasPermission();
      if (_disposed) return false;
      logEvent(_tag, '[MIC_STATUS] permission=$hasPermission');
      return hasPermission;
    } on Object catch (error) {
      logEvent(_tag, '[MIC_STATUS_FAIL] $error');
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // ENGINE INITIALIZATION
  // ---------------------------------------------------------------------------

  @override
  Future<VoiceEngineStatus> initialize() async {
    if (_disposed) {
      return VoiceEngineStatus.unsupported(
        details: 'Voice engine has been disposed.',
      );
    }

    if (_initialized) return _status;
    if (_initializing) return _status;

    _initializing = true;

    try {
      final nativeReady = await _ensureNativeBindings();
      if (!nativeReady || _disposed) return _status;

      final sttReady = await _initializeStt();
      if (_disposed) return _status;

      final micReady = await _initializeMic();
      if (_disposed) return _status;

      final initOk = sttReady;
      _initialized = initOk;

      _status = VoiceEngineStatus(
        engineId: sherpaOnnxEngineId,
        supportedPlatform: true,
        nativeLibrariesLoaded: true,
        microphonePermissionGranted: micReady,
        audioSessionReady: micReady,
        speakerOutputReady: false,
        initialized: initOk,
        offlineAsrAvailable: sttReady,
        offlineTtsAvailable: false,
        isVoiceDownloaded: _sttAssetsPresent,
        details: !sttReady
            ? (_sttFailureDetails ?? 'Riconoscitore STT non disponibile.')
            : (!micReady ? 'Permesso o sessione microfono non disponibile.' : null),
      );

      logEvent(
        _tag,
        '[INIT_COMPLETE] '
        'stt=$sttReady '
        'tts=false '
        'mic=$micReady '
        'ttsDeferred=true',
      );

      return _status;
    } on Object catch (error) {
      logEvent(
        _tag,
        '[INIT_FAIL] Voice initialization failed: $error',
      );

      _initialized = false;

      _status = VoiceEngineStatus.unsupported(
        details: 'Voice initialization failed.',
      );

      return _status;
    } finally {
      _initializing = false;
    }
  }

  // ---------------------------------------------------------------------------
  // LISTENING / ASR
  // ---------------------------------------------------------------------------

  @override
  Future<void> startListening({
    required VoiceRecognitionResultCallback onResult,
    String localeId = AppConstants.sttDefaultLocaleId,
  }) async {
    if (_disposed) return;
    if (_isListening) return;

    final lease = await _captureGate.beginAfterStop();
    if (lease == null) return;
    bool stale() => _disposed || !_captureGate.isCurrent(lease);
    try {
      if (stale() || _isListening) return;
      final recognizer = _recognizer;
      if (recognizer == null) {
        logEvent(_tag, '[ASR_BLOCKED] recognizer unavailable');
        return;
      }
      await _closeMicSafely();
      await _closeAsrStreamSafely();

      if (stale()) return;

      final hasPermission = await _recorder.hasPermission();

      if (!hasPermission || stale()) {
        logEvent(
          _tag,
          '[ASR_BLOCKED] microphone unavailable',
        );
        return;
      }

      // Configure the exact new stream before any PCM is submitted. The
      // pinned 1.13.6 API supports the Nemotron language option. The helper
      // frees an unowned stream on option failure; after success only the
      // existing _asrStream lifecycle owns it.
      final configured = prepareSttLanguageStream<sherpa_onnx.OnlineStream>(
        localeId: localeId,
        nemotron: AppConstants.sttModelType == 'nemotron',
        prompts: _sttLanguagePrompts,
        create: () => recognizer.createStream(),
        setLanguage: (stream, language) =>
            stream.setOption(key: 'language', value: language),
        free: (stream) => stream.free(),
      );
      final activeStream = configured.stream;
      if (stale()) {
        try {
          activeStream.free();
        } catch (_) {}
        return;
      }

      _asrStream = activeStream;
      logEvent(_tag, configured.applied != null
          ? '[ASR_LANGUAGE_SET] requested=${configured.requested} '
              'applied=${configured.applied}'
          : '[ASR_LANGUAGE_UNSET] requested=${configured.requested} '
              'reason=${configured.requested == 'auto' ? 'explicit_auto' : 'other_model'}');

      logEvent(
        _tag,
        '[ASR_BEFORE_START_STREAM]',
      );

      // record 5.x supports best-effort AEC/NS on Android PCM streams.
      // Availability is NOT proof that the platform has attached the effect;
      // automatic barge-in remains disabled until verified separately.
      final audioStream = await _recorder.startStream(
        liveAsrRecordConfig(isAndroid: Platform.isAndroid),
      );

      if (stale()) {
        try {
          await _recorder.stop();
        } catch (_) {}

        await _closeAsrStreamSafely();
        return;
      }

      _isListening = true;

      logEvent(
        _tag,
        '[ASR_STARTED] '
        'sampleRate=$_sampleRate '
        'requested_language=${configured.requested} '
        'applied_language=${configured.applied ?? 'unset'}',
      );

      _micSubscription = audioStream.listen(
        (Uint8List bytes) {
          if (stale() || !_isListening) return;

          try {
            if (bytes.length < 2) return;

            final stream = _asrStream;
            if (stream == null) return;

            final samples = _pcm16BytesToFloat32(bytes);
            if (samples.isEmpty) return;

            stream.acceptWaveform(
              samples: samples,
              sampleRate: _sampleRate,
            );

            while (recognizer.isReady(stream)) {
              recognizer.decode(stream);
            }

            if (recognizer.isEndpoint(stream)) {
              final result = recognizer.getResult(stream);
              final text = result.text.trim();

              if (text.isNotEmpty) {
                logEvent(
                  _tag,
                  '[ASR_FINAL] chars=${text.length}',
                );

                onResult(text, true);
              }

              recognizer.reset(stream);
            } else {
              final result = recognizer.getResult(stream);
              final partialText = result.text.trim();

              if (partialText.isNotEmpty) {
                onResult(partialText, false);
              }
            }
          } on Object catch (error) {
            logEvent(
              _tag,
              '[ASR_FRAME_FAIL] $error',
            );
          }
        },
        onError: (Object error) {
          if (stale()) return;

          logEvent(
            _tag,
            '[MIC_STREAM_ERROR] $error',
          );

          _isListening = false;
        },
        onDone: () {
          if (stale()) return;

          _isListening = false;

          logEvent(
            _tag,
            '[MIC_STREAM_DONE]',
          );
        },
        cancelOnError: false,
      );
    } on Object catch (error) {
      logEvent(
        _tag,
        '[ASR_START_FAIL] $error',
      );

      _isListening = false;

      await _closeMicSafely();
      await _closeAsrStreamSafely();
      // The live/error and dictation UI surfaces must not conceal a failed
      // explicit language hint by continuing in automatic recognition.
      if (error is SttLanguageConfigurationException) rethrow;
    } finally {
      _captureGate.finish(lease);
    }
  }

  @override
  Future<void> stopListening() async {
    if (_disposed && !_isListening) return;
    _isListening = false;
    await _captureGate.stop(() async {
      await _closeMicSafely();
      await _closeAsrStreamSafely();
    });
  }

  /// Android short-dictation handoff: unload the large native ASR model
  /// only AFTER the recorder, PCM subscription and OnlineStream are closed.
  /// The next explicit dictation calls initialize() and creates it anew.
  /// This does not run for continuous Live or change isolated Kokoro TTS.
  @override
  Future<bool> releaseRecognitionMemoryForInference() async {
    if (_disposed || _isListening || _initializing ||
        _captureGate.starting || _captureGate.stopping) return false;
    var released = false;
    // Keep ownership through recorder/stream teardown AND native recognizer
    // release, so a new start cannot acquire a recognizer being freed.
    await _captureGate.stop(() async {
      await _closeMicSafely();
      await _closeAsrStreamSafely();
      if (_disposed || _isListening || _initializing) return;

      final recognizer = _recognizer;
      if (recognizer == null) return;
      _recognizer = null;
      _sttLanguagePrompts = null;
      _initialized = false;
      _status = _status.copyWith(
        initialized: false,
        offlineAsrAvailable: false,
      );
      try {
        recognizer.free();
        logEvent(_tag, '[ASR_NATIVE_MEMORY_RELEASED] reason=dictation_inference_handoff');
        released = true;
      } on Object catch (error) {
        // Never reuse an uncertain native handle.
        logEvent(_tag, '[ASR_NATIVE_MEMORY_RELEASE_WARN] type=' + error.runtimeType.toString());
      }
    });
    return released;
  }

  Future<void> _closeMicSafely() async {
    final subscription = _micSubscription;
    _micSubscription = null;

    if (subscription != null) {
      try {
        await subscription.cancel();
      } on Object catch (error) {
        logEvent(
          _tag,
          '[MIC_CANCEL_WARN] $error',
        );
      }
    }

    try {
      await _recorder.stop();
    } on Object catch (error) {
      logEvent(
        _tag,
        '[MIC_STOP_WARN] $error',
      );
    }
  }

  Future<void> _closeAsrStreamSafely() async {
    final stream = _asrStream;
    _asrStream = null;

    if (stream == null) return;

    try {
      stream.free();
    } on Object catch (error) {
      logEvent(
        _tag,
        '[ASR_STREAM_FREE_WARN] $error',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // TTS
  // ---------------------------------------------------------------------------

  @override
  Future<void> speak(String text) async {
    if (_disposed) return;

    final sanitized = text.trim();
    if (sanitized.isEmpty) return;

    final ttsReady = await _ensureTtsInitialized();

    if (!ttsReady || _disposed) {
      logEvent(
        _tag,
        '[TTS_BLOCKED] engine unavailable',
      );
      return;
    }

    final tts = _tts;

    if (tts == null) {
      logEvent(
        _tag,
        '[TTS_BLOCKED] engine unavailable',
      );
      return;
    }

    try {
      final language = _languageCode().split(RegExp('[-_]')).first;
      final lang = const ['it', 'fr', 'en'].contains(language) ? language : 'en';
      // IDs belong to the pinned official v1.0 bundle: Sara, Siwis, Heart.
      final sid = lang == 'it' ? 35 : (lang == 'fr' ? 30 : 3);
      final speed = _status.speechRate;
      if (!speed.isFinite || speed <= 0) {
        throw StateError('Invalid TTS speech rate: $speed');
      }
      logEvent(
        _tag,
        '[TTS_GENERATE_BEGIN] family=kokoro lang=$lang sid=$sid '
        'speed=$speed chars=${sanitized.length}',
      );
      final audio = tts.generateWithConfig(
        text: sanitized,
        config: sherpa_onnx.OfflineTtsGenerationConfig(
          sid: sid,
          speed: speed,
          extra: {'lang': lang},
        ),
      );

      if (_disposed) return;

      validatePcm(audio.samples, audio.sampleRate);
      _pendingTtsSamples = audio.samples;
      _pendingTtsSampleRate = audio.sampleRate;

      logEvent(
        _tag,
        '[TTS_AUDIO_READY] '
        'samples=${audio.samples.length} '
        'sampleRate=${audio.sampleRate}',
      );

      _audioPlayer.push(
        audio.samples,
        audio.sampleRate,
      );
    } on Object catch (error) {
      logEvent(
        _tag,
        '[TTS_FAIL] $error',
      );
      _pendingTtsSamples = null;
      rethrow;
    }
  }

  @override
  Future<void> stopSpeaking() async {
    if (_disposed && !_audioPlayer.isPlaying) return;

    try {
      _audioPlayer.stop();
    } on Object catch (error) {
      logEvent(
        _tag,
        '[TTS_STOP_WARN] $error',
      );
    }

    _pendingTtsSamples = null;
  }

  // ---------------------------------------------------------------------------
  // DISPOSE
  // ---------------------------------------------------------------------------

  @override
  Future<void> dispose() async {
    if (_disposed) return;

    _disposed = true;
    _isListening = false;
    _initialized = false;
    _ttsInitFuture = null;
    _bindingsInitFuture = null;
    _bindingsReady = false;

    await _captureGate.stop(() async {
      await _closeMicSafely();
      await _closeAsrStreamSafely();
    });

    try {
      _recognizer?.free();
    } on Object catch (error) {
      logEvent(
        _tag,
        '[RECOGNIZER_FREE_WARN] $error',
      );
    }

    _recognizer = null;
    _sttLanguagePrompts = null;

    try {
      _tts?.free();
    } on Object catch (error) {
      logEvent(
        _tag,
        '[TTS_FREE_WARN] $error',
      );
    }

    _tts = null;

    try {
      await _recorder.dispose();
    } on Object catch (error) {
      logEvent(
        _tag,
        '[RECORDER_DISPOSE_WARN] $error',
      );
    }

    try {
      _audioPlayer.dispose();
    } on Object catch (error) {
      logEvent(
        _tag,
        '[AUDIO_PLAYER_DISPOSE_WARN] $error',
      );
    }

    _pendingTtsSamples = null;

    _status = VoiceEngineStatus.unsupported(
      details: 'Engine disposed.',
    );
  }

  // ---------------------------------------------------------------------------
  // PCM CONVERSION
  // ---------------------------------------------------------------------------

  static Float32List _pcm16BytesToFloat32(Uint8List bytes) {
    final numSamples = bytes.length ~/ 2;

    if (numSamples <= 0) {
      return Float32List(0);
    }

    final samples = Float32List(numSamples);
    final byteData = ByteData.sublistView(bytes);

    for (var i = 0; i < numSamples; i++) {
      samples[i] =
          byteData.getInt16(i * 2, Endian.little) / 32768.0;
    }

    return samples;
  }
}
