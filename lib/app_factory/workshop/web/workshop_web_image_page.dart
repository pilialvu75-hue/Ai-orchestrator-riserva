import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_download.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_viewer.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_status_ribbon.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_raster.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

class WorkshopWebImagePage extends StatefulWidget {
  const WorkshopWebImagePage({
    super.key,
    this.client,
    this.pickImage,
    this.exportImage,
  });

  final http.Client? client;
  final Future<Uint8List?> Function()? pickImage;
  final Future<void> Function(Uint8List png, bool jpeg)? exportImage;

  @override
  State<WorkshopWebImagePage> createState() => _WorkshopWebImagePageState();
}

class _WorkshopWebImagePageState extends State<WorkshopWebImagePage> {
  String _tr(String source) => WorkshopWebLanguageScope.tr(context, source);

  static const _commands = <String, ImageStudioRasterOperation>{
    'schiarisci la foto': ImageStudioRasterOperation.brighten,
    'scurisci la foto': ImageStudioRasterOperation.darken,
    'ruota a destra': ImageStudioRasterOperation.rotateRight,
    'ruota a sinistra': ImageStudioRasterOperation.rotateLeft,
    'specchia orizzontalmente': ImageStudioRasterOperation.mirror,
    'ridimensiona a 1024 px': ImageStudioRasterOperation.resize,
  };
  static const _aspectRatios = <String, (int, int)>{
    '1:1': (1, 1),
    '4:3': (4, 3),
    '3:4': (3, 4),
    '16:9': (16, 9),
    '9:16': (9, 16),
  };
  final _prompt = TextEditingController();
  String _aspectRatio = 'original';
  bool _downloadJpeg = false;
  Uint8List? _original;
  Uint8List? _revision;
  bool _busy = false;
  bool _showOriginal = false;
  bool _cloudEdit = false;
  String? _error;

