import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../../../features/image_studio/image_studio_engine.dart';
import '../../../features/image_studio/image_studio_raster.dart';
import 'workshop_web_download.dart';
import 'workshop_web_language.dart';

enum ComicInputMode { photo, description, automatic }

class ComicCharacter {
  ComicCharacter(this.name, this.mode, this.style, this.image);
  final String name;
  final ComicInputMode mode;
  final String style;
  final Uint8List image;
}

class ComicScene {
  ComicScene(this.scene, this.caption, this.dialogue, this.cast);
  final String scene, caption, dialogue;
  final List<int> cast;
  Uint8List? image;
}

/// Beta owner-only. Uploaded photos and generated art are session-only
/// (never placed in localStorage); manual PNG export is available.
class WorkshopWebComicPage extends StatefulWidget {
  const WorkshopWebComicPage({super.key, this.client, this.onPng});
  final http.Client? client;
  final void Function(Uint8List)? onPng;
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
  };
  static const styleGuides = <String, String>{
    'chibi': 'original cute chibi with expressive oversized head',
    'storybook_doll': 'original wistful storybook doll, soft ink and muted colors, no existing branded character',
    'manga': 'original manga-like comic art',
    'cartoon': 'original colorful cartoon illustration',
    'watercolor': 'original hand-painted watercolor storybook art',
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
  String _storyStyle = 'chibi';
  String _sceneLocation = '';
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
      List<Uint8List> references, String prompt) async {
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
      ..body = jsonEncode(pngs.length == 1
        ? {'prompt': prompt, 'reference': base64Encode(pngs.single)}
        : {'prompt': prompt, 'references': pngs.map(base64Encode).toList()});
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
      final prompt = _mode == ComicInputMode.photo
        ? 'Transform this private portrait into a ' + styleGuides[_style]! +
          '. Preserve distinctive personal features. Original illustrated character, no text.'
        : 'Create a completely new original character from this rough seed. ' +
          styleGuides[_style]! + '. Appearance: ' + traits +
          '. One character portrait, no lettering or existing fictional characters.';
      Uint8List result;
      try {
        result = await _edit(seed, prompt);
      } catch (_) {
        if (_mode != ComicInputMode.automatic) rethrow;
        result = seed;
        _notice = 'Servizio IA non disponibile: creato un personaggio '
          'procedurale originale (non trasformato da IA).';
      }
      if (!mounted) return;
      setState(() {
        if (_characters.isEmpty) _storyStyle = _style;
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
    final location = _where.text.trim();
    final language = WorkshopWebLanguageScope.maybeOf(context)?.code ?? 'it';
    setState(() {
      _sceneLocation = location;
      _busy = true;
      _error = null;
      _notice = null;
      _scenes.clear();
    });
    final client = widget.client ?? http.Client();
    try {
      final request = http.Request('POST', Uri.base.resolve('/api/cantiere/comic/story'))
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'version': 2,
          'storyStyle': _storyStyle,
          'language': language,
          'where': location,
          'event': _event.text.trim(),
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
      if (json is! Map || json['version'] != 2 || json['panels'] is! List ||
          (json['panels'] as List).length != _panelCount) {
        throw StateError('Storyboard IA non valido.');
      }
      final scenes = <ComicScene>[];
      for (final data in json['panels'] as List) {
        if (data is! Map || data['scene'] is! String ||
          data['caption'] is! String || data['dialogue'] is! String ||
          data['cast'] is! List) {
          throw StateError('Vignetta incompleta.');
        }
        final ids = data['cast'] as List;
        if (ids.isEmpty || ids.length > _characters.length ||
          ids.any((id) => id is! int || id < 1 || id > _characters.length) ||
          ids.toSet().length != ids.length) {
          throw StateError('Vignetta incompleta.');
        }
        scenes.add(ComicScene(data['scene'] as String,
          data['caption'] as String, data['dialogue'] as String,
          ids.cast<int>().map((id) => id - 1).toList(growable: false)));
      }
      if (!mounted) return;
      setState(() => _scenes.addAll(scenes));
      for (var i = 0; i < _scenes.length && mounted; i++) {
        await _drawPanel(i);
        if (mounted) setState(() {});
      }
      if (mounted) setState(() => _notice = 'Controlla i volti e lo stile prima di scaricare.');
    } catch (error) {
      if (mounted) setState(() =>
        _error = error.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (widget.client == null) client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  String _prefix(String value, int limit) {
    final out = StringBuffer();
    for (final rune in value.runes) {
      final unit = String.fromCharCode(rune);
      if (out.length + unit.length > limit) break;
      out.write(unit);
    }
    return out.toString();
  }

  Future<void> _drawPanel(int index) async {
    final panel = _scenes[index];
    final cast = panel.cast.map((i) => _characters[i]).toList(growable: false);
    final labels = [
      for (var i = 0; i < cast.length; i++) 'image $i: ${_prefix(cast[i].name, 12)}',
    ].join('; ');
    final fixed = 'One drawn comic panel. Art style: ${styleGuides[_storyStyle]}. '
      'Exactly ${cast.length} characters ($labels). Same faces, hair, age, gender and clothes '
      'as the reference portraits. No extra people, cameos, text or balloons. '
      'Leave the lower edge clear for dialogue. ';
    final setting = 'Setting: ${_prefix(_sceneLocation, 38)}. Action: ';
    final budget = math.min(140, 500 - fixed.length - setting.length);
    if (budget <= 0) throw StateError('Descrizione della vignetta troppo lunga.');
    final action = _prefix(panel.scene, budget);
    panel.image = await _editWithReferences([for (final c in cast) c.image],
      '$fixed$setting$action');
  }

  Future<void> _redrawPanel(int index) async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; _notice = null; });
    try {
      await _drawPanel(index);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportPng() async {
    if (_busy || _scenes.length != _panelCount ||
        _scenes.any((s) => s.image == null)) return;
    setState(() => _busy = true);
    final images = <ui.Image>[];
    try {
      for (final scene in _scenes) {
        final codec = await ui.instantiateImageCodec(scene.image!);
        try { images.add((await codec.getNextFrame()).image); }
        finally { codec.dispose(); }
      }
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawColor(const Color(0xFFFFFFFF), BlendMode.src);
      final columns = _scenes.length > 6 ? 2 : 1;
      final rows = (_scenes.length + columns - 1) ~/ columns;
      for (var i = 0; i < _scenes.length; i++) {
        final left = (i % columns) * 900.0;
        final top = (i ~/ columns) * 580.0;
        final img = images[i];
        final box = Rect.fromLTWH(left + 20, top + 16, 860, 430);
        final sourceSize = Size(img.width.toDouble(), img.height.toDouble());
        final fitted = applyBoxFit(BoxFit.contain, sourceSize, box.size);
        canvas.drawImageRect(img, Offset.zero & sourceSize,
          Alignment.center.inscribe(fitted.destination, box),
          Paint()..filterQuality = FilterQuality.medium);
        canvas.drawRect(box, Paint()..color = const Color(0xFF242424)
          ..strokeWidth = 4..style = PaintingStyle.stroke);
        _drawBalloon(canvas, box, _scenes[i].dialogue);
        final text = '${i + 1}. ${_scenes[i].caption}';
        final painter = TextPainter(
          text: TextSpan(text: text, style: const TextStyle(
            color: Color(0xFF242424), fontSize: 24)),
          maxLines: 4, ellipsis: '…', textDirection: TextDirection.ltr,
        )..layout(maxWidth: 845);
        painter.paint(canvas, Offset(left + 28, top + 458));
        painter.dispose();
      }
      final picture = recorder.endRecording();
      final ui.Image png;
      try {
        png = await picture.toImage(columns * 900, rows * 580);
      } finally {
        picture.dispose();
      }
      try {
        final bytes = await png.toByteData(format: ui.ImageByteFormat.png);
        if (bytes == null) throw StateError('PNG unavailable');
        final data = bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
        final handler = widget.onPng;
        if (handler == null) {
          downloadWorkshopFile(data, 'aivexus-fumetto.png', 'image/png');
        } else {
          handler(data);
        }
      } finally { png.dispose(); }
    } catch (_) {
      if (mounted) setState(() => _error = 'Esportazione PNG non riuscita.');
    } finally {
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
                  key: const Key('comic_style_picker'), initialValue: _style,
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
                DropdownButtonFormField<String>(
                  key: ValueKey('comic_story_style_$_storyStyle'),
                  initialValue: _storyStyle,
                  decoration: InputDecoration(labelText: _tr('Stile del fumetto')),
                  items: styles.entries.map((entry) => DropdownMenuItem(
                    value: entry.key, child: Text(_tr(entry.value)))).toList(),
                  onChanged: _busy ? null : (value) {
                    if (value != null && value != _storyStyle) setState(() {
                      _storyStyle = value;
                      _scenes.clear();
                    });
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  key: const Key('comic_panel_count'),
                  initialValue: _panelCount,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    labelText: _tr('Numero di vignette'),
                  ),
                  items: List.generate(10, (i) => i + 3).map((n) => DropdownMenuItem(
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
                        AspectRatio(aspectRatio: 2, child: Stack(fit: StackFit.expand,
                          children: [
                            Image.memory(_scenes[i].image!, fit: BoxFit.contain),
                            if (_scenes[i].dialogue.isNotEmpty)
                              Semantics(label: _scenes[i].dialogue, child: CustomPaint(
                                key: ValueKey('comic_balloon_$i'),
                                painter: _SpeechBalloon(_scenes[i].dialogue),
                              )),
                          ],
                        ))
                      else SizedBox(height: 120,
                        child: Center(child: Text(_tr('Immagine non generata')))),
                      Text(_scenes[i].caption),
                      Text(_scenes[i].cast.map((id) => _characters[id].name).join(', ')),
                      OutlinedButton.icon(
                        key: ValueKey('comic_redraw_$i'),
                        onPressed: _busy ? null : () => _redrawPanel(i),
                        icon: const Icon(Icons.refresh),
                        label: Text(_tr(_scenes[i].image == null ? 'Disegna vignetta' : 'Ridisegna vignetta')),
                      ),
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


class _SpeechBalloon extends CustomPainter {
  const _SpeechBalloon(this.dialogue);
  final String dialogue;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 860, size.height / 430);
    _drawBalloon(canvas, const Rect.fromLTWH(0, 0, 860, 430), dialogue);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SpeechBalloon oldDelegate) => oldDelegate.dialogue != dialogue;
}

void _drawBalloon(Canvas canvas, Rect box, String dialogue) {
  if (dialogue.trim().isEmpty) return;
  final maxWidth = box.width * .74;
  final text = TextPainter(
    text: TextSpan(text: dialogue, style: const TextStyle(
      fontSize: 33, color: Color(0xFF201C1C))),
    textDirection: TextDirection.ltr, textAlign: TextAlign.center,
  )..layout(maxWidth: maxWidth);
  final center = box.center.dx;
  final bottom = box.bottom - 16;
  final top = bottom - text.height - 18;
  final bounds = Rect.fromCenter(center: Offset(center, (top + bottom) / 2),
    width: text.width + 34, height: bottom - top);
  final bubble = RRect.fromRectAndRadius(bounds, const Radius.circular(20));
  final paint = Paint()..color = const Color(0xFFFFFFFF);
  canvas.drawRRect(bubble, paint);
  paint
    ..color = const Color(0xFF242424)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3;
  canvas.drawRRect(bubble, paint);
  text.paint(canvas, Offset(center - text.width / 2, top + 9));
  text.dispose();
}
