import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';

typedef VulkanExperimentRunner = Stream<InferenceResponse> Function(
    String prompt, CancellationToken token);

/// One explicit local question, intentionally outside the saved conversation.
/// No automatic re-send or fallback, and no global setting change.
class AndroidVulkanExperimentDialog extends StatefulWidget {
  const AndroidVulkanExperimentDialog({super.key, required this.modelLabel,
    required VulkanExperimentRunner run, this.runBoundedProbe,
    this.runMatchedFourThreadProbe, this.armStockFourThreadPilot}) : run = run;
  const AndroidVulkanExperimentDialog.bounded({super.key, required this.modelLabel,
    required VulkanExperimentRunner runBoundedProbe,
    this.runMatchedFourThreadProbe, this.armStockFourThreadPilot}) : run = null,
      runBoundedProbe = runBoundedProbe;
  final String modelLabel;
  final VulkanExperimentRunner? run;
  final VulkanExperimentRunner? runBoundedProbe;
  final VulkanExperimentRunner? runMatchedFourThreadProbe;
  final VoidCallback? armStockFourThreadPilot;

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

  Future<void> _start({bool boundedProbe = false, bool matchedFourThread = false}) async {
    final runner = matchedFourThread ? widget.runMatchedFourThreadProbe :
        boundedProbe ? widget.runBoundedProbe : widget.run;
    if (runner == null) return;
    final prompt = matchedFourThread ? AndroidVulkanExperimentPermit.matchedFourThreadPrompt :
        _prompt.text.trim();
    if (_started || prompt.isEmpty || prompt.length > 300) return;
    setState(() { _started = true; _running = true; });
    final timer = Timer(const Duration(minutes: 2), _token.cancel);
    var completed = false;
    try {
      await for (final chunk in runner(prompt, _token)) {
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
          if (widget.run != null) const Text('Un solo tentativo locale. La stima prudenziale del peso del '
              'modello può essere superata; le protezioni sulla pressione RAM restano. '
              'L’app potrebbe chiudersi. Non si riprova automaticamente su CPU sola, Cloud o un altro modello. Vulkan usa comunque memoria condivisa e buffer CPU. '
              'La risposta non viene salvata nella chat. Annulla può attendere la fine del caricamento nativo.'),
          if (widget.run == null) const Text('Un solo tentativo locale. Anche con le protezioni attive, '
              'l’app potrebbe chiudersi. Nessun ripiego automatico su CPU sola, Cloud o altri modelli. '
              'La risposta non viene salvata nella chat. Annulla può attendere la fine del caricamento nativo.'),
          if (widget.runBoundedProbe != null) ...[
            const SizedBox(height: 8),
            const Text('La prova adattativa verifica la RAM e la temperatura, '
                'sceglie i layer reali disponibili fino a 14 e richiede un motore non residente. '
                'Questa prova confronta batch logico 128 (microbatch 16 invariato), '
                'con 16 MiB di riserva aggiuntiva. '
                'La stima di memoria resta obbligatoria e non si riavvia una sessione sana.'),
          ],
          if (widget.runMatchedFourThreadProbe != null) const Text(
            'Confronto 4 thread: usa la domanda campione fissa del test precedente, '
            'non il testo qui sotto. Avvia un solo tentativo solo se la stima consente '
            'almeno 5 layer e ne usa esattamente 5; batch 128, microbatch 16 e contesto 1536 invariati.'),
          const SizedBox(height: 12),
          TextField(controller: _prompt, enabled: !_started, maxLength: 300,
            minLines: 1, maxLines: 3, decoration: const InputDecoration(labelText: 'Domanda breve')),
          if (_running) const LinearProgressIndicator(),
          if (_result.isNotEmpty) SelectableText(_result),
        ],
      )),
      actions: [
        if (!_started && widget.runBoundedProbe != null)
          FilledButton(key: const ValueKey('android-vulkan-probe-confirm'),
            onPressed: () => _start(boundedProbe: true),
            child: const Text('Accetto il rischio e provo (adattativa)')),
        if (!_started && widget.runMatchedFourThreadProbe != null)
          FilledButton(key: const ValueKey('android-vulkan-four-thread-confirm'),
            onPressed: () => _start(matchedFourThread: true),
            child: const Text('Accetto e provo 4 thread (5 layer)')),
        if (!_started && widget.armStockFourThreadPilot != null)
          OutlinedButton(
            key: const ValueKey('android-vulkan-arm-stock-four-thread'),
            onPressed: () {
              widget.armStockFourThreadPilot!();
              Navigator.of(context).pop();
            },
            child: const Text('Prossima chat locale: prova 4 thread')),
        if (!_started && widget.run != null) FilledButton(
          key: const ValueKey('android-vulkan-experiment-confirm'),
          onPressed: () => _start(), child: Text(widget.runBoundedProbe == null
              ? 'Accetto il rischio e provo' : 'Prova completa (rischio maggiore)')),
        if (_running) TextButton(
          onPressed: _token.cancel, child: const Text('Annulla tentativo')),
        if (!_running) TextButton(
          onPressed: () => Navigator.of(context).pop(), child: const Text('Chiudi')),
      ],
    ),
  );
}
