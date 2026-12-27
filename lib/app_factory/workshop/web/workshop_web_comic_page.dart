import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../../../features/image_studio/image_studio_engine.dart';
import '../../../features/image_studio/image_studio_raster.dart';
import 'comic_image_metadata.dart';
import 'workshop_web_download.dart';
import 'workshop_web_language.dart';

// The first portrait establishes one aligned canvas for the whole comic.
Map<String, int> comicCanvasFromPng(Uint8List png) {
  final bytes = ByteData.sublistView(png);
  int side(int offset) {
    final n = bytes.getUint32(offset);
    if (n < 1 || n > 480) throw StateError('Dimensioni del riferimento non valide.');
    return math.max(256, ((n + 15) ~/ 16) * 16);
  }
  return {'width': side(16), 'height': side(20)};
}

Map<String, Object> comicImagePayload(
    List<Uint8List> pngs, String prompt, {Map<String, int>? canvas}) => {
  'prompt': prompt,
  if (pngs.length == 1) 'reference': base64Encode(pngs.single)
  else 'references': pngs.map(base64Encode).toList(),
  if (canvas != null) 'comicCanvas': canvas,
};

/// A canvas echo confirms protocol compatibility, not the pixels returned.
Future<Uint8List> decodeComicPanelResponse(
    Map<dynamic, dynamic> data, Map<String, int> canvas) async {
  final returned = data['comicCanvas'];
  if (returned is! Map || returned['width'] != canvas['width'] ||
      returned['height'] != canvas['height']) {
    throw StateError('Servizio fumetti non aggiornato. Ricarica la pagina e ricrea il fumetto.');
  }
  final width = canvas['width'], height = canvas['height'];
  bool validSide(int? side) =>
      side != null && side >= 256 && side <= 480 && side % 16 == 0;
  if (!validSide(width) || !validSide(height)) {
    throw StateError('Dimensioni della vignetta non valide. Ricrea il fumetto.');
  }
  final encoded = data['image'];
  if (encoded is! String || encoded.isEmpty || encoded.length > 4000000) {
    throw StateError('Immagine IA non valida.');
  }
  late final Uint8List image;
  late final (int, int) intrinsic;
  try {
    image = base64Decode(encoded);
    intrinsic = comicIntrinsicSize(image);
  } catch (_) {
    throw StateError('Immagine IA non valida.');
  }
  // Reject large or different intrinsic dimensions before native/Web decoding.
  if (intrinsic != (width, height)) {
    throw StateError('Dimensioni della vignetta non valide. Ricrea il fumetto.');
  }
  ui.Codec? codec;
  ui.Image? decoded;
  var matches = false;
  try {
    // Decode the actual frame using the same codec as preview/export (also Web).
    codec = await ui.instantiateImageCodec(image);
    if (codec.frameCount != 1) {
      throw const FormatException('Expected a single comic panel');
    }
    decoded = (await codec.getNextFrame()).image;
    matches = decoded.width == canvas['width'] &&
        decoded.height == canvas['height'];
  } catch (_) {
    throw StateError('Immagine IA non valida.');
  } finally {
    decoded?.dispose();
    codec?.dispose();
  }
  if (!matches) {
    throw StateError('Dimensioni della vignetta non valide. Ricrea il fumetto.');
  }
  return image;
}

/// Keep the full panel, centered in its existing export cell, without distortion.
Rect comicImageDestination(Size source, Rect box) =>
    Alignment.center.inscribe(
      applyBoxFit(BoxFit.contain, source, box.size).destination, box);

/// Draw the entire validated image into the export cell using its true aspect.
void drawComicPanelImage(Canvas canvas, ui.Image image, Rect box) {
  final sourceSize = Size(image.width.toDouble(), image.height.toDouble());
  canvas.drawImageRect(image, Offset.zero & sourceSize,
    comicImageDestination(sourceSize, box),
    Paint()..filterQuality = FilterQuality.medium);
}

