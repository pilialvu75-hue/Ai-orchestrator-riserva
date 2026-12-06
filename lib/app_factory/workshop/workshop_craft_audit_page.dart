import 'dart:typed_data';

import 'workshop_craft_comparison_page.dart';
import 'workshop_craft_comparison_runner.dart';

import 'package:ai_orchestrator/app_factory/workshop/workshop_craft_audit_intake.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

/// Explicit local import only. Never executes Craft, sends data to an AI,
/// attaches it to a project, or changes the build verification state.
final class WorkshopCraftAuditPage extends StatefulWidget {
  const WorkshopCraftAuditPage({
    super.key,
    this.load = pickCraftAudit,
  });

  final Future<WorkshopCraftAuditSummary?> Function() load;

  @override
  State<WorkshopCraftAuditPage> createState() => _WorkshopCraftAuditPageState();
}

Future<WorkshopCraftAuditSummary?> pickCraftAudit() async {
  final selection = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['json'],
    withData: false,
    withReadStream: true,
  );
  if (selection == null) return null;
  final file = selection.files.single;
  final stream = file.readStream;
  if (file.size > WorkshopCraftAuditIntake.maxBytes || stream == null) {
    throw const FormatException('Unsupported or oversized audit file.');
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (chunk.length > WorkshopCraftAuditIntake.maxBytes - bytes.length) {
      throw const FormatException('Audit export exceeds size limit.');
    }
    bytes.add(chunk);
  }
  return WorkshopCraftAuditIntake.inspect(bytes.takeBytes());
}

class _WorkshopCraftAuditPageState extends State<WorkshopCraftAuditPage> {
  WorkshopCraftAuditSummary? _summary;
  bool _busy = false;
  bool _failed = false;

  Future<void> _import() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
      _summary = null;
    });
    try {
      final summary = await widget.load();
      if (mounted) setState(() => _summary = summary);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    return Scaffold(
      appBar: AppBar(title: const Text('Audit Craft Anything')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Importa un export JSON delle evidenze di Craft Anything '
            '(versione 1, massimo 2 MiB). La lettura avviene in locale.',
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _import,
            icon: const Icon(Icons.file_open_outlined),
            label: const Text('Importa audit JSON'),
          ),
          if (craftComparisonAvailable)
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const WorkshopCraftComparisonPage(),
                        ),
                      ),
              icon: const Icon(Icons.compare_arrows),
              label: const Text('Confronta due audit'),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (_failed)
            const Text(
              'Importazione non riuscita: file non valido, troppo grande '
              'o lettura non disponibile sulla piattaforma.',
            ),
          if (summary != null) ...[
            const SizedBox(height: 16),
            Text('Evidenze dichiarate: ${summary.total}'),
            Text('Osservate: ${summary.observed}'),
            Text('Derivate: ${summary.derived}'),
            Text('Ipotizzate: ${summary.inferred}'),
            Text('Copertura incompleta: ${summary.incomplete}'),
            Text('Con limitazioni: ${summary.limited}'),
            Text('Questioni registrate: ${summary.unknowns}'),
          ],
          const SizedBox(height: 16),
          const Text(
            'Metadati esterni non verificati. Non certificano una build, '
            'non dimostrano una regressione e non autorizzano correzioni.',
          ),
        ],
      ),
    );
  }
}
