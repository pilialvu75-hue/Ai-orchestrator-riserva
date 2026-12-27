import 'dart:async';

import 'package:flutter/material.dart';

import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/live_resident_session_scope.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_loop_manager.dart';
import 'package:ai_orchestrator/core/voice/live_next_turn_gate.dart';
import 'package:ai_orchestrator/core/voice/live_voice_phase.dart';
import 'package:ai_orchestrator/core/voice/voice_model_downloader.dart';

enum _LiveVoiceUiState {
  preparing,
  listening,
  resolvingModel,
  thinking,
  synthesizing,
  playing,
  speaking,
  idle,
}

class LiveVoiceOverlay extends StatefulWidget {
  const LiveVoiceOverlay({
    super.key,
    required this.voiceLoopManager,
    required this.voiceEngine,
    required this.voiceModelDownloader,
    this.residentSessionScope,
    this.onUserTranscript,
    this.onAssistantTranscript,
  });

  final VoiceLoopManager voiceLoopManager;
  final VoiceEngine voiceEngine;
  final VoiceModelDownloader voiceModelDownloader;
  final LiveResidentSessionScope? residentSessionScope;
  final Future<void> Function(String text)? onUserTranscript;
  final Future<void> Function(String text)? onAssistantTranscript;

  @override
  State<LiveVoiceOverlay> createState() => _LiveVoiceOverlayState();
}

class _LiveVoiceOverlayState extends State<LiveVoiceOverlay> {
  final ValueNotifier<_LiveVoiceUiState> _uiState =
      ValueNotifier<_LiveVoiceUiState>(_LiveVoiceUiState.idle);

  Timer? _stateTicker;

  bool _closing = false;
  bool _starting = false;
  bool _sessionStarted = false;
  bool _resumeAfterInterrupt = false;
  LiveResidentSessionScope? _residentSessionScope;
  VoiceLoopManager? _rejectedReplacementOwner;
  final LiveNextTurnGate _nextTurnGate = LiveNextTurnGate();
  bool _isDownloadingModels = false;

  String? _error;

  double _downloadProgress = 0;

  String _downloadStatus = 'Preparazione download modelli vocali...';