/// Lay out a compact, left-to-right two-column page without stretching
/// portrait panels into landscape cells. The final odd panel stays centered.
const double comicExportPanelWidth = 420;
const double comicExportCaptionWidth = comicExportPanelWidth - 16;

({Size size, List<Rect> panels, List<Offset> captions}) comicExportLayout(
    Size source, List<double> captionHeights) {
  if (!source.width.isFinite || !source.height.isFinite ||
      source.width < 256 || source.width > 480 ||
      source.height < 256 || source.height > 480 ||
      captionHeights.length < 3 || captionHeights.length > 8 ||
      captionHeights.any((height) => !height.isFinite || height < 0)) {
    throw StateError('Dimensioni di esportazione non valide.');
  }
  const pageWidth = 900.0;
  final panelHeight = comicExportPanelWidth / source.aspectRatio;
  final panels = <Rect>[];
  final captions = <Offset>[];
  var top = 16.0;
  for (var i = 0; i < captionHeights.length; i += 2) {
    final paired = i + 1 < captionHeights.length;
    final rowCaptionHeight = paired
        ? math.max(captionHeights[i], captionHeights[i + 1])
        : captionHeights[i];
    for (var col = 0; col < (paired ? 2 : 1); col++) {
      final left = paired ? 20.0 + col * 440.0
          : (pageWidth - comicExportPanelWidth) / 2;
      panels.add(Rect.fromLTWH(
          left, top, comicExportPanelWidth, panelHeight));
      captions.add(Offset(left + 8, top + panelHeight + 12));
    }
    top += panelHeight + 12 + rowCaptionHeight + 20;
  }
  // Reject pathological caption/line-break sizes before allocating a raster.
  if (!top.isFinite) throw StateError('Pagina del fumetto troppo grande da esportare.');
  final height = top.ceilToDouble();
  if (height > 16384 || pageWidth * height > 8000000) {
    throw StateError('Pagina del fumetto troppo grande da esportare.');
  }
  return (size: Size(pageWidth, height),
      panels: List<Rect>.unmodifiable(panels),
      captions: List<Offset>.unmodifiable(captions));
}

enum ComicInputMode { photo, description, automatic }

bool comicPhotographicStyle(String style) =>
    style == 'photo_color' || style == 'photo_bw';

String comicPanelStylePrefix(String style) => switch (style) {
  'photo_color' => 'Real color photo.',
  'photo_bw' => 'Real B&W photo.',
  _ => '$style comic.',
};

String comicPortraitPrompt(String style, String guide) =>
    'Transform this private portrait into a ' + guide +
    '. Preserve distinctive personal features. Original ' +
    (comicPhotographicStyle(style) ? 'photographic' : 'illustrated') +
    ' character, no text.';

class ComicCharacter {
  ComicCharacter(this.name, this.mode, this.style, this.image);
  final String name;
  final ComicInputMode mode;
  final String style;
  final Uint8List image;
}

/// A scene and its reference subset must describe the same canonical cast.
bool comicSceneMatchesCast(String scene, List<int> castIndices) {
  if (scene.trim().isEmpty || scene.length > 320) return false;
  final labels = <int>{};
  for (final match in RegExp(r'\bC([0-9]+)\b', caseSensitive: false)
      .allMatches(scene)) {
    final number = int.tryParse(match.group(1)!);
    if (number == null || match.group(0) != 'C$number' ||
        !castIndices.contains(number - 1)) return false;
    labels.add(number - 1);
  }
  return labels.length == castIndices.length;
}

