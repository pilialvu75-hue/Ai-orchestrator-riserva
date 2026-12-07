import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'workshop_craft_comparison.dart';
import 'workshop_craft_comparison_runner.dart';

/// Explicit owner-operated interface; no Assistant tool access or auto-run.
final class WorkshopCraftComparisonPage extends StatefulWidget {
  const WorkshopCraftComparisonPage({super.key});

  @override
  State<WorkshopCraftComparisonPage> createState() =>
      _WorkshopCraftComparisonPageState();
}

class _WorkshopCraftComparisonPageState
    extends State<WorkshopCraftComparisonPage> {
  final _paths = List<String?>.filled(3, null);
  bool _busy = false;
  bool _failed = false;
  WorkshopCraftComparison? _result;

  Future<void> _pick(int index) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: index == 0 ? FileType.any : FileType.custom,
        allowedExtensions: index == 0 ? null : const ['json'],
        withData: false,
      );
      if (!mounted || picked == null) return;
      final path = picked.files.single.path;
      if (path == null) throw const FormatException('No local file path.');
      setState(() {
        _paths[index] = path;
        _result = null;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _compare() async {
    if (_busy || _paths.any((path) => path == null)) return;
    setState(() {
      _busy = true;
      _failed = false;
      _result = null;
    });
    try {
      final result = await runCraftComparison(
        executable: _paths[0]!,
        olderPath: _paths[1]!,
        newerPath: _paths[2]!,
      );
      if (mounted) setState(() => _result = result);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('Confronta audit Craft')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Usa il motore originale Craft Anything installato sul computer. '
            'Seleziona solo un eseguibile CLI di provenienza fidata e due '
            'esportazioni JSON dei tuoi progetti. Nessuna installazione automatica.',
          ),
          const SizedBox(height: 12),
          for (var index = 0; index < 3; index++)
            OutlinedButton(
              onPressed: _busy ? null : () => _pick(index),
              child: Text(
                ['Seleziona Craft CLI', 'Seleziona audit precedente',
                 'Seleziona audit recente'][index] +
                    (_paths[index] == null ? '' : ' — selezionato'),
              ),
            ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _busy ||
                    !craftComparisonAvailable ||
                    _paths.any((path) => path == null)
                ? null
                : _compare,
            child: const Text('Confronta con Craft Anything'),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_failed)
            const Text(
              'Confronto non riuscito. Verifica la versione del CLI, '
              'i file selezionati e i limiti di dimensione.',
            ),
          if (result != null) ...[
            const SizedBox(height: 12),
            Text('Precedente: ${result.older}'),
            Text('Recente: ${result.newer}'),
            Text('Aggiunte: ${result.added}'),
            Text('Rimosse: ${result.removed}'),
            Text('Modificate: ${result.changed}'),
            Text('Invariate: ${result.unchanged}'),
            Text('Integrità non verificata: ${result.integrityFailures}'),
            Text('Hash non corrispondenti: ${result.tampered}'),
          ],
          const SizedBox(height: 12),
          const Text(
            'Le differenze non dimostrano automaticamente una regressione. '
            'Il confronto non certifica una build né modifica il progetto.',
          ),
        ],
      ),
    );
  }
}
