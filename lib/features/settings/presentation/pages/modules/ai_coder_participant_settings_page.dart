import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:ai_orchestrator/core/diagnostics/ai_coder_participant/aio_participant_bridge.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/features/local_ai/domain/repositories/local_ai_repository.dart';
import 'package:ai_orchestrator/injection_container.dart' as di;

/// Explicit owner-only pairing surface. Not part of ordinary release builds.
/// Secrets remain in process memory, never displayed or restored at startup.
class AiCoderParticipantSettingsPage extends StatefulWidget {
  const AiCoderParticipantSettingsPage({super.key});
  static const buildEnabled = bool.fromEnvironment(
    'AIVEXUS_CODER_LOCAL_PARTICIPANT', defaultValue: false,
  );

  @override
  State<AiCoderParticipantSettingsPage> createState() =>
      _AiCoderParticipantSettingsPageState();
}

class _AiCoderParticipantSettingsPageState
    extends State<AiCoderParticipantSettingsPage> {
  static AioParticipantBridgeServer? _bridge;
  static bool _transitioning = false;
  String? _message;

  Future<void> _enable() async {
    if (!AiCoderParticipantSettingsPage.buildEnabled || !Platform.isWindows ||
        _transitioning || _bridge != null) return;
    setState(() {
      _transitioning = true;
      _message = null;
    });
    try {
      final dispatcher = AioParticipantLocalDispatcher(
        loadSelected: () async {
          final result = await di.sl<LocalAiRepository>().getSelectedModel();
          return result.fold((_) => null, (model) {
            final path = model?.localPath;
            if (model == null || !model.isDownloaded ||
                path == null || path.trim().isEmpty) return null;
            return AioParticipantModel(model.effectiveRuntimeModelId, path);
          });
        },
        infer: (request) => di.sl<InferenceService>().stream(request),
      );
      final bridge = AioParticipantBridgeServer(
        token: AioParticipantBridgeServer.freshKey(),
        dispatcher: dispatcher,
      );
      await bridge.start();
      _bridge = bridge;
    } catch (_) {
      _message = 'Connessione locale non disponibile. Nessun servizio remoto avviato.';
    } finally {
      _transitioning = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _revoke() async {
    if (_transitioning || _bridge == null) return;
    setState(() {
      _transitioning = true;
      _message = null;
    });
    try {
      await _bridge!.stop();
      _bridge = null;
      _message = 'Sessione revocata.';
    } catch (_) {
      _bridge = null;
      _message = 'Accesso revocato; verifica nella diagnostica se il motore è ancora in arresto.';
    } finally {
      _transitioning = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _copy() async {
    final bridge = _bridge;
    if (_transitioning || bridge == null || !bridge.isRunning) return;
    try {
      await Clipboard.setData(ClipboardData(text: bridge.token));
      if (mounted) setState(() {
        _message = 'Codice copiato. Incollalo solo in AI Coder sullo stesso PC.';
      });
    } catch (_) {
      if (mounted) setState(() {
        _message = 'Copia non disponibile. Nessun codice condiviso.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _bridge?.isRunning == true;
    return Scaffold(
      appBar: AppBar(title: const Text('AI Coder — partecipante locale (test)')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('La sessione consente a AI Coder di inviare soltanto '
              'domande che scegli esplicitamente, tramite il codice temporaneo '
              'e la connessione locale 127.0.0.1.'),
          const SizedBox(height: 12),
          const Text('LOCAL: disponibile con il modello selezionato. '
              'CLOUD e HYBRID: non disponibili in questo collaudo. '
              'Nessun invio automatico di cronologia, repository, documenti o '
              'credenziali; nessun costo API.'),
          const SizedBox(height: 12),
          const Text('Il codice autorizza la sessione locale: non condividerlo. '
              'La sessione resta attiva fino a Revoca o chiusura dell’app; '
              'non viene ripristinata al riavvio.'),
          const SizedBox(height: 20),
          if (_transitioning) const LinearProgressIndicator(),
          if (!enabled)
            FilledButton(
              onPressed: _transitioning ? null : _enable,
              child: const Text('Autorizza una sessione LOCAL'),
            )
          else ...[
            FilledButton(
              onPressed: _transitioning ? null : _copy,
              child: const Text('Copia codice temporaneo'),
            ),
            OutlinedButton(
              onPressed: _transitioning ? null : _revoke,
              child: const Text('Revoca e interrompi richiesta'),
            ),
          ],
          if (_message != null) Text(_message!),
        ],
      ),
    );
  }
}