/// Keep the stable story cast label and the local multipart image slot distinct.
/// Names are quoted data, never shortened into ambiguous shared prefixes.
({String prompt, List<Uint8List> references}) comicPanelInput(
    List<ComicCharacter> characters, List<int> castIndices, String scene) {
  if (castIndices.isEmpty || castIndices.length > 4 ||
      castIndices.toSet().length != castIndices.length ||
      castIndices.any((i) => i < 0 || i >= characters.length) ||
      !comicSceneMatchesCast(scene, castIndices)) {
    throw StateError('Cast della vignetta non valido. Ricrea il fumetto.');
  }
  String bindings({required bool withNames}) => [
    for (var slot = 0; slot < castIndices.length; slot++)
      'image $slot = C${castIndices[slot] + 1}'
          '${withNames ? ':${jsonEncode(characters[castIndices[slot]].name)}' : ''}',
  ].join('; ');
  String rulesFor({required bool withNames}) =>
      '${comicPanelStylePrefix(characters.first.style)} '
      '${withNames ? 'Cast: ' : ''}${bindings(withNames: withNames)}. '
      'Same faces/outfits unless specified. One each. No swaps, extra people, IDs, text/bubbles. Scene: ';
  var rules = rulesFor(withNames: true);
  // Preserve the entire visual prompt. If names make it too large, the
  // canonical IDs still bind every image; never silently truncate the scene.
  if (rules.length + scene.length > 500) rules = rulesFor(withNames: false);
  if (rules.length + scene.length > 500) {
    throw StateError('Scena della vignetta troppo lunga. Ricrea il fumetto.');
  }
  return (
    prompt: rules + scene,
    references: [for (final i in castIndices) characters[i].image],
  );
}

class ComicScene {
  ComicScene(this.scene, this.caption, this.dialogue, this.castIndices);
  final List<int> castIndices;
  final String scene, caption, dialogue;
  Uint8List? image;
}

/// Validate the whole storyboard before any individual panel request.
List<({String prompt, List<Uint8List> references})> comicPanelInputs(
    List<ComicCharacter> characters, List<ComicScene> scenes) =>
    [for (final scene in scenes)
      comicPanelInput(characters, scene.castIndices, scene.scene)];

/// Beta owner-only. Uploaded photos and generated art are session-only
/// (never placed in localStorage); manual PNG export is available.
class WorkshopWebComicPage extends StatefulWidget {
  const WorkshopWebComicPage({super.key, this.client});
  final http.Client? client;
  @override
  State<WorkshopWebComicPage> createState() => _ComicState();
}

class _ComicState extends State<WorkshopWebComicPage> {
  String _tr(String source) => WorkshopWebLanguageScope.tr(context, source);

  static const styles = <String, String>{
    'chibi': 'Chibi',
    'storybook_doll': 'Bambola fiabesca (tipo Gorjuss)',
    'manga': 'Manga',
    'cartoon': 'Cartoon',
    'watercolor': 'Acquerello',
    'photo_color': 'Fotoromanzo (colore)',
    'photo_bw': 'Fotoromanzo (bianco e nero)',
  };
  static const styleGuides = <String, String>{
    'chibi': 'original cute chibi with expressive oversized head',
    'storybook_doll': 'original wistful storybook doll, soft ink and muted colors, no existing branded character',
    'manga': 'original manga-like comic art',
    'cartoon': 'original colorful cartoon illustration',
    'watercolor': 'original hand-painted watercolor storybook art',
    'photo_color': 'realistic color photographic portrait with natural lighting, no illustration',
    'photo_bw': 'realistic black-and-white photographic portrait with monochrome tones, no illustration',
  };
  static const spontaneousTraits = [
    'wavy dark hair, yellow sweater, cheerful adventurer',
    'curly hair, blue coat, curious young explorer',
    'short auburn hair, green jumper, friendly inventor',
    'long silver hair, orange scarf, lively musician',
  ];
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _where = TextEditingController();
  final _event = TextEditingController();
  final _characters = <ComicCharacter>[];
  final _scenes = <ComicScene>[];
  ComicInputMode _mode = ComicInputMode.photo;
  String _style = 'chibi';
  Uint8List? _uploaded;
  bool _busy = false;
  String? _error, _notice;
  int _number = 0;
  int _panelCount = 3;

