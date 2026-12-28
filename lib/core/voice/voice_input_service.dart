import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_text_normalizer.dart';

class VoiceInputService {
  VoiceInputService({
    required VoiceEngine engine,
    VoiceTextNormalizer normalizer = const VoiceTextNormalizer(),
    String Function()? sttLocaleId,
  })  : _engine = engine,
        _normalizer = normalizer,
        _sttLocaleId = sttLocaleId ?? (() => AppConstants.sttDefaultLocaleId);

  final VoiceEngine _engine;
  final VoiceTextNormalizer _normalizer;
  final String Function() _sttLocaleId;

  VoiceEngineStatus? _lastStatus;
  Future<void>? _stopInFlight;
  Future<bool>? _reclamationInFlight;
  int _startEpoch = 0;
  bool _starting = false;

  VoiceEngineStatus? get lastStatus => _lastStatus;

  bool get isListening => _engine.isListening;

  Future<bool> initialize() async {
    if (_lastStatus?.readyForInput == true) {
      return true;
    }

    final requiresRuntimeMicPermission = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS);
    if (requiresRuntimeMicPermission) {
      final permission = await Permission.microphone.request();
      if (!permission.isGranted) {
        _lastStatus = const VoiceEngineStatus(
          engineId: sherpaOnnxEngineId,
          supportedPlatform: true,
          nativeLibrariesLoaded: false,
          microphonePermissionGranted: false,
          audioSessionReady: false,
          speakerOutputReady: false,
          initialized: false,
          offlineAsrAvailable: false,
          offlineTtsAvailable: false,
          details: 'Microphone permission denied.',
        );
        return false;
      }
    }

    _lastStatus = await _engine.initialize();
    return _lastStatus?.readyForInput == true;
  }

  Future<void> startListening({
    required VoiceRecognitionResultCallback onResult,
    String localeId = '',
  }) async {
    // A Stop during permission/init must invalidate this pending UI request,
    // before native start owns a microphone stream. Do not start a second
    // dictation while the old initialization is still unwinding.
    if (_starting || (_engine.isListening && _stopInFlight == null &&
        _reclamationInFlight == null)) return;
    _starting = true;
    final epoch = ++_startEpoch;
    bool current() => epoch == _startEpoch;
    try {
      final reclaiming = _reclamationInFlight;
      if (reclaiming != null) await reclaiming;
      if (!current()) return;
      final stopping = _stopInFlight;
      if (stopping != null) await stopping;
      if (!current() || _engine.isListening) return;
      final ready = await initialize();
      if (!ready || !current()) return;

      final requestedLocale = localeId.trim().isEmpty ? _sttLocaleId() : localeId;
      await _engine.startListening(
        localeId: requestedLocale.trim().isEmpty
            ? AppConstants.sttDefaultLocaleId : requestedLocale,
        onResult: (text, isFinal) {
          if (!current()) return;
          final normalized = _normalizer.normalizeAsr(text);
          if (normalized.isNotEmpty) {
            onResult(normalized, isFinal);
          }
        },
      );
    } on Object {
      // Only a live UI request may present its startup error.
      if (current()) rethrow;
    } finally {
      _starting = false;
    }
  }

  /// Coalesce Stop from native final callback, Send and route disposal.
  /// Overlapping native stop/free requests can invalidate the same stream.
  Future<void> stopListening() {
    _startEpoch++;
    final pending = _stopInFlight;
    if (pending != null) return pending;
    late Future<void> work;
    work = Future<void>.sync(_engine.stopListening).whenComplete(() {
      if (identical(_stopInFlight, work)) _stopInFlight = null;
    });
    _stopInFlight = work;
    return work;
  }

  /// Optional release after a short dictation, never for continuous Live.
  /// Reinitialization is mandatory before the next chat microphone tap.
  Future<bool> releaseRecognitionMemoryForInference() {
    final pending = _reclamationInFlight;
    if (pending != null) return pending;
    late Future<bool> work;
    work = _releaseAfterStop().whenComplete(() {
      if (identical(_reclamationInFlight, work)) {
        _reclamationInFlight = null;
      }
    });
    _reclamationInFlight = work;
    return work;
  }

  Future<bool> _releaseAfterStop() async {
    await stopListening();
    final engine = _engine;
    if (engine is! VoiceRecognitionMemoryReclaimer) return false;
    // Even if native free reports a warning, the recognizer handle may be
    // invalidated. Force a fresh initialize on the next microphone tap.
    _lastStatus = null;
    return (engine as VoiceRecognitionMemoryReclaimer)
        .releaseRecognitionMemoryForInference();
  }
}