  @override
  void initState() {
    super.initState();
    _residentSessionScope = widget.residentSessionScope;

    _stateTicker = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) {
        if (!mounted || _closing) {
          return;
        }

        _syncUiStateFromEngine();
      },
    );

    // Never start native voice initialization synchronously from initState.
    // The first Flutter frame must be committed first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _closing) {
        return;
      }

      unawaited(_startSession());
    });
  }

  @override
  void didUpdateWidget(covariant LiveVoiceOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.residentSessionScope, widget.residentSessionScope)) {
      // An existing overlay owns a fixed chat. Reject replacement rather
      // than retargeting transcript callbacks or a pending native turn.
      widget.residentSessionScope?.close();
      _rejectedReplacementOwner ??= oldWidget.voiceLoopManager;
      unawaited(_closeOverlay(manager: _rejectedReplacementOwner));
    }
  }

  @override
  void dispose() {
    _closing = true;
    _residentSessionScope?.close();
    _residentSessionScope = null;
    _nextTurnGate.close();

    _stateTicker?.cancel();
    _stateTicker = null;

    // VoiceLoopManager owns the live-session lifecycle.
    // VoiceEngine is a DI singleton and must not be disposed here.
    unawaited(_safeStopLiveSession());

    _uiState.dispose();

    super.dispose();
  }

  Future<void> _safeStopLiveSession() async {
    try {
      await (_rejectedReplacementOwner ?? widget.voiceLoopManager).stopLiveSession();
    } catch (_) {
      // Native shutdown must never escape widget disposal.
    }
  }

  Future<void> _startSession() async {
    if (!mounted || _closing || _starting || _sessionStarted) {
      return;
    }

    _starting = true;

    _log('[START]');

    try {
      /*
       * IMPORTANT:
       *
       * Do NOT use VoiceEngine.inspect() as the source of truth for model
       * availability.
       *
       * inspect() returns the cached status. On a fresh engine that status can
       * legitimately be "unsupported/uninitialized" even when the voice
       * models are already present on disk.
       *
       * Therefore the authoritative operation here is initialize().
       */

      _log('[ENGINE_INIT]');

      VoiceEngineStatus status;

      try {
        status = await widget.voiceEngine.initialize();
      } catch (error) {
        if (!mounted || _closing) {
          return;
        }

        _showError(
          'Inizializzazione del motore vocale non riuscita: $error',
        );
        return;
      }

      if (!mounted || _closing) {
        return;
      }

      /*
       * Live Mode requires only input readiness.
       *
       * TTS is intentionally lazy and is initialized on the first speak().
       * Waiting for readyForOutput here would prevent Live from starting
       * immediately after the engine was changed to lazy TTS initialization.
       */
      if (status.readyForInput) {
        _log('[ENGINE_READY]');

        _startLiveLoop();
        return;
      }

      /*
       * If initialization failed because voice resources are missing,
       * attempt the download pipeline exactly once.
       *
       * We deliberately do NOT trigger the downloader merely because
       * inspect()/cached status says isVoiceDownloaded=false.
       */
      if (_looksLikeMissingVoiceAssets(status)) {
        _log('[ASSETS_MISSING]');

        await _runModelDownloadPipeline();

        if (!mounted || _closing) {
          return;
        }

        /*
         * Reinitialize after downloading. The same VoiceEngine instance is
         * retained so DI ownership and lifecycle remain unchanged.
         */
        _log('[ENGINE_REINIT]');

        status = await widget.voiceEngine.initialize();

        if (!mounted || _closing) {
          return;
        }

        /*
         * Live Mode is ready when STT + microphone are ready.
         * TTS may still be unloaded and will be initialized lazily.
         */
        if (status.readyForInput) {
          _log('[ENGINE_READY_AFTER_DOWNLOAD]');

          _startLiveLoop();
          return;
        }
      }

      /*
       * At this point initialization completed without usable STT/input.
       *
       * Do not enter VoiceLoopManager. This prevents the loop from reaching
       * microphone/STT in an invalid state.
       */
      _showStatusError(status);
    } catch (error) {
      if (!mounted || _closing) {
        return;
      }

      _log('[START_ERROR]');

      _showError(
        'Live Mode non può essere avviato: $error',
      );
    } finally {
      _starting = false;

      if (mounted && !_closing) {
        _syncUiStateFromEngine();
      }
    }
  }

  bool _looksLikeMissingVoiceAssets(VoiceEngineStatus status) {
    final details = (status.details ?? '').trim().toLowerCase();

    if (status.offlineAsrAvailable || status.offlineTtsAvailable) {
      return false;
    }

    return details.contains('risorse vocali mancanti') ||
        details.contains('modelli vocali mancanti') ||
        details.contains('modelli mancanti') ||
        details.contains('risorse vocali') ||
        details.contains('voice assets') ||
        details.contains('missing');
  }

  void _showStatusError(VoiceEngineStatus status) {
    if (!mounted || _closing) {
      return;
    }

    final detail = (status.details ?? '').trim();

    if (!status.microphonePermissionGranted) {
      _showError(
        detail.isEmpty
            ? 'Live Mode richiede il permesso di usare il microfono.'
            : 'Live Mode: $detail',
      );
      return;
    }

    if (!status.offlineAsrAvailable) {
      _showError(
        detail.isEmpty
            ? 'Riconoscimento vocale non disponibile. '
                'Verifica i modelli STT.'
            : 'Live Mode: $detail',
      );
      return;
    }

    /*
     * TTS is intentionally NOT a blocking condition here.
     *
     * Piper is initialized lazily by VoiceEngine.speak().
     * Live can therefore start as soon as STT + microphone are ready.
     */

    _showError(
      detail.isEmpty
          ? 'Motore vocale non pronto per Live Mode.'
          : 'Live Mode: $detail',
    );
  }

  Future<void> _runModelDownloadPipeline() async {
    if (!mounted || _closing || _isDownloadingModels) {
      return;
    }

    setState(() {
      _isDownloadingModels = true;
      _downloadProgress = 0;
      _downloadStatus = 'Preparazione modelli vocali...';
      _error = null;
    });

    try {
      /*
       * Permission/download is deliberately reached only after initialize()
       * has established that the voice assets are actually missing.
       */
      final hasPermissions =
          await widget.voiceModelDownloader.checkAndRequestPermissions();

      if (!hasPermissions) {
        throw const VoiceAssetException(
          'Impossibile preparare i modelli vocali.',
        );
      }

      if (!mounted || _closing) {
        return;
      }

      setState(() {
        _downloadStatus = 'Scaricamento modelli vocali: 0%';
      });

      await widget.voiceModelDownloader.downloadModels(
        onProgress: (value) {
          if (!mounted || _closing) {
            return;
          }

          final normalized = value.clamp(0.0, 1.0).toDouble();

          setState(() {
            _downloadProgress = normalized;
            _downloadStatus =
                'Scaricamento modelli vocali: '
                '${(normalized * 100).toStringAsFixed(0)}%';
          });
        },
      );

      if (!mounted || _closing) {
        return;
      }

      setState(() {
        _downloadProgress = 1;
        _downloadStatus =
            'Download completato. Inizializzazione motore...';
        _isDownloadingModels = false;
      });

      _log('[DOWNLOAD_OK]');
    } catch (error) {
      if (!mounted || _closing) {
        return;
      }

      setState(() {
        _isDownloadingModels = false;
        _error = 'Download modelli vocali non riuscito: $error';
      });

      rethrow;
    }
  }

  void _startLiveLoop() {
    if (!mounted || _closing || _sessionStarted) {
      return;
    }

    _syncUiStateFromEngine();

    _sessionStarted = true;

    _log('[LOOP_START]');

    unawaited(
      _runLiveLoop(),
    );
  }

  Future<void> _runLiveLoop() async {
    // Run successive voice turns until the user closes Live or a real error
    // occurs. The manager owns each STT -> inference -> TTS turn; restarting
    // only after its Future completes prevents overlapping mic sessions.
    try {
      while (mounted && !_closing) {
        var turnFailed = false;
        try {
          await widget.voiceLoopManager.startLiveSession(
            residentSessionScope: _residentSessionScope,
            onUserTranscript: widget.onUserTranscript,
            onAssistantTranscript: widget.onAssistantTranscript,
            onError: (message) {
              turnFailed = true;
              if (!mounted || _closing) {
                return;
              }
              _showError(message);
              _syncUiStateFromEngine();
            },
            onSubtitle: (_, __) {
              if (!mounted || _closing) {
                return;
              }
              _syncUiStateFromEngine();
            },
            onPhase: (_) {
              if (!mounted || _closing) return;
              _syncUiStateFromEngine();
            },
          );
        } catch (error) {
          turnFailed = true;
          if (mounted && !_closing) {
            _showError('Errore durante la sessione Live: $error');
          }
        }

        if (!mounted || _closing) break;
        if (turnFailed) {
          _residentSessionScope = _residentSessionScope?.renew();
          break;
        }

        // Continuous automatic reopening is temporarily unsafe on desktop:
        // native PCM may continue playing or enter the microphone via echo.
        // Require a new explicit tap after EVERY completed spoken turn.
        if (_resumeAfterInterrupt) {
          _resumeAfterInterrupt = false;
          _log('[TURN_RESUMED_AFTER_MANUAL_INTERRUPT]');
          continue;
        }
        final nextTurn = _nextTurnGate.waitForUser();
        _log('[TURN_WAITING_FOR_USER]');
        if (mounted && !_closing) {
          _syncUiStateFromEngine();
          setState(() {});
        }
        await nextTurn;
        if (!mounted || _closing) break;
        _log('[TURN_STARTED_BY_USER]');
      }
    } finally {
      if (mounted && !_closing) {
        _sessionStarted = false;
        _syncUiStateFromEngine();
      }
    }
  }

  _LiveVoiceUiState _deriveUiState() {
    if (_nextTurnGate.isWaiting || (_error?.trim().isNotEmpty ?? false)) {
      return _LiveVoiceUiState.idle;
    }
    // The manager knows whether STT, inference, TTS generation or output
    // drain is active. Engine isSpeaking alone misses queued native PCM.
    switch (widget.voiceLoopManager.phase) {
      case LiveVoicePhase.preparing:
        return _LiveVoiceUiState.preparing;
      case LiveVoicePhase.listening:
        return _LiveVoiceUiState.listening;
      case LiveVoicePhase.resolvingModel:
        return _LiveVoiceUiState.resolvingModel;
      case LiveVoicePhase.thinking:
        return _LiveVoiceUiState.thinking;
      case LiveVoicePhase.synthesizing:
        return _LiveVoiceUiState.synthesizing;
      case LiveVoicePhase.playing:
        return _LiveVoiceUiState.playing;
      case LiveVoicePhase.idle:
        break;
    }
    if (widget.voiceEngine.isListening) {
      return _LiveVoiceUiState.listening;
    }

    if (widget.voiceEngine.isSpeaking) {
      return _LiveVoiceUiState.speaking;
    }

    if (widget.voiceLoopManager.isSessionActive) {
      return _LiveVoiceUiState.thinking;
    }

    return _LiveVoiceUiState.idle;
  }

  void _syncUiStateFromEngine() {
    if (!mounted || _isDownloadingModels) {
      return;
    }

    final next = _deriveUiState();

    if (_uiState.value != next) {
      _uiState.value = next;
    }
  }

  void _showError(String message) {
    if (!mounted || _closing) {
      return;
    }

    final normalized = message.trim();

    setState(() {
      _error = normalized.isEmpty
          ? 'Errore del sistema vocale.'
          : normalized;
      _isDownloadingModels = false;
    });

    _uiState.value = _LiveVoiceUiState.idle;
  }

  void _log(String message) {
    RuntimeEventLog.instance.emit('[VOICE_LIVE] $message');
  }

  void _requestNextTurn() {
    if (_closing || !_sessionStarted || !_nextTurnGate.requestNextTurn()) {
      return;
    }
    _log('[TURN_NEXT_MIC_TAP]');
    if (mounted) {
      setState(() {});
      _syncUiStateFromEngine();
    }
  }

  Future<void> _interruptCurrentTurn() async {
    if (_closing || !_sessionStarted) {
      return;
    }
    // Explicit user interruption is the only allowed immediate re-listening
    // path, not automatically generated VAD or the assistant's own voice.
    _resumeAfterInterrupt = true;
    _residentSessionScope = _residentSessionScope?.renew();
    _log('[TURN_INTERRUPT_REQUESTED]');
    await widget.voiceLoopManager.stopLiveSession();
    if (mounted && !_closing) {
      _syncUiStateFromEngine();
    }
  }

  Future<void> _closeOverlay({VoiceLoopManager? manager}) async {
    if (_closing) {
      return;
    }

    _closing = true;
    _residentSessionScope?.close();
    _residentSessionScope = null;
    _nextTurnGate.close();

    _stateTicker?.cancel();
    _stateTicker = null;

    try {
      await (manager ?? widget.voiceLoopManager).stopLiveSession();
    } catch (_) {
      // Never prevent the overlay from closing.
    }

    if (!mounted) {
      return;
    }

    Navigator.of(context).pop();
  }

  String _statusLabel(_LiveVoiceUiState state) {
    switch (state) {
      case _LiveVoiceUiState.preparing:
        return 'Preparo il sistema vocale...';

      case _LiveVoiceUiState.listening:
        return 'Ti ascolto...';

      case _LiveVoiceUiState.resolvingModel:
        return 'Preparo il modello IA...';

      case _LiveVoiceUiState.thinking:
        return 'Sto generando la risposta...';

      case _LiveVoiceUiState.synthesizing:
        return 'Sto preparando la voce...';

      case _LiveVoiceUiState.playing:
        return 'Riproduzione / fine audio...';

      case _LiveVoiceUiState.speaking:
        return "L'assistente parla...";

      case _LiveVoiceUiState.idle:
        return _nextTurnGate.isWaiting
            ? 'Tocca per fare un’altra domanda'
            : 'Sessione in attesa...';
    }
  }

  Color _statusColor(_LiveVoiceUiState state) {
    switch (state) {
      case _LiveVoiceUiState.listening:
        return const Color(0xFF4ADE80);

      case _LiveVoiceUiState.preparing:
      case _LiveVoiceUiState.resolvingModel:
      case _LiveVoiceUiState.thinking:
        return const Color(0xFFF9A826);

      case _LiveVoiceUiState.synthesizing:
      case _LiveVoiceUiState.playing:
      case _LiveVoiceUiState.speaking:
        return const Color(0xFF8AB4F8);

      case _LiveVoiceUiState.idle:
        return const Color(0xFF9CA3AF);
    }
  }

  List<Widget> _buildErrorWidgetsIfPresent(String errorText) {
    if (errorText.isEmpty) {
      return const <Widget>[];
    }

    return [
      const SizedBox(height: 12),
      Text(
        errorText,
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: Color(0xFFFF8A80),
          fontSize: 13,
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 24, 12, 12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(30),
          child: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  const Color(0xFF0A0F1B).withValues(alpha: 0.94),
                  const Color(0xFF05070D).withValues(alpha: 0.98),
                ],
              ),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.08),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 22),
              child: ValueListenableBuilder<_LiveVoiceUiState>(
                valueListenable: _uiState,
                builder: (context, state, _) {
                  final errorText = _error?.trim() ?? '';

                  if (_isDownloadingModels) {
                    return Column(
                      children: [
                        Container(
                          width: 52,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                        const Spacer(),
                        const SizedBox(
                          width: 96,
                          height: 96,
                          child: CircularProgressIndicator(
                            strokeWidth: 4,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Color(0xFF8AB4F8),
                            ),
                          ),
                        ),
                        const SizedBox(height: 24),
                        Text(
                          _downloadStatus,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 18),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: _downloadProgress,
                            minHeight: 10,
                            backgroundColor:
                                Colors.white.withValues(alpha: 0.14),
                            valueColor:
                                const AlwaysStoppedAnimation<Color>(
                              Color(0xFF8AB4F8),
                            ),
                          ),
                        ),
                        ..._buildErrorWidgetsIfPresent(errorText),
                        const Spacer(),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor:
                                  const Color(0xFFDC2626),
                              foregroundColor: Colors.white,
                              padding:
                                  const EdgeInsets.symmetric(vertical: 18),
                            ),
                            onPressed: _closeOverlay,
                            icon: const Icon(
                              Icons.call_end_rounded,
                            ),
                            label: const Text(
                              'Termina sessione live',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  }

                  final statusColor = _statusColor(state);
                  final isActive =
                      state != _LiveVoiceUiState.idle;

                  return Column(
                    children: [
                      Container(
                        width: 52,
                        height: 4,
                        decoration: BoxDecoration(
                          color:
                              Colors.white.withValues(alpha: 0.2),
                          borderRadius:
                              BorderRadius.circular(999),
                        ),
                      ),
                      const Spacer(),
                      AnimatedContainer(
                        duration:
                            const Duration(milliseconds: 220),
                        width: isActive ? 132 : 96,
                        height: isActive ? 132 : 96,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color:
                              statusColor.withValues(alpha: 0.12),
                          border: Border.all(
                            color:
                                statusColor.withValues(alpha: 0.8),
                            width: 2,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color:
                                  statusColor.withValues(alpha: 0.35),
                              blurRadius: 28,
                              spreadRadius: 3,
                            ),
                          ],
                        ),
                        child: Icon(
                          (state == _LiveVoiceUiState.speaking ||
                                  state == _LiveVoiceUiState.playing ||
                                  state == _LiveVoiceUiState.synthesizing)
                              ? Icons.volume_up_rounded
                              : Icons.graphic_eq_rounded,
                          size: 46,
                          color: statusColor,
                        ),
                      ),
                      const SizedBox(height: 22),
                      Text(
                        _statusLabel(state),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      ..._buildErrorWidgetsIfPresent(errorText),
                      const Spacer(),
                      if (_nextTurnGate.isWaiting) ...[
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _requestNextTurn,
                            icon: const Icon(Icons.mic_rounded),
                            label: const Text('Ascolta un’altra domanda'),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (state == _LiveVoiceUiState.speaking ||
                          state == _LiveVoiceUiState.thinking ||
                          state == _LiveVoiceUiState.synthesizing ||
                          state == _LiveVoiceUiState.playing ||
                          state == _LiveVoiceUiState.resolvingModel) ...[
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _interruptCurrentTurn,
                            icon: const Icon(Icons.mic_rounded),
                            label: const Text('Interrompi e torna in ascolto'),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                const Color(0xFFDC2626),
                            foregroundColor: Colors.white,
                            padding:
                                const EdgeInsets.symmetric(vertical: 18),
                          ),
                          onPressed: _closeOverlay,
                          icon: const Icon(
                            Icons.call_end_rounded,
                          ),
                          label: const Text(
                            'Termina sessione live',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