  Future<void> _pickPhoto() async {
    if (_busy) return;
    try {
      final picked = await FilePicker.platform.pickFiles(type: FileType.custom,
        allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'], withData: true);
      if (!mounted || picked == null) return;
      final bytes = picked.files.single.bytes;
      if (bytes == null || bytes.isEmpty || bytes.length > ImageStudioEngine.maxImageBytes) {
        throw const FormatException('Image too large');
      }
      ImageStudioEngine.extension(bytes);
      setState(() { _uploaded = bytes; _error = null; });
    } catch (_) {
      if (mounted) setState(() => _error = 'Carica JPG, PNG o WebP fino a 20 MB.');
    }
  }

  /// Real locally rendered seed for the no-description character path.
  Future<Uint8List> _seed() async {
    final random = math.Random();
    final bg = [const Color(0xFFE9E6FB), const Color(0xFFFFE6D8),
      const Color(0xFFDEEFDF)][random.nextInt(3)];
    final hair = [const Color(0xFF5C3C31), const Color(0xFF3B435D),
      const Color(0xFF8C5F42)][random.nextInt(3)];
    final cloth = [const Color(0xFF6D96BE), const Color(0xFFC880A3),
      const Color(0xFF74A98B)][random.nextInt(3)];
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(const Rect.fromLTWH(0, 0, 400, 400), Paint()..color = bg);
    canvas.drawOval(const Rect.fromLTWH(90, 235, 220, 180), Paint()..color = cloth);
    canvas.drawOval(const Rect.fromLTWH(102, 55, 196, 218), Paint()..color = hair);
    canvas.drawOval(const Rect.fromLTWH(125, 90, 150, 178),
        Paint()..color = const Color(0xFFF2C4A5));
    for (final dx in [163.0, 237.0]) {
      canvas.drawCircle(Offset(dx, 176), 10,
        Paint()..color = const Color(0xFF343139));
    }
    canvas.drawArc(const Rect.fromLTWH(175, 198, 50, 24), 0.1, 2.8,
      false, Paint()..color = const Color(0xFF96555B)
      ..style = PaintingStyle.stroke..strokeWidth = 3);
    final image = await recorder.endRecording().toImage(400, 400);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) throw StateError('Unable to render character');
      return bytes.buffer.asUint8List();
    } finally { image.dispose(); }
  }

  Future<Uint8List> _edit(Uint8List reference, String prompt) =>
      _editWithReferences([reference], prompt);

  Future<Uint8List> _editWithReferences(
      List<Uint8List> references, String prompt, {Map<String, int>? canvas}) async {
    if (references.isEmpty || references.length > 4) {
      throw StateError('Sono supportati da 1 a 4 riferimenti per vignetta.');
    }
    if (prompt.length > 500) {
      throw StateError('Descrizione della vignetta troppo lunga.');
    }
    final pngs = <Uint8List>[];
    for (final reference in references) {
      pngs.add(await ImageStudioRaster.apply(
        reference, ImageStudioRasterOperation.resize, maxSide: 480));
    }
    final request = http.Request('POST', Uri.base.resolve('/api/cantiere/image/edit'))
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode(comicImagePayload(pngs, prompt, canvas: canvas));
    final client = widget.client ?? http.Client();
    try {
      final streamed = await client.send(request).timeout(const Duration(seconds: 90));
      final response = await http.Response.fromStream(streamed)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        String reason = '';
        try {
          final data = jsonDecode(response.body);
          if (data is Map && data['error'] is String) reason = ' (${data['error']})';
        } catch (_) { /* Keep network diagnostics private. */ }
        throw StateError('Servizio immagini non disponibile '
          '(HTTP ${response.statusCode})$reason.');
      }
      final data = jsonDecode(response.body);
      if (data is! Map || data['image'] is! String) {
        throw StateError('Immagine IA non valida.');
      }
      if (canvas != null) {
        return await decodeComicPanelResponse(data, canvas);
      }
      final image = base64Decode(data['image'] as String);
      ImageStudioEngine.extension(image);
      return image;
    } finally {
      if (widget.client == null) client.close();
    }
  }

  Future<void> _createCharacter() async {
    if (_busy || _characters.length >= 4) return;
    if (_mode == ComicInputMode.photo && _uploaded == null) {
      setState(() => _error = 'Carica prima una fotografia.');
      return;
    }
    if (_mode == ComicInputMode.description && _description.text.trim().isEmpty) {
      setState(() => _error = 'Descrivi il personaggio oppure scegli Automatico.');
      return;
    }
    setState(() { _busy = true; _error = null; _notice = null; });
    try {
      final n = ++_number;
      final name = _name.text.trim().isEmpty ? 'Personaggio $n' : _name.text.trim();
      if (name.length > 50) throw StateError('Nome troppo lungo.');
      final seed = _mode == ComicInputMode.photo ? _uploaded! : await _seed();
      final traits = _mode == ComicInputMode.automatic
        ? spontaneousTraits[(n - 1) % spontaneousTraits.length]
        : _description.text.trim();
      final photographic = comicPhotographicStyle(_style);
      final prompt = _mode == ComicInputMode.photo
        ? comicPortraitPrompt(_style, styleGuides[_style]!)
        : 'Create a completely new original character from this rough seed. ' +
          styleGuides[_style]! + '. Appearance: ' + traits +
          '. One character portrait, no lettering or existing fictional characters.';
      Uint8List result;
      try {
        result = await _edit(seed, prompt);
      } catch (_) {
        // A procedural sketch is not a photographic portrait. Preserve the
        // existing fallback for illustrated styles only.
        if (_mode != ComicInputMode.automatic || photographic) rethrow;
        result = seed;
        _notice = 'Servizio IA non disponibile: creato un personaggio '
          'procedurale originale (non trasformato da IA).';
      }
      if (!mounted) return;
      setState(() {
        _characters.add(ComicCharacter(name, _mode, _style, result));
        _scenes.clear();
        _uploaded = null;
        _name.clear();
        _description.clear();
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createStory() async {
    if (_busy) return;
    if (_characters.isEmpty || _where.text.trim().isEmpty ||
        _event.text.trim().isEmpty) {
      setState(() => _error = 'Scegli i personaggi e indica dove e cosa succede.');
      return;
    }
    setState(() { _busy = true; _error = null; _notice = null; _scenes.clear(); });
    final client = widget.client ?? http.Client();
    try {
      final request = http.Request('POST', Uri.base.resolve('/api/cantiere/comic/story'))
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'where': _where.text.trim(),
          'event': _event.text.trim(),
          'version': 2,
          'panelCount': _panelCount,
          'characters': _characters.map((c) =>
            {'name': c.name, 'style': c.style, 'mode': c.mode == ComicInputMode.description
              ? 'described' : c.mode.name}).toList(),
        });
      final streamed = await client.send(request).timeout(const Duration(seconds: 95));
      final response = await http.Response.fromStream(streamed)
        .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        String reason = '';
        try {
          final data = jsonDecode(response.body);
          if (data is Map && data['error'] is String) {
            reason = switch (data['error']) {
              'comic_model_incomplete' =>
                'Gemma ha terminato la risposta prima di completare la storia.',
              'comic_model_empty' =>
                'Gemma non ha restituito una storia.',
              'comic_story_invalid' =>
                'La storia restituita non rispetta il formato delle vignette.',
              'comic_model_unavailable' || 'comic_free_model_unavailable' =>
                'Modello gratuito non disponibile.',
              'invalid_comic_request' =>
                'Descrizione o parametri non validi.',
              _ => 'Codice: ${data['error']}',
            };
          }
        } catch (_) { /* No private input or provider output is logged. */ }
        throw StateError('Storyboard non generato (HTTP '
          '${response.statusCode}). ${reason.isEmpty ? 'Verifica il servizio.' : reason}');
      }
      final json = jsonDecode(response.body);
      if (json is! Map || json['version'] != 2) {
        throw StateError('Storyboard non compatibile. Ricarica la pagina e ricrea il fumetto.');
      }
      if (json['panels'] is! List ||
          (json['panels'] as List).length != _panelCount) {
        throw StateError('Storyboard IA non valido.');
      }
      final scenes = <ComicScene>[];
      for (final data in json['panels'] as List) {
        if (data is! Map || data['scene'] is! String ||
          data['caption'] is! String || data['dialogue'] is! String) {
          throw StateError('Vignetta incompleta.');
        }
        final indices = data['castIndices'];
        if (indices is! List || indices.isEmpty ||
            indices.any((n) => n is! int || n < 0 || n >= _characters.length) ||
            indices.toSet().length != indices.length) {
          throw StateError('Cast della vignetta non valido. Ricrea il fumetto.');
        }
        scenes.add(ComicScene(data['scene'] as String,
          data['caption'] as String, data['dialogue'] as String,
          List<int>.unmodifiable(indices.cast<int>())));
      }
      // Validate every exact reference subset and the full prompt before
      // starting even the first image inference. A malformed later panel
      // cannot consume image requests or leave a partial comic.
      final inputs = comicPanelInputs(_characters, scenes);
      _scenes.addAll(scenes);
      final firstPortrait = await ImageStudioRaster.apply(
        _characters.first.image, ImageStudioRasterOperation.resize, maxSide: 480);
      final canvas = comicCanvasFromPng(firstPortrait);
      if (mounted) setState(() {});
      for (var i = 0; i < _scenes.length; i++) {
        final input = inputs[i];
        final image = await _editWithReferences(
          input.references, input.prompt, canvas: canvas);
        _scenes[i].image = image;
        if (mounted) setState(() {});
      }
      if (mounted) setState(() => _notice = 'Fumetto pronto. Puoi scaricarlo.');
    } catch (error) {
      if (mounted) setState(() =>
        _error = error.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (widget.client == null) client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportPng() async {
    if (_busy || _scenes.length != _panelCount ||
        _scenes.any((s) => s.image == null)) return;
    setState(() => _busy = true);
    final images = <ui.Image>[];
    final painters = <TextPainter>[];
    try {
      for (final scene in _scenes) {
        final codec = await ui.instantiateImageCodec(scene.image!);
        try { images.add((await codec.getNextFrame()).image); }
        finally { codec.dispose(); }
      }
      final first = images.first;
      if (images.any((image) =>
          image.width != first.width || image.height != first.height)) {
        throw StateError('Dimensioni delle vignette non allineate.');
      }
      for (var i = 0; i < _scenes.length; i++) {
        final text = (i + 1).toString() + '. ' + _scenes[i].caption +
          '\n' + _scenes[i].dialogue;
        final painter = TextPainter(
          text: TextSpan(text: text, style: const TextStyle(
            color: Color(0xFF242424), fontSize: 24)),
          textDirection: TextDirection.ltr,
        );
        painters.add(painter);
        painter.layout(maxWidth: comicExportCaptionWidth);
      }
      final layout = comicExportLayout(
          Size(first.width.toDouble(), first.height.toDouble()),
          painters.map((painter) => painter.height).toList());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawColor(const Color(0xFFFFFFFF), BlendMode.src);
      for (var i = 0; i < _scenes.length; i++) {
        final box = layout.panels[i];
        drawComicPanelImage(canvas, images[i], box);
        canvas.drawRect(box, Paint()..color = const Color(0xFF242424)
          ..strokeWidth = 4..style = PaintingStyle.stroke);
        painters[i].paint(canvas, layout.captions[i]);
      }
      final picture = recorder.endRecording();
      ui.Image? png;
      try {
        png = await picture.toImage(
            layout.size.width.toInt(), layout.size.height.toInt());
        final bytes = await png.toByteData(format: ui.ImageByteFormat.png);
        if (bytes == null) throw StateError('PNG unavailable');
        downloadWorkshopFile(bytes.buffer.asUint8List(),
          'aivexus-fumetto.png', 'image/png');
      } finally {
        png?.dispose();
        picture.dispose();
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Esportazione PNG non riuscita.');
    } finally {
      for (final painter in painters) { painter.dispose(); }
      for (final image in images) { image.dispose(); }
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _name.dispose(); _description.dispose(); _where.dispose(); _event.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_tr('AIVEXUS Fumetti • Beta'))),
    body: LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 1000;
      final width = math.min(wide ? (constraints.maxWidth - 68) / 2 :
        constraints.maxWidth - 32, 690.0);
      return ListView(padding: const EdgeInsets.all(16), children: [
        Text(_tr('Scegli i personaggi, racconta dove e cosa succede. L’IA crea storyboard e vignette.'), style: const TextStyle(fontSize: 17)),
        const SizedBox(height: 8),
        Text(_tr('Beta privata: nessuna foto viene pubblicata. Quando avvii una generazione, una copia ridotta è inviata a Cloudflare Workers AI. Le foto e le vignette restano in memoria finché la pagina è aperta.')),
        const SizedBox(height: 16),
        Wrap(spacing: 16, runSpacing: 16, children: [
          SizedBox(width: width, child: Card(child: Padding(
            padding: const EdgeInsets.all(16), child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(_tr('1. Personaggi'), style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                SegmentedButton<ComicInputMode>(
                  key: const Key('comic_character_mode'),
                  // The three translated labels plus icons do not fit in a
                  // narrow phone card. Stack the same selection control.
                  direction: width < 560 ? Axis.vertical : Axis.horizontal,
                  segments: [
                    ButtonSegment(value: ComicInputMode.photo,
                      icon: const Icon(Icons.photo), label: Text(_tr('Da foto'))),
                    ButtonSegment(value: ComicInputMode.description,
                      icon: const Icon(Icons.edit), label: Text(_tr('Da zero'))),
                    ButtonSegment(value: ComicInputMode.automatic,
                      icon: const Icon(Icons.auto_awesome), label: Text(_tr('Automatico'))),
                  ],
                  selected: {_mode}, onSelectionChanged: _busy ? null :
                    (values) => setState(() => _mode = values.first),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  key: const Key('comic_style_picker'),
                  isExpanded: true, initialValue: _style,
                  decoration: InputDecoration(labelText: _tr('Stile')),
                  items: styles.entries.map((entry) => DropdownMenuItem(
                    value: entry.key, child: Text(_tr(entry.value)))).toList(),
                  onChanged: _busy ? null : (value) {
                    if (value != null) setState(() => _style = value);
                  },
                ),
                const SizedBox(height: 8),
                TextField(controller: _name, maxLength: 50,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(), labelText: _tr('Nome (facoltativo)'))),
                if (_mode == ComicInputMode.photo) ...[
                  OutlinedButton.icon(onPressed: _busy ? null : _pickPhoto,
                    icon: const Icon(Icons.upload_file),
                    label: Text(_tr(_uploaded == null ? 'Carica fotografia' :
                      'Cambia fotografia'))),
                  if (_uploaded != null) Image.memory(_uploaded!,
                    height: 170, fit: BoxFit.contain),
                ],
                if (_mode == ComicInputMode.description)
                  TextField(controller: _description, maxLines: 3,
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      labelText: _tr('Aspetto del personaggio'),
                      hintText: _tr('Capelli, abiti, carattere…'))),
                if (_mode == ComicInputMode.automatic)
                  Text(_tr('Nessuna descrizione: AIVEXUS inventa un personaggio originale.')),
                const SizedBox(height: 10),
                FilledButton.icon(key: const Key('comic_create_character'),
                  onPressed: _busy || _characters.length >= 4 ? null : _createCharacter,
                  icon: const Icon(Icons.person_add_alt_1),
                  label: Text(_tr(_busy ? 'Creazione in corso…' :
                    _mode == ComicInputMode.photo ? 'Trasforma e aggiungi' :
                    'Crea personaggio')),
                ),
              ],
            ),
          ))),
          SizedBox(width: width, child: Card(child: Padding(
            padding: const EdgeInsets.all(16), child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(_tr('2. Scelta personaggi'), style: Theme.of(context).textTheme.titleLarge),
                if (_characters.isEmpty)
                  Text(_tr('Aggiungi almeno un personaggio (massimo 4).')),
                for (var i = 0; i < _characters.length; i++)
                  Card(child: ListTile(
                    leading: Image.memory(_characters[i].image,
                      width: 52, height: 52, fit: BoxFit.cover),
                    title: Text(_characters[i].name),
                    subtitle: Text(_tr(styles[_characters[i].style]!)),
                    trailing: IconButton(
                      tooltip: _tr('Rimuovi'),
                      onPressed: _busy ? null : () => setState(() {
                        _characters.removeAt(i); _scenes.clear();
                      }), icon: const Icon(Icons.delete_outline)),
                  )),
                if (_characters.isNotEmpty)
                  Text('${_tr('Stile delle vignette (primo personaggio)')}: '
                    '${_tr(styles[_characters.first.style]!)}'),
                const SizedBox(height: 16),
                Text(_tr('3. Descrivi la scena'),
                  style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 10),
                TextField(key: const Key('comic_where'), controller: _where,
                  maxLength: 180, decoration: InputDecoration(
                    border: const OutlineInputBorder(), labelText: _tr('Dove si svolge?'),
                    hintText: _tr('In un giardino incantato…'))),
                const SizedBox(height: 10),
                TextField(key: const Key('comic_event'), controller: _event,
                  maxLines: 4, maxLength: 600, decoration: InputDecoration(
                    border: const OutlineInputBorder(), labelText: _tr('Cosa succede?'),
                    hintText: _tr('Trovano un misterioso pacco…'))),
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  key: const Key('comic_panel_count'),
                  isExpanded: true,
                  initialValue: _panelCount,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    labelText: _tr('Numero di vignette'),
                  ),
                  items: [3, 4, 5, 6, 7, 8].map((n) => DropdownMenuItem(
                    value: n, child: Text('$n ${_tr('vignette')}'),
                  )).toList(),
                  onChanged: _busy ? null : (value) {
                    if (value != null) setState(() {
                      _panelCount = value;
                      _scenes.clear();
                    });
                  },
                ),
                const SizedBox(height: 10),
                FilledButton.icon(key: const Key('comic_generate_story'),
                  onPressed: _busy ? null : _createStory,
                  icon: const Icon(Icons.auto_stories),
                  label: Text(_busy ? _tr('L’IA lavora…') :
                    '${_tr('Crea fumetto')} ($_panelCount ${_tr('vignette')})'),
                ),
                const SizedBox(height: 6),
                Text('${_tr('Una richiesta per la storia, fino a')} '
                  '$_panelCount ${_tr('per le illustrazioni. Nessuna generazione automatica.')}'),
              ],
            ),
          ))),
        ]),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Padding(padding: const EdgeInsets.all(12),
          child: Text(_tr(_error!), style: const TextStyle(color: Colors.orangeAccent))),
        if (_notice != null) Padding(padding: const EdgeInsets.all(12),
          child: Text(_tr(_notice!))),
        if (_scenes.isNotEmpty) ...[
          const SizedBox(height: 22),
          Text(_tr('4. Il fumetto'), style: Theme.of(context).textTheme.headlineSmall),
          Wrap(spacing: 12, runSpacing: 12, children: [
            for (var i = 0; i < _scenes.length; i++)
              SizedBox(width: math.min(380.0, constraints.maxWidth - 32),
                child: Card(child: Padding(padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('${_tr('Vignetta')} ${i + 1}',
                        style: Theme.of(context).textTheme.titleMedium),
                      if (_scenes[i].image != null)
                        Image.memory(_scenes[i].image!, fit: BoxFit.contain)
                      else SizedBox(height: 120,
                        child: Center(child: Text(_tr('Immagine non generata')))),
                      Text(_scenes[i].caption),
                      Text(_scenes[i].dialogue),
                    ],
                  ),
                )),
              ),
          ]),
          FilledButton.icon(key: const Key('comic_export_png'),
            onPressed: !_busy && _scenes.every((s) => s.image != null)
              ? _exportPng : null,
            icon: const Icon(Icons.download), label: Text(_tr('Scarica PNG'))),
        ],
      ]);
    }),
  );
}
