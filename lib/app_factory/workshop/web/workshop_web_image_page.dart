import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../features/image_studio/image_studio_engine.dart';
import '../../../features/image_studio/image_studio_raster.dart';
import 'workshop_web_download.dart';

class WorkshopWebImagePage extends StatefulWidget {
  const WorkshopWebImagePage({super.key});

  @override
  State<WorkshopWebImagePage> createState() => _WorkshopWebImagePageState();
}

class _WorkshopWebImagePageState extends State<WorkshopWebImagePage> {
  static const _commands = <String, ImageStudioRasterOperation>{
    'schiarisci la foto': ImageStudioRasterOperation.brighten,
    'scurisci la foto': ImageStudioRasterOperation.darken,
    'ruota a destra': ImageStudioRasterOperation.rotateRight,
    'ruota a sinistra': ImageStudioRasterOperation.rotateLeft,
    'specchia orizzontalmente': ImageStudioRasterOperation.mirror,
    'ridimensiona a 1024 px': ImageStudioRasterOperation.resize,
  };
  final _prompt = TextEditingController();
  Uint8List? _original;
  Uint8List? _revision;
  bool _busy = false;
  bool _showOriginal = false;
  String? _error;

  Future<void> _pick() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
        withReadStream: true,
        withData: false,
      );
      if (selection == null || !mounted) return;
      final file = selection.files.single;
      final stream = file.readStream;
      if (file.size > ImageStudioEngine.maxImageBytes || stream == null) {
        throw const FormatException('Image input exceeds budget');
      }
      final contents = BytesBuilder(copy: false);
      await for (final chunk in stream) {
        if (contents.length + chunk.length > ImageStudioEngine.maxImageBytes) {
          throw const FormatException('Image input exceeds budget');
        }
        contents.add(chunk);
      }
      final bytes = contents.takeBytes();
      ImageStudioEngine.extension(bytes);
      if (mounted)
        setState(() {
          _original = bytes;
          _revision = null;
          _showOriginal = false;
        });
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Carica un file JPG, PNG o WebP fino a 20 MB.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    final source = _revision ?? _original;
    if (_busy || source == null) return;
    final command =
        _prompt.text.toLowerCase().trim().replaceFirst(RegExp(r'[.!]$'), '');
    final operation = _commands[command];
    if (operation == null) {
      setState(() => _error = 'Scegli uno dei ritocchi disponibili.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await ImageStudioRaster.apply(source, operation);
      if (mounted)
        setState(() {
          _revision = bytes;
          _showOriginal = false;
          _prompt.clear();
        });
    } catch (_) {
      if (mounted)
        setState(() => _error =
            'Modifica non riuscita. Controlla il formato e le dimensioni della foto.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preview = _showOriginal ? _original : _revision ?? _original;
    return Scaffold(
      appBar: AppBar(title: const Text('Image Studio')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextButton.icon(
            onPressed: _busy ? null : _pick,
            icon: const Icon(Icons.upload_file),
            label: const Text('Carica fotografia'),
          ),
          if (_original != null) ...[
            TextField(
              controller: _prompt,
              enabled: !_busy,
              maxLength: 100,
              onSubmitted: (_) => _apply(),
              decoration:
                  const InputDecoration(labelText: 'Ritocco fotografico'),
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final command in _commands.keys)
                  ActionChip(
                    label: Text(command),
                    onPressed: _busy ? null : () => _prompt.text = command,
                  ),
              ],
            ),
            FilledButton(
                onPressed: _busy ? null : _apply, child: const Text('Applica')),
          ],
          if (_busy)
            const LinearProgressIndicator(
                semanticsLabel: 'Elaborazione immagine'),
          if (_error case final error?) Text(error),
          if (preview != null)
            Image.memory(preview,
                height: 360,
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) =>
                    const Text('Anteprima non disponibile.')),
          if (_revision case final revision?) ...[
            const Text('Revisione esportabile'),
            SwitchListTile(
              title: const Text('Mostra originale'),
              value: _showOriginal,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _showOriginal = value),
            ),
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () => downloadWorkshopFile(
                      revision, 'foto-aivexus.png', 'image/png'),
              child: const Text('Scarica PNG'),
            ),
          ],
        ],
      ),
    );
  }
}
