import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ai_orchestrator/core/voice/voice_input_service.dart';
import 'package:ai_orchestrator/core/voice/stt_language_prompt.dart';

/// Floating mic button that toggles speech-to-text recording.
///
/// While recording, the button pulses and shows a waveform-like animation.
/// The recognised text is delivered via [onResult] callbacks.
class VoiceInputButton extends StatefulWidget {
  const VoiceInputButton({
    super.key,
    required this.voiceInputService,
    required this.onResult,
    this.onRecordingStarted,
    this.onRecordingStopped,
    this.size = 56,
  });

  final VoiceInputService voiceInputService;

  /// Called with each recognised phrase. [isFinal] is `true` on the final
  /// result for the current utterance.
  final void Function(String text, bool isFinal) onResult;

  /// Notify the composer so it can preserve any typed draft.
  final VoidCallback? onRecordingStarted;
  final VoidCallback? onRecordingStopped;

  /// Diameter of the button in logical pixels.
  final double size;

  @override
  State<VoiceInputButton> createState() => _VoiceInputButtonState();
}

class _VoiceInputButtonState extends State<VoiceInputButton>
    with SingleTickerProviderStateMixin {
  bool _listening = false;
  bool _starting = false;
  bool _startingNotified = false;
  bool _cancellingStart = false;
  int _startEpoch = 0;
  Future<void> _pendingFinalStop = Future<void>.value();
  late AnimationController _pulse;
  late Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    )..repeat(reverse: true);
    _scale = Tween<double>(begin: 1.0, end: 1.15).animate(
      CurvedAnimation(parent: _pulse, curve: Curves.easeInOut),
    );
    _pulse.stop();
  }

  @override
  void dispose() {
    // A route change must never strand the native recorder open in a hidden
    // chat. The final-result stop is already tracked by _pendingFinalStop.
    _startEpoch++;
    if (_starting || (_listening && widget.voiceInputService.isListening)) {
      unawaited(widget.voiceInputService.stopListening().catchError(
        (Object error) => debugPrint('[VOICE_DICTATION_STOP_WARN] $error'),
      ));
    }
    _pulse.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_cancellingStart) return;
    if (_starting) {
      _cancellingStart = true;
      final epoch = ++_startEpoch;
      final notified = _startingNotified;
      _startingNotified = false;
      try {
        await widget.voiceInputService.stopListening();
      } finally {
        if (mounted && epoch == _startEpoch) {
          _cancellingStart = false;
          _starting = false;
          if (notified) {
            _pulse.stop();
            setState(() => _listening = false);
            widget.onRecordingStopped?.call();
          }
        }
      }
      return;
    }
    if (_listening) {
      _startEpoch++;
      try {
        await widget.voiceInputService.stopListening();
      } finally {
        if (mounted) {
          _pulse.stop();
          setState(() => _listening = false);
          widget.onRecordingStopped?.call();
        }
      }
      return;
    }

    // A final Sherpa result stops the UI immediately, but the native
    // stream teardown is asynchronous. Keep ownership through permission
    // and initialization as well so leaving/cancelling cannot start late.
    _starting = true;
    final epoch = ++_startEpoch;
    bool current() => mounted && epoch == _startEpoch;
    var receivedFinalResult = false;
    try {
      await _pendingFinalStop;
      if (!current()) return;
      _startingNotified = true;
      widget.onRecordingStarted?.call();
      await widget.voiceInputService.startListening(
        onResult: (text, isFinal) {
          if (!current()) return;
          widget.onResult(text, isFinal);
          if (isFinal && !receivedFinalResult) {
            receivedFinalResult = true;
            _startingNotified = false;
            _pulse.stop();
            setState(() => _listening = false);
            widget.onRecordingStopped?.call();
            // The final callback must unwind before native stream reset/free.
            final inputService = widget.voiceInputService;
            _pendingFinalStop = Future<void>.delayed(Duration.zero, () async {
              try {
                await inputService.stopListening();
              } catch (error) {
                debugPrint('[VOICE_DICTATION_STOP_WARN] $error');
              }
            });
          }
        },
      );
      if (!current()) return;
      final started =
          widget.voiceInputService.isListening && !receivedFinalResult;
      if (started) {
        _pulse.repeat(reverse: true);
      } else {
        _pulse.stop();
        if (!receivedFinalResult && _startingNotified) {
          _startingNotified = false;
          widget.onRecordingStopped?.call();
        }
      }
      setState(() => _listening = started);
    } on SttLanguageConfigurationException catch (error) {
      if (current()) {
        _pulse.stop();
        setState(() => _listening = false);
        if (_startingNotified) widget.onRecordingStopped?.call();
        _startingNotified = false;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
    } catch (_) {
      if (current()) {
        _pulse.stop();
        setState(() => _listening = false);
        if (_startingNotified) widget.onRecordingStopped?.call();
        _startingNotified = false;
        rethrow;
      }
    } finally {
      if (epoch == _startEpoch) {
        _starting = false;
        _startingNotified = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = _listening
        ? theme.colorScheme.error
        : theme.colorScheme.primary;

    return ScaleTransition(
      scale: _listening ? _scale : const AlwaysStoppedAnimation(1.0),
      child: SizedBox.square(
        dimension: widget.size,
        child: FloatingActionButton(
          heroTag: 'voice_input_btn',
          backgroundColor: color,
          foregroundColor: Colors.white,
          onPressed: _toggle,
          tooltip: _listening ? 'Stop recording' : 'Start voice input',
          child: Icon(_listening ? Icons.mic_off : Icons.mic),
        ),
      ),
    );
  }
}