  Future<Uint8List?> _pickOriginal() async {
    final selection = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
      withReadStream: true,
      withData: false,
    );
    if (selection == null) return null;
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
    return contents.takeBytes();
  }

  Future<void> _pick() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await (widget.pickImage ?? _pickOriginal)();
      if (bytes == null || !mounted) return;
      if (bytes.length > ImageStudioEngine.maxImageBytes) {
        throw const FormatException('Image input exceeds budget');
      }
      ImageStudioEngine.extension(bytes);
      setState(() {
        _original = bytes;
        _revision = null;
        _showOriginal = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Carica un file JPG, PNG o WebP fino a 20 MB.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _viewImage(Uint8List image) {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) => WorkshopWebImageViewer(
        bytes: image,
        title: _tr('Anteprima a schermo intero'),
        closeLabel: _tr('Chiudi anteprima'),
        zoomInLabel: _tr('Ingrandisci'),
        zoomOutLabel: _tr('Riduci'),
        resetLabel: _tr('Adatta allo schermo'),
        imageError: _tr('Anteprima non disponibile.'),
      ),
    ));
  }

  Future<void> _export(Uint8List revision) async {
    if (_busy) return;
    final jpeg = _downloadJpeg;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.exportImage case final export?) {
        await export(revision, jpeg);
      } else {
        await downloadWorkshopImage(revision, jpeg: jpeg);
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Impossibile scaricare l’immagine.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    final source = _revision ?? _original;
    if (_busy || source == null) return;
    final command =
        _prompt.text.toLowerCase().trim().replaceFirst(RegExp(r'[.!]$'), '');
    ImageStudioRasterOperation? operation = _commands[command];
    // Both the canonical Italian commands and localized command chips work.
    if (operation == null) {
      for (final entry in _commands.entries) {
        if (_tr(entry.key).toLowerCase().trim() == command) {
          operation = entry.value;
          break;
        }
      }
    }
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
      if (mounted) {
        setState(() {
          _revision = bytes;
          _showOriginal = false;
          _prompt.clear();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            'Modifica non riuscita. Controlla il formato e le dimensioni della foto.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyCloudEdit() async {
    final source = _revision ?? _original;
    final prompt = _prompt.text.trim();
    if (_busy || source == null || prompt.isEmpty || prompt.length > 500) {
      return;
    }
    final aspectRatio = _aspectRatio;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_tr('Elaborare la foto con Cloudflare?')),
        content: Text(_tr(
            'Il testo e una copia ridotta della foto saranno inviati a Workers AI.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_tr('Annulla'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_tr('Invia e modifica'))),
        ],
      ),
    );
    if (approved != true || !mounted || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final client = widget.client ?? http.Client();
    var errorMessage = 'Impossibile preparare la foto per la modifica.';
    try {
      final reference = await ImageStudioRaster.apply(
          source, ImageStudioRasterOperation.resize,
          maxSide: 511);
      if (!mounted) return;
      errorMessage =
          'Connessione a Image Studio interrotta. Verifica la sessione e riprova.';
      final requestId = base64UrlEncode(List<int>.generate(
        16,
        (_) => Random.secure().nextInt(256),
      )).replaceAll('=', '');
      final request =
          http.Request('POST', Uri.base.resolve('/api/cantiere/image/studio'))
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/json'
            ..headers['X-Aivexus-Image-Request-Id'] = requestId
            ..body = jsonEncode({
              'prompt': prompt,
              'reference': base64Encode(reference),
              if (aspectRatio != 'original') 'aspectRatio': aspectRatio,
            });
      final response = await http.Response.fromStream(
        await client.send(request).timeout(const Duration(seconds: 90)),
      ).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        String? errorCode;
        try {
          final body = jsonDecode(response.body);
          if (body is Map && body['error'] is String) {
            errorCode = body['error'] as String;
          }
        } catch (_) {
          // A login page or unexpected intermediary response is not a
          // provider-confirmed content decision.
        }
        if (mounted) {
          setState(() {
            _error = switch (response.statusCode) {
              401 ||
              403 =>
                'La modifica generativa richiede un account autorizzato.',
              409 => 'Richiesta immagini già inviata.',
              429 =>
                'Quota immagini giornaliera esaurita. Riprova dopo mezzanotte.',
              422 when errorCode == 'image_moderated' =>
                'Il servizio immagini ha bloccato la richiesta tramite il suo filtro.',
              503 when errorCode == 'free_image_route_disabled' =>
                'La rotta gratuita per le immagini non è disponibile.',
              503 when errorCode == 'image_provider_unavailable' =>
                'Il servizio immagini non ha completato la richiesta. La causa non è stata comunicata.',
              _ => 'Cloudflare non ha completato la modifica.',
            };
          });
        }
        return;
      }
      errorMessage = 'L’immagine restituita da Cloudflare non è leggibile.';
      final result = jsonDecode(response.body);
      if (result is! Map<String, dynamic> || result['image'] is! String) {
        throw const FormatException('Missing edited image');
      }
      final image = base64Decode(result['image'] as String);
      final png = await ImageStudioRaster.apply(
          image, ImageStudioRasterOperation.resize,
          maxSide: 4096);
      if (_aspectRatios[aspectRatio] case final ratio?) {
        // Raster resize produces a validated PNG. Check its actual output
        // ratio, and don't silently crop the provider's result.
        final dimensions = ByteData.sublistView(png);
        final width = dimensions.getUint32(16);
        final height = dimensions.getUint32(20);
        if (width * ratio.$2 != height * ratio.$1) {
          if (mounted) {
            setState(() => _error =
                'Il servizio immagini ha restituito un formato diverso da quello scelto.');
          }
          return;
        }
      }
      if (mounted) {
        setState(() {
          _revision = png;
          _showOriginal = false;
          _prompt.clear();
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = errorMessage);
    } finally {
      if (widget.client == null) client.close();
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
      appBar: AppBar(title: Text(_tr('Image Studio'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const WorkshopWebStatusRibbon(
            status: WorkshopWebRibbonStatus.inTrial,
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: _busy ? null : _pick,
            icon: const Icon(Icons.upload_file),
            label: Text(_tr('Carica fotografia')),
          ),
          if (_original != null) ...[
            SwitchListTile(
              title: Text(_tr('Modifica generativa')),
              value: _cloudEdit,
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                        _cloudEdit = value;
                        _error = null;
                        _prompt.clear();
                      }),
            ),
            if (_cloudEdit) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: const ValueKey('studio-image-aspect-ratio'),
                initialValue: _aspectRatio,
                isExpanded: true,
                decoration:
                    InputDecoration(labelText: _tr('Formato della foto')),
                items: [
                  DropdownMenuItem(
                    value: 'original',
                    child: Text(_tr('Automatico (da foto originale)')),
                  ),
                  for (final entry in {
                    '1:1': 'Quadrato',
                    '4:3': 'Orizzontale',
                    '3:4': 'Verticale',
                    '16:9': 'Orizzontale',
                    '9:16': 'Verticale',
                  }.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text('${entry.key} · ${_tr(entry.value)}'),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _aspectRatio = value!),
              ),
              const SizedBox(height: 8),
            ],
            TextField(
              controller: _prompt,
              enabled: !_busy,
              maxLength: _cloudEdit ? 500 : 100,
              onSubmitted: (_) => _cloudEdit ? _applyCloudEdit() : _apply(),
              decoration: InputDecoration(
                labelText: _cloudEdit
                    ? _tr('Descrivi cosa cambiare nella foto')
                    : _tr('Ritocco fotografico'),
              ),
            ),
            if (!_cloudEdit)
              Wrap(
                spacing: 8,
                children: [
                  for (final command in _commands.keys)
                    ActionChip(
                      label: Text(_tr(command)),
                      onPressed:
                          _busy ? null : () => _prompt.text = _tr(command),
                    ),
                ],
              ),
            FilledButton(
                onPressed:
                    _busy ? null : (_cloudEdit ? _applyCloudEdit : _apply),
                child: Text(_tr('Applica'))),
          ],
          if (_busy)
            LinearProgressIndicator(
                semanticsLabel: _tr('Elaborazione immagine')),
          if (_error case final error?) Text(_tr(error)),
          if (preview != null) ...[
            Semantics(
              button: true,
              label: _tr('Apri a schermo intero'),
              child: InkWell(
                key: const ValueKey('studio-image-preview'),
                onTap: () => _viewImage(preview),
                child: Image.memory(
                  preview,
                  height: 360,
                  fit: BoxFit.contain,
                  errorBuilder: (context, error, stackTrace) =>
                      Text(_tr('Anteprima non disponibile.')),
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => _viewImage(preview),
              icon: const Icon(Icons.fullscreen),
              label: Text(_tr('Apri a schermo intero')),
            ),
          ],
          if (_revision case final revision?) ...[
            Text(_tr('Revisione esportabile')),
            SwitchListTile(
              title: Text(_tr('Mostra originale')),
              value: _showOriginal,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _showOriginal = value),
            ),
            DropdownButtonFormField<bool>(
              key: const ValueKey('studio-image-download-format'),
              initialValue: _downloadJpeg,
              decoration: InputDecoration(labelText: _tr('Formato del file')),
              items: const [
                DropdownMenuItem(value: false, child: Text('PNG')),
                DropdownMenuItem(value: true, child: Text('JPG')),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _downloadJpeg = value!),
            ),
            OutlinedButton(
              onPressed: _busy ? null : () => _export(revision),
              child: Text(_tr(_downloadJpeg ? 'Scarica JPG' : 'Scarica PNG')),
            ),
          ],
        ],
      ),
    );
  }
}
