import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_status_ribbon.dart';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';

import '../../../features/image_studio/image_studio_engine.dart';
import '../../../features/image_studio/image_studio_local_edit.dart';
import '../../../features/image_studio/image_studio_raster.dart';
import 'workshop_web_download.dart';
import 'workshop_web_language.dart';
import 'workshop_web_image_viewer.dart';

class WorkshopWebImagePage extends StatefulWidget {
  const WorkshopWebImagePage({super.key, this.capturePhoto, this.makeCloudClient, this.loadPhoto});

  /// Optional adapter for a simulated provider transport in widget tests.
  final http.Client Function()? makeCloudClient;

  /// Optional capture adapter for tests; production uses the mobile picker.
  final Future<XFile?> Function()? capturePhoto;
  final Future<Uint8List?> Function()? loadPhoto;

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
  final _prompt = TextEditingController();
  Uint8List? _original;
  Uint8List? _revision;
  Uint8List? _proposal;
  bool get _controlsLocked => _busy || _proposal != null;
  bool _busy = false;
  bool _showOriginal = false;
  bool _cloudEdit = false;
  bool _wholePhotoEdit = false;
  String? _error;
  (int, int)? _quota;
  int _quotaRefresh = 0;
  ImageStudioLocalEdit? _localEdit;
  List<ImageStudioSelection> _regions = const [];
  String? _proposalPrompt;

  void _clearRegions() {
    _localEdit = null;
    _regions = const [];
    _proposalPrompt = null;
  }


  @override
  void initState() {
    super.initState();
    _refreshQuota();
  }

  Future<void> _refreshQuota() async {
    if (!kIsWeb || widget.makeCloudClient != null) return;
    final refresh = ++_quotaRefresh;
    final client = http.Client();
    try {
      final response = await client
          .get(Uri.base.resolve('/api/cantiere/image/studio'))
          .timeout(const Duration(seconds: 10));
      if (!mounted || refresh != _quotaRefresh) return;
      final body = response.statusCode == 200 ? jsonDecode(response.body) : null;
      final quota = body is Map ? body['quota'] : null;
      setState(() {
        _quota = switch (quota) {
          {'remaining': final int remaining, 'dailyLimit': final int limit}
              when remaining >= 0 && remaining <= limit => (remaining, limit),
          _ => null,
        };
      });
    } catch (_) {
      if (mounted && refresh == _quotaRefresh) setState(() => _quota = null);
    } finally {
      client.close();
    }
  }

