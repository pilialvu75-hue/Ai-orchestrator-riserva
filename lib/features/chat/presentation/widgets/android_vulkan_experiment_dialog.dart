import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';

typedef VulkanExperimentRunner = Stream<InferenceResponse> Function(
    String prompt, CancellationToken token);

/// One explicit local question, intentionally outside the saved conversation.
/// No automatic re-send or fallback, and no global setting change.
class AndroidVulkanExperimentDialog extends StatefulWidget {
  const AndroidVulkanExperimentDialog({super.key, required this.modelLabel,
    required this.run});
  final String modelLabel;
  final VulkanExperimentRunner run;

  @override
  State<AndroidVulkanExperimentDialog> createState() =>
      _AndroidVulkanExperimentDialogState();
}

class _AndroidVulkanExperimentDialogState extends State<AndroidVulkanExperimentDialog> {
  final _prompt = TextEditingController();
  final _token = CancellationToken();
  bool _started = false, _running = false;
  String _result = '';

  @override
  void dispose() {
    _token.cancel();
    _prompt.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final prompt = _prompt.text.trim();
    if (_started || prompt.isEmpty || prompt.length > 300) return;
    setState(() { _started = true; _running = true; });
    final timer = Timer(const Duration(minutes: 2), _token.cancel);
    var completed = false;
    try {
      await for (final chunk in widget.run(prompt, _token)) {
        if (!mounted) break;
        if (chunk.isFinal && chunk.terminalState == InferenceTerminalState.success) completed = true;
        if (chunk.isError || (chunk.isFinal &&
            chunk.terminalState != InferenceTerminalState.success)) {
          setState(() => _result = chunk.errorMessage ?? 'Esperimento non riuscito.');
          continue;
        }
        if (chunk.text.isNotEmpty) {
          setState(() {
            if (chunk.isFinal) {
              _result = chunk.text;
            } else {
              _result += chunk.text;
            }
          });
        }
      }
      if (mounted && !completed) {
        setState(() => _result = _token.isCancelled
            ? 'Esperimento annullato.\n$_result' :
              _result.isEmpty ? 'Nessuna risposta completa ricevuta.' : _result);
      }
    } catch (error) {
      if (mounted) setState(() => _result = 'Esperimento non riuscito: $error');
    } finally {
      timer.cancel();
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_running,
    child: AlertDialog(
      title: Text('Prova Vulkan · ${widget.modelLabel}'),
      content: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Un solo tentativo locale. La stima prudenziale del peso del '
              'modello può essere superata; le protezioni sulla pressione RAM restano. '
              'L’app potrebbe chiudersi. Non si riprova automaticamente su CPU sola, Cloud o un altro modello. Vulkan usa comunque memoria condivisa e buffer CPU. '
              'La risposta non viene salvata nella chat. Annulla può attendere la fine del caricamento nativo.'),
          const SizedBox(height: 12),
          TextField(controller: _prompt, enabled: !_started, maxLength: 300,
            minLines: 1, maxLines: 3, decoration: const InputDecoration(labelText: 'Domanda breve')),
          if (_running) const LinearProgressIndicator(),
          if (_result.isNotEmpty) SelectableText(_result),
        ],
      )),
      actions: [
        if (!_started) FilledButton(
          key: const ValueKey('android-vulkan-experiment-confirm'),
          onPressed: _start, child: const Text('Accetto il rischio e provo')),
        if (_running) TextButton(
          onPressed: _token.cancel, child: const Text('Annulla tentativo')),
        if (!_running) TextButton(
          onPressed: () => Navigator.of(context).pop(), child: const Text('Chiudi')),
      ],
    ),
  );
}
