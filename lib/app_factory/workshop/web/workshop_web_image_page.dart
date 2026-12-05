import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_download.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_frame.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_raster.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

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
  Uint8List? _candidate;
  double? _selectionAspect;
  final _areas = <Rect>[];
  Offset? _firstCorner;
  bool _busy = false;
  bool _showOriginal = false;
  bool _cloudEdit = false;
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
      if (mounted) {
        setState(() {
          _original = bytes;
          _revision = null;
          _showOriginal = false;
          _selectionAspect = null;
          _clearAreas();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Carica un file JPG, PNG o WebP fino a 20 MB.');
      }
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
    if (_selectionAspect != null && _areas.isEmpty) {
      setState(() => _error = 'Seleziona almeno una zona da modificare.');
      return;
    }
    final areas = List<Rect>.of(_areas);
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Elaborare la foto con Cloudflare?'),
        content: const Text(
            'Il testo e una copia ridotta della foto saranno inviati a Workers AI.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Annulla')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Invia e modifica')),
        ],
      ),
    );
    if (approved != true || !mounted || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final client = http.Client();
    var errorMessage = 'Impossibile preparare la foto per la modifica.';
    try {
      final reference = await ImageStudioRaster.apply(
          source, ImageStudioRasterOperation.resize,
          maxSide: 511);
      if (!mounted) return;
      errorMessage =
          'Connessione a Image Studio interrotta. Verifica la sessione e riprova.';
      final request =
          http.Request('POST', Uri.base.resolve('/api/cantiere/image/edit'))
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/json'
            ..body = jsonEncode(
                {'prompt': prompt, 'reference': base64Encode(reference)});
      final response = await http.Response.fromStream(
        await client.send(request).timeout(const Duration(seconds: 90)),
      ).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        String? code;
        try {
          final data = jsonDecode(response.body);
          if (data is Map && data['error'] is String) {
            code = data['error'] as String;
          }
        } on FormatException {
          // Cloudflare can return an HTML error page instead of API JSON.
        }
        if (mounted) {
          setState(() {
            _error = switch ((response.statusCode, code)) {
              (401 || 403, _) =>
                'La modifica generativa richiede un account amministratore attivo.',
              (503, 'free_image_route_disabled') =>
                'La modifica generativa gratuita non è attiva.',
              (503, _) =>
                'Il motore di modifica non ha risposto. La foto è stata conservata.',
              (400, 'unsupported_image_frame') =>
                'Le proporzioni di questa foto non sono supportate.',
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
      errorMessage = 'Impossibile preparare la revisione per l’anteprima.';
      final png = await WorkshopWebImageFrame.render(
          source: source, result: image, areas: areas);
      if (mounted) {
        setState(() {
          _candidate = png;
          _showOriginal = false;
        });
      }
    } on ImageFrameMismatch {
      if (mounted) {
        setState(() => _error =
            'Il motore ha restituito un’inquadratura diversa. La foto è stata conservata.');
      }
    } catch (_) {
      if (mounted) setState(() => _error = errorMessage);
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _clearAreas() {
    _areas.clear();
    _firstCorner = null;
  }

  Future<void> _toggleSelection(bool enable, Uint8List source) async {
    setState(() {
      _error = null;
      _showOriginal = false;
      _clearAreas();
      _selectionAspect = null;
      _busy = enable;
    });
    if (!enable) return;
    try {
      final ratio = await WorkshopWebImageFrame.aspectRatio(source);
      if (mounted) setState(() => _selectionAspect = ratio);
    } catch (_) {
      if (mounted) setState(() => _error = 'Impossibile leggere la foto.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _selectionPreview(Uint8List bytes, double aspect) {
    return LayoutBuilder(builder: (context, constraints) {
      final width = math.min(constraints.maxWidth, 420 * aspect);
      final height = width / aspect;
      final color = Theme.of(context).colorScheme.primary;
      return Center(
        child: SizedBox(
          width: width,
          height: height,
          child: GestureDetector(
            // A semantic tap targets the center of the image. Selecting a
            // region requires the actual pointer position.
            excludeFromSemantics: true,
            behavior: HitTestBehavior.opaque,
            onTapUp: _busy
                ? null
                : (event) => setState(() {
                      final point = Offset(event.localPosition.dx / width,
                          event.localPosition.dy / height);
                      if (_firstCorner case final first?) {
                        final area = Rect.fromPoints(first, point);
                        if (area.width >= 0.015 && area.height >= 0.015) {
                          _areas.add(area);
                        }
                        _firstCorner = null;
                      } else {
                        _firstCorner = point;
                      }
                    }),
            child: Stack(fit: StackFit.expand, children: [
              Image.memory(bytes, fit: BoxFit.fill),
              for (final area in _areas)
                Positioned.fromRect(
                  rect: Rect.fromLTRB(area.left * width, area.top * height,
                      area.right * width, area.bottom * height),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: color.withAlpha(55),
                      border: Border.all(color: color, width: 2),
                    ),
                  ),
                ),
              if (_firstCorner case final first?)
                Positioned(
                  left: first.dx * width - 4,
                  top: first.dy * height - 4,
                  child: Icon(Icons.add, size: 12, color: color),
                ),
            ]),
          ),
        ),
      );
    });
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final source = _revision ?? _original;
    final candidate = _candidate;
    final preview = candidate == null
        ? (_showOriginal ? _original : source)
        : (_showOriginal ? source : candidate);
    return Scaffold(
      appBar: AppBar(title: const Text('Image Studio')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextButton.icon(
            onPressed: _busy || candidate != null ? null : _pick,
            icon: const Icon(Icons.upload_file),
            label: const Text('Carica fotografia'),
          ),
          if (source != null && candidate == null) ...[
            SwitchListTile(
              title: const Text('Modifica generativa'),
              value: _cloudEdit,
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                        _cloudEdit = value;
                        _error = null;
                        _prompt.clear();
                        _selectionAspect = null;
                        _clearAreas();
                      }),
            ),
            if (_cloudEdit)
              SwitchListTile(
                title: const Text('Modifica solo le zone selezionate'),
                value: _selectionAspect != null,
                onChanged:
                    _busy ? null : (value) => _toggleSelection(value, source),
              ),
            TextField(
              controller: _prompt,
              enabled: !_busy,
              maxLength: _cloudEdit ? 500 : 100,
              onSubmitted: (_) => _cloudEdit ? _applyCloudEdit() : _apply(),
              decoration: InputDecoration(
                labelText: _cloudEdit
                    ? 'Descrivi cosa cambiare nella foto'
                    : 'Ritocco fotografico',
              ),
            ),
            if (!_cloudEdit)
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
                onPressed:
                    _busy ? null : (_cloudEdit ? _applyCloudEdit : _apply),
                child: const Text('Applica')),
          ],
          if (_busy)
            const LinearProgressIndicator(
                semanticsLabel: 'Elaborazione immagine'),
          if (_error case final error?) Text(error),
          if (_selectionAspect case final aspect?
              when candidate == null && source != null) ...[
            Text(_firstCorner == null
                ? 'Tocca due angoli opposti per selezionare una zona, ad esempio capelli o barba.'
                : 'Tocca l’angolo opposto per completare la selezione.'),
            _selectionPreview(source, aspect),
            TextButton(
              onPressed: _busy ? null : () => setState(_clearAreas),
              child: const Text('Cancella selezione'),
            ),
          ] else if (preview != null)
            Image.memory(preview,
                height: 360,
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) =>
                    const Text('Anteprima non disponibile.')),
          if (candidate != null) ...[
            SwitchListTile(
              title: const Text('Mostra foto prima del ritocco'),
              value: _showOriginal,
              onChanged: (value) => setState(() => _showOriginal = value),
            ),
            Wrap(spacing: 8, children: [
              FilledButton(
                onPressed: () => setState(() {
                  _revision = candidate;
                  _candidate = null;
                  _showOriginal = false;
                  _clearAreas();
                  _prompt.clear();
                }),
                child: const Text('Conserva modifica'),
              ),
              OutlinedButton(
                onPressed: () => setState(() {
                  _candidate = null;
                  _showOriginal = false;
                }),
                child: const Text('Scarta modifica'),
              ),
            ]),
          ] else if (_revision case final revision?) ...[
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