  bool get _offersCamera =>
      widget.capturePhoto != null ||
      (kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS));

  Future<void> _pick({bool camera = false}) async {
    if (_controlsLocked) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final int size;
      final Stream<List<int>>? stream;
      if (camera) {
        final capture = widget.capturePhoto;
        final photo = await (capture != null
            ? capture()
            : ImagePicker().pickImage(
                source: ImageSource.camera,
                preferredCameraDevice: CameraDevice.rear,
              ));
        if (photo == null || !mounted) return;
        size = await photo.length();
        stream = photo.openRead();
      } else if (widget.loadPhoto case final load?) {
        final loaded = await load();
        if (loaded == null || !mounted) return;
        size = loaded.length;
        stream = Stream.value(loaded);
      } else {
        final selection = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
          withReadStream: true,
          withData: false,
        );
        if (selection == null || !mounted) return;
        final file = selection.files.single;
        size = file.size;
        stream = file.readStream;
      }
      if (!mounted) return;
      if (size > ImageStudioEngine.maxImageBytes || stream == null) {
        throw const FormatException('Image input exceeds budget');
      }
      final contents = BytesBuilder(copy: false);
      await for (final chunk in stream) {
        if (!mounted) return;
        if (contents.length + chunk.length > ImageStudioEngine.maxImageBytes) {
          throw const FormatException('Image input exceeds budget');
        }
        contents.add(chunk);
      }
      final bytes = contents.takeBytes();
      ImageStudioEngine.extension(bytes);
      if (mounted) {
        setState(() {
          _clearRegions();
          _original = bytes;
          _revision = null;
          _showOriginal = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = camera && error is! FormatException
              ? 'Fotocamera non disponibile. Puoi scegliere una foto dalla galleria.'
              : 'Carica un file JPG, PNG o WebP fino a 20 MB.';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    final source = _revision ?? _original;
    if (_controlsLocked || source == null) return;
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
      if (mounted)
        setState(() {
          _clearRegions();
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

  Future<void> _selectRegions({String? proposedFor}) async {
    final source = _revision ?? _original;
    if (_busy || source == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final suggestion = proposedFor == null
          ? null
          : await ImageStudioLocalEdit.suggestMainSubject(source, proposedFor);
      if (!mounted) return;
      if (proposedFor != null && suggestion == null) {
        setState(() => _error = 'Indica almeno una zona da modificare.');
        return;
      }
      final prepared = _localEdit ?? await ImageStudioLocalEdit.prepare(source);
      if (!mounted) return;
      final result = await showDialog<List<ImageStudioSelection>>(
        context: context,
        builder: (_) => _ImageRegionDialog(
          source: source,
          prepared: prepared,
          regions: suggestion == null ? _regions : [suggestion],
          proposed: suggestion != null,
          translate: _tr,
        ),
      );
      if (!mounted || result == null) return;
      if (result.isNotEmpty) {
        ImageStudioLocalEdit.coverageFor(prepared.width, prepared.height, result);
      }
      setState(() {
        _localEdit = prepared;
        _regions = result;
        _proposalPrompt = proposedFor;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Impossibile selezionare la zona della foto.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyCloudEdit() async {
    final source = _revision ?? _original;
    final prompt = _prompt.text.trim();
    if (_controlsLocked || source == null || prompt.isEmpty || prompt.length > 500)
      return;
    final localEdit = _localEdit;
    final regions = List<ImageStudioSelection>.of(_regions);
    final wholePhoto = _wholePhotoEdit;
    if (!wholePhoto && (localEdit == null || regions.isEmpty)) {
      await _selectRegions(proposedFor: prompt);
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_tr('Elaborare la foto con Cloudflare?')),
        content: Text(_tr('Il testo e una copia ridimensionata della foto saranno inviati a Workers AI.')),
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
    if (approved != true || !mounted || _controlsLocked) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final client = widget.makeCloudClient?.call() ?? http.Client();
    var errorMessage = 'Impossibile preparare la foto per la modifica.';
    try {
      // FLUX rejected small references in production. Scale only the copy
      // sent to Workers AI, staying below its 512-pixel input limit.
      final reference = wholePhoto
          ? await ImageStudioRaster.apply(source, ImageStudioRasterOperation.resize,
              minLongSide: 496, maxSide: 511)
          : localEdit!.reference;
      if (!mounted) return;
      errorMessage = 'Connessione a Image Studio interrotta. Verifica la sessione e riprova.';
      final requestId = base64UrlEncode(List<int>.generate(
        16, (_) => Random.secure().nextInt(256),
      )).replaceAll('=', '');
      final request =
          http.Request('POST', Uri.base.resolve('/api/cantiere/image/studio'))
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/json'
            ..headers['X-Aivexus-Image-Request-Id'] = requestId
            ..body = jsonEncode(
                {'prompt': prompt, 'reference': base64Encode(reference)});
      final response = await http.Response.fromStream(
        await client.send(request).timeout(const Duration(seconds: 90)),
      ).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        String? code;
        if (response.statusCode == 422 || response.statusCode == 503) {
          try {
            final body = jsonDecode(response.body);
            if (body is Map && body['error'] is String) {
              code = body['error'] as String;
            }
          } on FormatException {
            // An upstream error can return HTML instead of Image Studio JSON.
          }
        }
        if (mounted)
          setState(() {
            _error = switch ((response.statusCode, code)) {
              (401 || 403, _) =>
                'La modifica generativa richiede un account autorizzato.',
              (409, _) => 'Richiesta immagini già inviata.',
              (429, _) => 'Quota immagini giornaliera esaurita. Riprova dopo mezzanotte.',
              (503, 'free_image_route_disabled') =>
                'La modifica generativa gratuita è disattivata.',
              (503, 'image_provider_free_quota_exhausted') =>
                'Cloudflare ha esaurito la sua quota gratuita. La foto è stata conservata.',
              (503, 'image_provider_busy' || 'image_provider_timeout') =>
                'Workers AI è temporaneamente occupato. La foto è stata conservata.',
              (422, 'image_provider_content_refused') =>
                'Il filtro di Cloudflare ha rifiutato il ritocco. La foto è stata conservata.',
              (422 || 503, 'image_provider_input_rejected') =>
                'Cloudflare non ha accettato il formato della richiesta. La foto è stata conservata.',
              (422, _) =>
                'Cloudflare ha rifiutato questa richiesta di ritocco. La foto è stata conservata.',
              (503, 'image_provider_unavailable') =>
                'Workers AI non ha completato la modifica. La foto è stata conservata.',
              _ => 'Cloudflare non ha completato la modifica.',
            };
          });
        return;
      }
      errorMessage = 'L’immagine restituita da Cloudflare non è leggibile.';
      final result = jsonDecode(response.body);
      if (result is! Map<String, dynamic> || result['image'] is! String) {
        throw const FormatException('Missing edited image');
      }
      final image = base64Decode(result['image'] as String);
      errorMessage = 'Risultato non allineato: la foto non è stata modificata.';
      final png = wholePhoto
          ? await ImageStudioRaster.apply(image, ImageStudioRasterOperation.resize,
              maxSide: 4096)
          : await localEdit!.apply(source, image, regions);
      if (mounted)
        setState(() {
          _proposal = png;
        });
    } catch (_) {
      if (mounted) setState(() => _error = errorMessage);
    } finally {
      client.close();
      if (mounted) {
        setState(() => _busy = false);
        _refreshQuota();
      }
    }
  }

  void _resolveProposal({required bool keep}) {
    final proposal = _proposal;
    if (_busy || proposal == null) return;
    setState(() {
      if (keep) {
        _clearRegions();
        _revision = proposal;
        _showOriginal = false;
        _prompt.clear();
      }
      _proposal = null;
    });
  }

  void _openPreview() {
    final original = _original;
    if (original == null) return;
    final proposal = _proposal;
    final revision = proposal ?? _revision;
    final showOriginal = proposal == null && _showOriginal;
    final language = WorkshopWebLanguageScope.maybeOf(context);
    showDialog<void>(
      context: context,
      useSafeArea: false,
      builder: (_) => WorkshopWebImageViewer(
        original: original,
        revision: revision,
        showOriginal: showOriginal,
        translate: language?.text ?? (source) => source,
      ),
    );
  }

  @override
  void dispose() {
    _prompt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final proposal = _proposal;
    final preview = proposal ?? (_showOriginal ? _original : _revision ?? _original);
    return Scaffold(
      appBar: AppBar(title: Text(_tr('Image Studio'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const WorkshopWebStatusRibbon(
            status: WorkshopWebRibbonStatus.inTrial,
          ),
          const SizedBox(height: 8),
          if (_quota case (final remaining, final limit))
            Text('${_tr('Generazioni disponibili')} · $remaining/$limit'),
          if (_offersCamera)
            FilledButton.tonalIcon(
              onPressed: _controlsLocked ? null : () => _pick(camera: true),
              icon: const Icon(Icons.photo_camera_outlined),
              label: Text(_tr('Scatta una foto')),
            ),
          TextButton.icon(
            onPressed: _controlsLocked ? null : () => _pick(),
            icon: const Icon(Icons.upload_file),
            label: Text(
              _tr(_offersCamera ? 'Scegli dalla galleria' : 'Carica fotografia'),
            ),
          ),
          if (_original != null) ...[
            SwitchListTile(
              title: Text(_tr('Modifica generativa')),
              value: _cloudEdit,
              onChanged: _controlsLocked
                  ? null
                  : (value) => setState(() {
                        _cloudEdit = value;
                        _clearRegions();
                        _error = null;
                        _prompt.clear();
                      }),
            ),
            if (_cloudEdit)
              SwitchListTile(
                title: Text(_tr('Modifica tutta la foto')),
                value: _wholePhotoEdit,
                onChanged: _controlsLocked ? null : (value) => setState(() {
                  _wholePhotoEdit = value;
                  _clearRegions();
                }),
              ),
            TextField(
              controller: _prompt,
              enabled: !_controlsLocked,
              maxLength: _cloudEdit ? 500 : 100,
              onSubmitted: (_) => _cloudEdit ? _applyCloudEdit() : _apply(),
              onChanged: (value) {
                if (_proposalPrompt != null && value.trim() != _proposalPrompt) {
                  setState(_clearRegions);
                }
              },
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
                      onPressed: _controlsLocked ? null : () => _prompt.text = _tr(command),
                    ),
                ],
              ),
            if (_cloudEdit && !_wholePhotoEdit)
              OutlinedButton.icon(
                onPressed: _busy ? null : _selectRegions,
                icon: const Icon(Icons.crop_free),
                label: Text(_tr(_regions.isEmpty ? 'Indica le zone' : 'Rivedi le zone selezionate')),
              ),
            FilledButton(
                onPressed:
                    _controlsLocked ? null : (_cloudEdit ? _applyCloudEdit : _apply),
                child: Text(_tr('Applica'))),
          ],
          if (_busy)
            LinearProgressIndicator(
                semanticsLabel: _tr('Elaborazione immagine')),
          if (_error case final error?) Text(_tr(error)),
          if (proposal != null) ...[
            Text(_tr('Risultato da verificare')),
            Text(_tr('Confronta con l’originale. Se la persona non è riconoscibile, scarta il risultato.')),
            Wrap(
              children: [
                TextButton(
                  onPressed: () => _resolveProposal(keep: false),
                  child: Text(_tr('Scarta risultato')),
                ),
                FilledButton(
                  onPressed: () => _resolveProposal(keep: true),
                  child: Text(_tr('Usa risultato')),
                ),
              ],
            ),
          ],
          if (preview != null) ...[
            Image.memory(preview,
                height: 360,
                fit: BoxFit.contain,
                errorBuilder: (context, error, stackTrace) =>
                    Text(_tr('Anteprima non disponibile.'))),
            TextButton.icon(
              onPressed: _openPreview,
              icon: const Icon(Icons.fullscreen),
              label: Text(_tr(proposal == null ? 'Ingrandisci foto' : 'Confronta con l’originale')),
            ),
          ],
          if (proposal == null && _revision != null) ...[
            Text(_tr('Revisione esportabile')),
            SwitchListTile(
              title: Text(_tr('Mostra originale')),
              value: _showOriginal,
              onChanged: _controlsLocked
                  ? null
                  : (value) => setState(() => _showOriginal = value),
            ),
            OutlinedButton(
              onPressed: _busy
                  ? null
                  : () => downloadWorkshopFile(
                      _revision!, 'foto-aivexus.png', 'image/png'),
              child: Text(_tr('Scarica PNG')),
            ),
          ],
        ],
      ),
    );
  }
}

class _ImageRegionDialog extends StatefulWidget {
  const _ImageRegionDialog({
    required this.source,
    required this.prepared,
    required this.regions,
    required this.translate,
    this.proposed = false,
  });

  final Uint8List source;
  final ImageStudioLocalEdit prepared;
  final List<ImageStudioSelection> regions;
  final bool proposed;
  final String Function(String) translate;

  @override
  State<_ImageRegionDialog> createState() => _ImageRegionDialogState();
}

class _ImageRegionDialogState extends State<_ImageRegionDialog> {
  late final _regions = List<ImageStudioSelection>.of(widget.regions);
  Offset? _first;
  bool _oval = false;
  final _transform = TransformationController();

  void _zoom(double factor, Size size) {
    final current = _transform.value.getMaxScaleOnAxis();
    final next = (current * factor).clamp(1.0, 6.0).toDouble();
    if (next == 1) {
      _transform.value = Matrix4.identity();
      return;
    }
    final center = size.center(Offset.zero);
    final scene = _transform.toScene(center);
    _transform.value = Matrix4.identity()
      ..setEntry(0, 0, next)
      ..setEntry(1, 1, next)
      ..setEntry(2, 2, next)
      ..setEntry(0, 3, center.dx - scene.dx * next)
      ..setEntry(1, 3, center.dy - scene.dy * next);
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _pick(Offset local, Size size) {
    final next = Offset(
      (local.dx / size.width).clamp(0, 1).toDouble(),
      (local.dy / size.height).clamp(0, 1).toDouble(),
    );
    setState(() {
      if (_regions.length >= ImageStudioLocalEdit.maxRegions) return;
      if (_first case final first?) {
        final region = Rect.fromPoints(first, next);
        _first = null;
        if (region.width * widget.prepared.width >= 1 &&
            region.height * widget.prepared.height >= 1) _regions.add(ImageStudioSelection(region, oval: _oval));
      } else {
        _first = next;
      }
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.translate(widget.proposed ? 'Zona proposta' : 'Indica le zone')),
    content: SizedBox(
      width: 580,
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (widget.proposed)
            Text(widget.translate('Verifica la zona proposta sul dispositivo. Confermala o correggila prima di applicare la modifica.')),
          Text(widget.translate('Tocca due angoli per ogni zona. Il resto della foto rimane invariato.')),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, constraints) {
            final ratio = widget.prepared.width / widget.prepared.height;
            final w = min(constraints.maxWidth, 410.0 * ratio);
            final size = Size(w, w / ratio);
            return Column(mainAxisSize: MainAxisSize.min, children: [
              Wrap(alignment: WrapAlignment.center, children: [
                ChoiceChip(label: Text(widget.translate('Rettangolo')), selected: !_oval,
                  onSelected: _first == null ? (_) => setState(() => _oval = false) : null),
                ChoiceChip(label: Text(widget.translate('Ovale')), selected: _oval,
                  onSelected: _first == null ? (_) => setState(() => _oval = true) : null),
                IconButton(tooltip: widget.translate('Ingrandisci anteprima'),
                  icon: const Icon(Icons.zoom_in), onPressed: () => _zoom(1.6, size)),
                IconButton(tooltip: widget.translate('Riduci anteprima'),
                  icon: const Icon(Icons.zoom_out), onPressed: () => _zoom(1 / 1.6, size)),
                IconButton(tooltip: widget.translate('Ripristina dimensione'),
                  icon: const Icon(Icons.fit_screen),
                  onPressed: () => _transform.value = Matrix4.identity()),
              ]),
              SizedBox.fromSize(
                size: size,
                child: InteractiveViewer(
                  transformationController: _transform,
                  minScale: 1,
                  maxScale: 6,
                  child: GestureDetector(
                    key: const ValueKey('image-region-hit-area'),
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (details) => _pick(details.localPosition, size),
                    child: Stack(fit: StackFit.expand, children: [
                      Image.memory(widget.source, fit: BoxFit.fill),
                      IgnorePointer(
                        child: CustomPaint(painter: _ImageRegionPainter(List.of(_regions))),
                      ),
                      if (_first case final point?)
                        Positioned(
                          left: point.dx * w - 4,
                          top: point.dy * size.height - 4,
                          child: const IgnorePointer(
                            child: SizedBox(width: 8, height: 8,
                                child: ColoredBox(color: Color(0xff00f0ff))),
                          ),
                        ),
                    ]),
                  ),
                ),
              ),
            ]);
          }),
        ]),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _first == null && _regions.isEmpty ? null : () => setState(() {
          if (_first != null) {
            _first = null;
          } else {
            _regions.removeLast();
          }
        }),
        child: Text(widget.translate('Annulla ultima zona')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.translate('Annulla')),
      ),
      FilledButton(
        onPressed: _first == null ? () => Navigator.pop(context, _regions) : null,
        child: Text(widget.translate('Conferma zone')),
      ),
    ],
  );
}

class _ImageRegionPainter extends CustomPainter {
  const _ImageRegionPainter(this.regions);
  final List<ImageStudioSelection> regions;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = const Color(0x3022ffff);
    final edge = Paint()
      ..color = const Color(0xff00f0ff)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final selection in regions) {
      final r = selection.bounds;
      final pixels = Rect.fromLTRB(
        r.left * size.width, r.top * size.height,
        r.right * size.width, r.bottom * size.height,
      );
      if (selection.oval) {
        canvas.drawOval(pixels, fill);
        canvas.drawOval(pixels, edge);
      } else {
        canvas.drawRect(pixels, fill);
        canvas.drawRect(pixels, edge);
      }
    }
  }

  @override
  bool shouldRepaint(_ImageRegionPainter oldDelegate) => true;
}
