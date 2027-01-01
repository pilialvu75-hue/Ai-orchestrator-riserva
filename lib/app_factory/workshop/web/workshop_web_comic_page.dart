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
import 'comic_continuity.dart';
import 'comic_continuity_editor.dart';
import 'comic_speech_bubbles.dart';
import 'workshop_web_download.dart';
import 'workshop_web_language.dart';

// Only fixed server reason codes may be shown in a failure banner. Never
// render provider response fragments, descriptor IDs, or arbitrary values.
const _comicContinuityReasonCodes = <String>{
  'continuity_missing', 'continuity_shape', 'locations_invalid',
  'props_invalid', 'wardrobe_invalid', 'panel_state_missing',
  'unknown_location', 'prop_refs_invalid', 'wardrobe_refs_invalid',
  'transition_invalid', 'wardrobe_actor_invalid', 'initial_transition_invalid',
  'transition_missing_for_change',
};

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

class ComicPanelSizeError extends StateError {
  ComicPanelSizeError(this.requested, this.received)
      : super('Dimensioni della vignetta non valide. Ricrea il fumetto.');
  final (int, int) requested, received;
}

String comicPanelFailureMessage(Object error, int index, int count,
    String Function(String) translate) {
  final reason = error is FormatException ? 'Immagine IA non valida.' :
      error.toString().replaceFirst('Bad state: ', '');
  final dimensions = error is ComicPanelSizeError
    ? ' (${error.requested.$1}×${error.requested.$2} → ${error.received.$1}×${error.received.$2})' : '';
  return '${translate('Vignetta')} $index/$count: ${translate(reason)}$dimensions';
}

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
    throw ComicPanelSizeError((width!, height!), intrinsic);
  }
  ui.Codec? codec;
  ui.Image? decoded;
  late final (int, int) decodedSize;
  try {
    // Decode the actual frame using the same codec as preview/export (also Web).
    codec = await ui.instantiateImageCodec(image);
    if (codec.frameCount != 1) {
      throw const FormatException('Expected a single comic panel');
    }
    decoded = (await codec.getNextFrame()).image;
    decodedSize = (decoded.width, decoded.height);
  } catch (_) {
    throw StateError('Immagine IA non valida.');
  } finally {
    decoded?.dispose();
    codec?.dispose();
  }
  if (decodedSize != (width, height)) {
    throw ComicPanelSizeError((width!, height!), decodedSize);
  }
  return image;
}

/// Character portraits eventually become panel references. Reject invalid
/// bytes at the character boundary, before they can poison the saved cast.
Future<Uint8List> decodeComicPortraitResponse(Map<dynamic, dynamic> data) async {
  final encoded = data['image'];
  if (encoded is! String || encoded.isEmpty || encoded.length > 4000000) {
    throw StateError('Immagine IA non valida.');
  }
  ui.Codec? codec;
  ui.Image? decoded;
  try {
    final image = base64Decode(encoded);
    final intrinsic = comicReferenceSize(image);
    codec = await ui.instantiateImageCodec(image);
    if (codec.frameCount != 1) {
      throw const FormatException('Expected a single comic portrait');
    }
    decoded = (await codec.getNextFrame()).image;
    if ((decoded.width, decoded.height) != intrinsic) {
      throw const FormatException('Inconsistent comic portrait dimensions');
    }
    return image;
  } catch (_) {
    throw StateError('Immagine IA non valida.');
  } finally {
    decoded?.dispose();
    codec?.dispose();
  }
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

String comicPanelStylePrefix(String style, {bool compact = false}) => switch (style) {
  'photo_color' => 'Real color photo.',
  'photo_bw' => 'Real B&W photo.',
  'storybook_doll' => 'Full-color storybook doll.',
  _ => 'Full-color $style${compact ? '' : ' comic'}.',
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
    List<ComicCharacter> characters, List<int> castIndices, String scene, {
      String continuity = '', List<Uint8List> locationReferences = const [],
      List<String> locationLabels = const [], bool reviewedWardrobe = false,
      bool compactOnly = false,
    }) {
  if (castIndices.isEmpty || castIndices.length > 4 ||
      castIndices.toSet().length != castIndices.length ||
      castIndices.any((i) => i < 0 || i >= characters.length) ||
      !comicSceneMatchesCast(scene, castIndices)) {
    throw StateError('Cast della vignetta non valido. Ricrea il fumetto.');
  }
  if (locationReferences.length != locationLabels.length ||
      castIndices.length + locationReferences.length > 4 ||
      (continuity.isEmpty && (locationReferences.isNotEmpty || reviewedWardrobe))) {
    throw StateError('Massimo quattro immagini per vignetta, inclusi tutti i personaggi.');
  }
  String bindings({required bool withNames}) => [
    for (var slot = 0; slot < castIndices.length; slot++)
      'image $slot = C${castIndices[slot] + 1}'
          '${withNames ? ':${jsonEncode(characters[castIndices[slot]].name)}' : ''}',
  ].join('; ');
  // Style is global (the first selected character), never chosen by scene.
  final style = characters.first.style;
  final monochrome = style == 'photo_bw';
  String appearance({required bool compact}) => compact
    ? 'Keep ${monochrome ? 'grayscale/render(no color/sepia)' : 'palette/render(no sepia/BW)'}, '
      'ref face/hair/outfit ${monochrome ? 'tone' : 'hue'}/print. 1 each; no swaps/extras/extra limbs/IDs/text/bubbles.'
    : '${monochrome ? 'Same strictly monochrome grayscale rendering; no color, sepia or halftone shifts.' : 'Same full-color rendering and palette throughout; no sepia, B&W or halftone shifts.'} '
      'Match each portrait face, hair, outfit shape, pattern and ${monochrome ? 'grayscale tones' : 'colors'}. '
      'Scene actions never override appearance. One each, correct visible hands/arms, no extra or duplicated limbs. No swaps, extra people, IDs, text/bubbles.';
  String rulesFor({required bool withNames, required bool compact,
      bool shortBindings = false}) =>
      '${comicPanelStylePrefix(style, compact: compact)} '
      '${shortBindings ? 'Img${[for (var slot=0;slot<castIndices.length;slot++) '$slot=C${castIndices[slot]+1}'].join(';')}'
        : '${withNames ? 'Cast: ' : ''}${bindings(withNames: withNames)}'}. '
      '${appearance(compact: compact)} '
      '${reviewedWardrobe ? (compact ? 'State outfits only override. ' : 'Only explicitly reviewed State outfits override clothes. ') : ''}'
      '${locationLabels.isEmpty ? '' : locationLabels.join('; ') + '. Locations only, no people from these photos. '}'
      '${continuity.isEmpty ? '' : 'State: ' + continuity + '. '}'
      'Scene: ';
  var rules = rulesFor(withNames: !compactOnly, compact: compactOnly);
  // Compact equivalent instructions first; then use canonical labels without
  // optional names, finally an explicit compact slot map. Never truncate the
  // scene/state, drop an identity/location, or relax the 500-char provider cap.
  if (rules.length + scene.length > 500) rules = rulesFor(withNames: true, compact: true);
  if (rules.length + scene.length > 500) rules = rulesFor(withNames: false, compact: true);
  if (rules.length + scene.length > 500) {
    rules = rulesFor(withNames: false, compact: true, shortBindings: true);
  }
  if (rules.length + scene.length > 500) {
    throw StateError('Scena della vignetta troppo lunga. Ricrea il fumetto.');
  }
  return (
    prompt: rules + scene,
    references: [for (final i in castIndices) characters[i].image, ...locationReferences],
  );
}

/// Session-only exact owner-confirmed image request. Normalized references are
/// shared across recipes; originals are not copied or re-uploaded by retry.
class ComicPanelRecipe {
  ComicPanelRecipe(String prompt, List<Uint8List> references, Map<String,int> canvas)
    : prompt = prompt,
      references = List<Uint8List>.unmodifiable(
        references.map((bytes) => bytes.asUnmodifiableView())),
      canvas = Map<String,int>.unmodifiable(canvas);
  final String prompt;
  final List<Uint8List> references;
  final Map<String,int> canvas;
}

class ComicScene {
  ComicScene(this.scene, this.caption, this.dialogue, this.castIndices,
      {this.speeches = const [], ComicPanelRecipe? recipe})
    : _baseRecipe = recipe, _recipe = recipe;
  final List<int> castIndices;
  final String scene, caption, dialogue;
  final List<ComicSpeechSuggestion> speeches;
  final ComicPanelRecipe? _baseRecipe;
  ComicPanelRecipe? _recipe;
  ComicPanelRecipe? get recipe => _recipe;

  // Only an explicitly approved supplement may change the next request.
  // The original immutable recipe stays available for invalidation.
  void useApprovedAnchor(ComicPanelRecipe anchored) {
    if (image != null || _baseRecipe == null || !identical(_recipe, _baseRecipe)) return;
    _recipe = anchored;
  }

  bool invalidateAnchor() {
    if (identical(_recipe, _baseRecipe)) return false;
    _recipe = _baseRecipe;
    return true;
  }
  List<ComicSpeechBubble> bubbles = const [];
  List<ComicSpeechSuggestion>? _retainedSpeech;
  Uint8List? image;

  List<ComicSpeechSuggestion> get speechForReview => _retainedSpeech ?? speeches;
  String get dialogueForReview => _retainedSpeech == null ? dialogue :
      _retainedSpeech!.map((speech) => speech.text).join('\n');

  /// A different illustration invalidates visual tip positions, not the
  /// previously confirmed speaker identities and edited words.
  void replaceIllustration(Uint8List replacement) {
    if (bubbles.isNotEmpty) {
      _retainedSpeech = List<ComicSpeechSuggestion>.unmodifiable(bubbles.map(
        (bubble) => ComicSpeechSuggestion(bubble.speakerIndex, bubble.text)));
    }
    image = replacement;
    bubbles = const [];
  }

  // Owner-reviewed visual action alone cannot alter the proposed dialogue
  // or speaker identities. The actual balloons still need visual approval.
  ComicScene withReviewedAction(String action, {ComicPanelRecipe? recipe}) =>
    ComicScene(action, caption, dialogue, castIndices,
      speeches: speeches, recipe: recipe);
}

/// Validate the whole storyboard before any individual panel request.
List<({String prompt, List<Uint8List> references})> comicPanelInputs(
    List<ComicCharacter> characters, List<ComicScene> scenes, {
      ComicContinuityReview? review,
    }) {
  if (review == null) return [for (final scene in scenes)
      comicPanelInput(characters, scene.castIndices, scene.scene)];
  final plan = review.plan;
  if (review.actions.length != scenes.length || review.angles.length != scenes.length) {
    throw StateError('Stato del fumetto non valido. Verifica luoghi, oggetti e transizioni.');
  }
  if (plan != null) validateComicContinuity(plan,
      scenes.map((scene) => scene.castIndices).toList(), characters.length);
  return [for (var i = 0; i < scenes.length; i++)
    _reviewedPanelInput(characters, scenes[i], review, i)];
}

({String prompt, List<Uint8List> references}) _reviewedPanelInput(
    List<ComicCharacter> characters, ComicScene scene,
    ComicContinuityReview review, int index, {bool compactOnly = false}) {
  final refs = comicLocationReferences(review, index, scene.castIndices.length);
  return comicPanelInput(characters, scene.castIndices, review.actions[index],
    continuity: review.plan == null ? '' : comicContinuityPrompt(review.plan!, index),
    locationReferences: refs.references, locationLabels: refs.labels,
    reviewedWardrobe: review.plan?.panels[index].wardrobeIds.isNotEmpty ?? false,
    compactOnly: compactOnly);
}


/// An anchor is supplemental visual guidance, never a replacement for a
/// portrait/location reference. Only an unbroken, explicitly reviewed state
/// can use it. Raw/legacy stories and transitions are intentionally excluded.
bool comicAnchorStateMatches(ComicContinuityReview review,
    List<ComicScene> scenes, int index) {
  final plan = review.plan;
  if (plan == null || index <= 0 || index >= scenes.length ||
      plan.panels.length != scenes.length || review.angles.length != scenes.length) {
    return false;
  }
  bool sameSet(List<Object> a, List<Object> b) =>
      a.length == b.length && a.toSet().containsAll(b);
  final first = plan.panels.first;
  for (var i = 1; i <= index; i++) {
    final current = plan.panels[i];
    if (current.transition.isNotEmpty || current.locationId != first.locationId ||
        !sameSet(current.propIds, first.propIds) ||
        !sameSet(current.wardrobeIds, first.wardrobeIds) ||
        !sameSet(scenes[i].castIndices, scenes.first.castIndices) ||
        !sameSet(review.angles[i], review.angles.first)) return false;
  }
  return true;
}

/// Preserve reviewed state, cast/location slots and canvas exactly. Only the
/// same helper's compact equivalent may replace its verbose prompt. No
/// truncation or weakening to make room; an ineligible panel is left alone.
ComicPanelRecipe? comicRecipeWithAnchor(ComicPanelRecipe recipe, Uint8List png,
    {String? compactPrompt}) {
  if (recipe.references.length >= 4 || png.isEmpty) return null;
  final suffix = ' Image ${recipe.references.length}: palette/clothes/place only; no pose/cast/layout/text.';
  var prompt = recipe.prompt + suffix;
  if (prompt.length > 500 && compactPrompt != null) prompt = compactPrompt + suffix;
  if (prompt.length > 500) return null;
  final references = [...recipe.references, png];
  if (utf8.encode(jsonEncode(comicImagePayload(references, prompt,
      canvas: recipe.canvas))).length > 5500000) return null;
  return ComicPanelRecipe(prompt, references, recipe.canvas);
}

class _PendingComicStory {
  _PendingComicStory(this.scenes, this.plan, this.ownerLocation,
      {this.recoveryReason, this.recoveryPanel});
  final String? recoveryReason;
  final int? recoveryPanel;
  bool get recoveryNeedsReview => recoveryReason != null;
  final List<ComicScene> scenes;
  final ComicContinuityPlan? plan;
  final String ownerLocation;
  ComicContinuityReview? acceptedReview;
}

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
  _PendingComicStory? _pendingStory;
  String? _comicRunId;
  String _newComicRequestId() {
    final random = math.Random.secure();
    return List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
  ComicInputMode _mode = ComicInputMode.photo;
  String _style = 'chibi';
  Uint8List? _uploaded;
  bool _busy = false;
  String? _error, _notice;
  int _number = 0;
  int _panelCount = 3;
  bool _offerVisualAnchor = false;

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
      List<Uint8List> references, String prompt, {Map<String, int>? canvas,
        bool referencesPrepared = false, int? panelIndex}) async {
    if (references.isEmpty || references.length > 4) {
      throw StateError('Sono supportati da 1 a 4 riferimenti per vignetta.');
    }
    if (prompt.length > 500) {
      throw StateError('Descrizione della vignetta troppo lunga.');
    }
    final pngs = <Uint8List>[];
    for (final reference in references) {
      pngs.add(referencesPrepared ? reference : await ImageStudioRaster.apply(
        reference, ImageStudioRasterOperation.resize, maxSide: 480));
    }
    if (canvas != null && (_comicRunId == null || panelIndex == null)) {
      throw StateError('Storyboard non compatibile. Ricrea il fumetto.');
    }
    final request = http.Request('POST', Uri.base.resolve('/api/cantiere/image/edit'))
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..headers['x-aivexus-comic-request-id'] = _newComicRequestId()
      ..headers['x-aivexus-comic-kind'] = canvas == null ? 'portrait' : 'panel'
      ..body = jsonEncode(comicImagePayload(pngs, prompt, canvas: canvas));
    if (canvas != null) {
      request.headers['x-aivexus-comic-story-id'] = _comicRunId!;
      request.headers['x-aivexus-comic-panel-index'] = panelIndex!.toString();
    }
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
      return await decodeComicPortraitResponse(data);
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
        _pendingStory = null;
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
    final ownerLocation = _where.text.trim();
    final storyId = _newComicRequestId();
    _comicRunId = null;
    setState(() { _busy = true; _error = null; _notice = null;
      _scenes.clear(); _pendingStory = null; });
    final client = widget.client ?? http.Client();
    try {
      final request = http.Request('POST', Uri.base.resolve('/api/cantiere/comic/story'))
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..headers['x-aivexus-comic-request-id'] = storyId
        ..body = jsonEncode({
          'where': ownerLocation,
          'event': _event.text.trim(),
          'version': 2,
          'continuityRecoveryReview': 1,
          'panelCount': _panelCount,
          'language': WorkshopWebLanguageScope.maybeOf(context)?.code ?? 'it',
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
              _ => 'Verifica il servizio.',
            };
            if (data['error'] == 'comic_story_invalid') {
              final detail = switch (data['validationStage']) {
                'json' => 'JSON non valido.',
                'panel_count' => 'Numero di vignette non valido.',
                'panel_fields' => 'Campi della vignetta non validi.',
                'cast' => 'Riferimenti dei personaggi non validi.',
                'speech' => 'Testo delle nuvolette non coerente.',
                'continuity' => 'Continuità della scena non valida.',
                _ => '',
              };
              final panel = data['panel'];
              if (detail.isNotEmpty) {
                final location = panel is int && panel >= 1 && panel <= _panelCount
                    ? ' ${_tr('Vignetta')} $panel/$_panelCount:' : '';
                reason = '${_tr(reason)}$location ${_tr(detail)}';
                if (data['validationStage'] == 'continuity') {
                  final code = data['continuityReason'];
                  if (code is String && _comicContinuityReasonCodes.contains(code)) {
                    reason += ' [${_tr('Codice diagnostico')}: $code]';
                  }
                  reason += ' ${_tr('I personaggi e il testo sono conservati. Se il luogo è poco chiaro, precisalo e premi nuovamente Crea fumetto.')}';
                }
              }
            }
          }
        } catch (_) { /* No private input or provider output is logged. */ }
        throw StateError('${_tr('Storyboard non generato')} (HTTP '
          '${response.statusCode}). ${reason.isEmpty ? _tr('Verifica il servizio.') : _tr(reason)}');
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
      final states = <Object?>[];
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
        final cast = List<int>.unmodifiable(indices.cast<int>());
        final dialogue = data['dialogue'] as String;
        scenes.add(ComicScene(data['scene'] as String,
          data['caption'] as String, dialogue, cast,
          speeches: comicSpeechSuggestions(data['speeches'], cast, dialogue)));
        states.add(data['state']);
      }
      // Legacy and structured storyboards both need an explicit owner review.
      comicPanelInputs(_characters, scenes);
      final recovery = json['recoveryNeedsReview'] == true;
      String? recoveryReason;
      int? recoveryPanel;
      if (recovery) {
        final code = json['continuityReason'], panel = json['panel'];
        const globalReasons = <String>{'continuity_shape', 'locations_invalid',
          'props_invalid', 'wardrobe_invalid'};
        final panelRequired = code is String && !globalReasons.contains(code);
        // A recovery marker is accepted only with the closed reason enum and
        // no optional state at all. Never reinterpret malformed metadata as
        // an ordinary legacy storyboard with its optional raw mode.
        if (code is! String || !_comicContinuityReasonCodes.contains(code) ||
            json.containsKey('continuity') ||
            (json['panels'] as List).any((row) => (row as Map).containsKey('state')) ||
            json.containsKey('panel') != panelRequired ||
            (panelRequired && (panel is! int || panel < 1 || panel > _panelCount))) {
          throw StateError('Storyboard IA non valido.');
        }
        recoveryReason = code;
        recoveryPanel = panel as int?;
      } else if (json.containsKey('recoveryNeedsReview') ||
          json.containsKey('continuityReason') || json.containsKey('panel')) {
        throw StateError('Storyboard IA non valido.');
      }
      final plan = comicContinuityFromJson(json['continuity'], states,
        scenes.map((scene) => scene.castIndices).toList(), _characters.length);
      if (!mounted) return;
      setState(() {
        _comicRunId = storyId;
        _pendingStory = _PendingComicStory(scenes, plan, ownerLocation,
          recoveryReason: recoveryReason, recoveryPanel: recoveryPanel);
      });
      await _reviewPendingStory();
    } catch (error) {
      if (mounted) setState(() =>
        _error = error.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (widget.client == null) client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _discardPendingStory() {
    if (_pendingStory != null && !_busy) setState(() {
      _pendingStory = null; _notice = null;
    });
  }

  Future<void> _resumePendingStory() async {
    if (_busy || _pendingStory == null) return;
    setState(() { _busy = true; _error = null; });
    try { await _reviewPendingStory(); }
    catch (error) {
      if (mounted) setState(() =>
        _error = error.toString().replaceFirst('Bad state: ', ''));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Future<void> _reviewPendingStory() async {
    final pending = _pendingStory;
    if (pending == null || !mounted) return;
    final language = WorkshopWebLanguageScope.maybeOf(context);
    final review = await showDialog<ComicContinuityReview>(
      context: context,
      builder: (_) => ComicContinuityEditor(initial: pending.plan,
        recoveryNeedsReview: pending.recoveryNeedsReview,
        recoveryReason: pending.recoveryReason, recoveryPanel: pending.recoveryPanel,
        previousReview: pending.acceptedReview,
        actions: pending.scenes.map((scene) => scene.scene).toList(),
        ownerLocation: pending.ownerLocation,
        casts: pending.scenes.map((scene) => scene.castIndices).toList(),
        names: _characters.map((character) => character.name).toList(),
        translate: language?.text ?? ((String source) => source),
        preflight: (candidate) {
          comicPanelInputs(_characters, pending.scenes, review: candidate);
        }),
    );
    if (!mounted || !identical(pending, _pendingStory)) return;
    if (review == null) {
      setState(() => _notice = 'Storyboard pronto: rivedilo senza una nuova richiesta IA.');
      return;
    }
    if (pending.recoveryNeedsReview && review.plan == null) {
      throw StateError('Stato del fumetto non valido. Verifica luoghi, oggetti e transizioni.');
    }
    // Keep the accepted editable state and original local photos if any
    // normalization/preflight fails before the first illustration request.
    pending.acceptedReview = review;
    // Compute all prompt/reference pairs, including optional local location
    // photos, before the first image inference. Never omit a cast reference.
    final inputs = comicPanelInputs(_characters, pending.scenes, review: review);
    // Decode and normalize every selected reference before any illustration
    // request. A broken later location photo cannot consume earlier images.
    final normalized = Map<Uint8List, Uint8List>.identity();
    Future<Uint8List> prepare(Uint8List original) async {
      final existing = normalized[original];
      if (existing != null) return existing;
      comicReferenceSize(original);
      final png = await ImageStudioRaster.apply(
        original, ImageStudioRasterOperation.resize, maxSide: 480);
      normalized[original] = png;
      return png;
    }
    final firstPortrait = await prepare(_characters.first.image);
    final canvas = comicCanvasFromPng(firstPortrait);
    final prepared = <List<Uint8List>>[];
    for (final input in inputs) {
      final pngs = <Uint8List>[];
      for (final reference in input.references) {
        if (!mounted || !identical(pending, _pendingStory)) return;
        pngs.add(await prepare(reference));
      }
      if (utf8.encode(jsonEncode(comicImagePayload(pngs, input.prompt,
          canvas: canvas))).length > 5500000) {
        throw StateError('Riferimenti della vignetta troppo grandi.');
      }
      prepared.add(pngs);
    }
    if (!mounted || !identical(pending, _pendingStory)) return;
    setState(() {
      _pendingStory = null;
      _notice = null;
      _scenes.addAll([for (var i = 0; i < pending.scenes.length; i++)
        pending.scenes[i].withReviewedAction(review.actions[i],
          recipe: ComicPanelRecipe(inputs[i].prompt, prepared[i], canvas))]);
    });
    for (var i = 0; i < inputs.length; i++) {
      if (!mounted) return;
      final scene = _scenes[i];
      try {
        final image = await _renderPanelRecipe(scene.recipe!, i);
        if (!mounted || !_scenes.contains(scene)) return;
        setState(() => scene.replaceIllustration(image));
        if (i == 0 && _offerVisualAnchor) await _offerFirstPanelAnchor(review, scene, image);
      } catch (error) {
        if (!mounted || !_scenes.contains(scene)) return;
        throw StateError(comicPanelFailureMessage(error, i + 1, inputs.length, _tr));
      }
    }
    if (mounted) setState(() => _notice = 'Fumetto pronto. Puoi scaricarlo.');
  }


  Future<void> _offerFirstPanelAnchor(ComicContinuityReview review,
      ComicScene first, Uint8List image) async {
    if (!mounted || _scenes.isEmpty || !identical(_scenes.first, first)) return;
    final project = List<ComicScene>.of(_scenes);
    bool currentProject() => mounted && _scenes.length == project.length &&
      identical(first.image, image) &&
      List.generate(project.length, (i) => identical(project[i], _scenes[i])).every((same) => same);
    final eligible = [for (var index = 1; index < _scenes.length; index++)
      if (comicAnchorStateMatches(review, _scenes, index)) index];
    if (eligible.isEmpty) return;
    final candidates = <int, ComicPanelRecipe>{};
    try {
      final anchor = await ImageStudioRaster.apply(
        image, ImageStudioRasterOperation.resize, maxSide: 480);
      if (!currentProject()) return;
      for (final index in eligible) {
        final current = _scenes[index].recipe!;
        var recipe = comicRecipeWithAnchor(current, anchor);
        if (recipe == null) {
          final compact = _reviewedPanelInput(_characters, _scenes[index], review, index,
            compactOnly: true);
          recipe = comicRecipeWithAnchor(current, anchor, compactPrompt: compact.prompt);
        }
        if (recipe != null) candidates[index] = recipe;
      }
    } catch (_) {
      // The supplemental image must never prevent the original recipes.
      return;
    }
    if (candidates.isEmpty) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_tr('Usare la prima vignetta come riferimento?')),
        content: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min, children: [
            Image.memory(image, height: 180, fit: BoxFit.contain),
            Text('${_tr('Vignette compatibili')}: ${candidates.keys.map((i) => i + 1).join(', ')}'),
            Text(_tr('Usa solo se colori, abiti e ambiente sono corretti. I ritratti e le foto del luogo restano inclusi. Nessuna richiesta aggiuntiva. Non garantisce una corrispondenza perfetta.')),
          ],
        )),
        actions: [
          TextButton(key: const Key('comic_anchor_skip'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(_tr('Continua senza riferimento'))),
          FilledButton(key: const Key('comic_anchor_confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(_tr('Usa la prima vignetta'))),
        ],
      ),
    );
    if (approved != true || !currentProject()) return;
    // Later panels have not rendered yet. Retain the approved bytes until a
    // successful first-panel replacement; never silently retarget to it.
    setState(() {
      for (final entry in candidates.entries) {
        final scene = _scenes[entry.key];
        scene.useApprovedAnchor(entry.value);
      }
    });
  }

  Future<Uint8List> _renderPanelRecipe(ComicPanelRecipe recipe, int panelIndex) =>
      _editWithReferences(recipe.references, recipe.prompt,
        canvas: recipe.canvas, referencesPrepared: true, panelIndex: panelIndex);

  Future<void> _regeneratePanel(ComicScene scene) async {
    final recipe = scene.recipe;
    if (_busy || recipe == null || !_scenes.contains(scene)) return;
    final title = _tr('Rigenera questa vignetta');
    final content = _tr('Solo questa vignetta: una nuova richiesta immagini con gli stessi riferimenti e lo stesso stato. Le altre vignette restano uguali. Le nuvolette dovranno essere riposizionate.');
    final cancel = _tr('Annulla');
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(key: const Key('comic_regenerate_cancel'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(cancel)),
          FilledButton(key: const Key('comic_regenerate_confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(title)),
        ],
      ),
    );
    if (!mounted || approved != true || _busy ||
        !_scenes.contains(scene) || !identical(scene.recipe, recipe)) return;
    setState(() { _busy = true; _error = null; _notice = null; });
    try {
      final image = await _renderPanelRecipe(recipe, _scenes.indexOf(scene));
      if (!mounted || !_scenes.contains(scene) ||
          !identical(scene.recipe, recipe)) return;
      setState(() {
        scene.replaceIllustration(image);
        var invalidated = false;
        if (identical(_scenes.first, scene)) {
          for (final later in _scenes.skip(1)) {
            if (later.invalidateAnchor()) invalidated = true;
          }
        }
        _notice = invalidated
          ? 'Prima vignetta sostituita. Le prossime rigenerazioni useranno i riferimenti originali; le immagini esistenti non cambiano.'
          : 'Vignetta rigenerata. Verifica personaggi, ambiente e nuvolette.';
      });
    } catch (error) {
      if (mounted && _scenes.contains(scene)) setState(() =>
        _error = comicPanelFailureMessage(error, _scenes.indexOf(scene) + 1, _scenes.length, _tr));
    } finally { if (mounted) setState(() => _busy = false); }
  }

  Size _panelSize(ComicScene scene) {
    final (width, height) = comicIntrinsicSize(scene.image!);
    return Size(width.toDouble(), height.toDouble());
  }

  bool _hasConfirmedBubbles(ComicScene scene, Size size) =>
      scene.bubbles.isNotEmpty &&
      comicSpeechBubblesFit(size, scene.castIndices, scene.bubbles);

  Future<void> _editSpeech(ComicScene scene) async {
    if (_busy || scene.image == null || !_scenes.contains(scene)) return;
    final size = _panelSize(scene);
    final language = WorkshopWebLanguageScope.maybeOf(context);
    final selected = await showDialog<List<ComicSpeechBubble>>(
      context: context,
      builder: (context) => ComicSpeechEditor(
        image: scene.image!, source: size,
        speakers: {for (final i in scene.castIndices) i: _characters[i].name},
        suggestions: scene.speechForReview, dialogue: scene.dialogueForReview,
        previous: scene.bubbles,
        translate: language?.text ?? ((String source) => source)),
    );
    if (!mounted || _busy || !_scenes.contains(scene) || selected == null ||
        !comicSpeechBubblesFit(size, scene.castIndices, selected)) return;
    setState(() => scene.bubbles = List<ComicSpeechBubble>.unmodifiable(selected));
  }

  Widget _panelPreview(ComicScene scene) {
    final size = _panelSize(scene);
    return AspectRatio(aspectRatio: size.aspectRatio,
      child: Stack(fit: StackFit.expand, children: [
        Image.memory(scene.image!, fit: BoxFit.contain),
        if (_hasConfirmedBubbles(scene, size))
          CustomPaint(painter: ComicSpeechOverlay(size, scene.castIndices, scene.bubbles)),
      ]));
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
      final panelSize = Size(first.width.toDouble(), first.height.toDouble());
      final confirmed = _scenes.map((scene) => _hasConfirmedBubbles(scene, panelSize)).toList();
      for (var i = 0; i < _scenes.length; i++) {
        final text = (i + 1).toString() + '. ' + _scenes[i].caption +
          (confirmed[i] ? '' : '\n' + _scenes[i].dialogueForReview);
        final painter = TextPainter(
          text: TextSpan(text: text, style: const TextStyle(
            color: Color(0xFF242424), fontSize: 24)),
          textDirection: TextDirection.ltr,
        );
        painters.add(painter);
        painter.layout(maxWidth: comicExportCaptionWidth);
      }
      final layout = comicExportLayout(
          panelSize,
          painters.map((painter) => painter.height).toList());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawColor(const Color(0xFFFFFFFF), BlendMode.src);
      for (var i = 0; i < _scenes.length; i++) {
        final box = layout.panels[i];
        drawComicPanelImage(canvas, images[i], box);
        if (confirmed[i]) {
          paintComicSpeechBubbles(canvas, box, panelSize,
            _scenes[i].castIndices, _scenes[i].bubbles);
        }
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
                        _characters.removeAt(i); _scenes.clear(); _pendingStory = null; _notice = null;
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
                  enabled: !_busy, onChanged: (_) => _discardPendingStory(),
                  maxLength: 180, decoration: InputDecoration(
                    border: const OutlineInputBorder(), labelText: _tr('Dove si svolge?'),
                    hintText: _tr('In un giardino incantato…'))),
                const SizedBox(height: 10),
                TextField(key: const Key('comic_event'), controller: _event,
                  enabled: !_busy, onChanged: (_) => _discardPendingStory(),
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
                      _pendingStory = null; _notice = null;
                    });
                  },
                ),
                const SizedBox(height: 10),
                CheckboxListTile(
                  key: const Key('comic_offer_anchor'),
                  value: _offerVisualAnchor,
                  onChanged: _busy ? null : (value) => setState(() =>
                    _offerVisualAnchor = value ?? false),
                  title: Text(_tr('Proponi la prima vignetta come riferimento (facoltativo)')),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
                FilledButton.icon(key: const Key('comic_generate_story'),
                  onPressed: _busy ? null : _createStory,
                  icon: const Icon(Icons.auto_stories),
                  label: Text(_busy ? _tr('L’IA lavora…') :
                    '${_tr('Crea fumetto')} ($_panelCount ${_tr('vignette')})'),
                ),
                if (_pendingStory != null)
                  OutlinedButton(key: const Key('comic_review_pending'),
                    onPressed: _busy ? null : _resumePendingStory,
                    child: Text(_tr('Rivedi storyboard senza nuova richiesta'))),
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
                        _panelPreview(_scenes[i])
                      else SizedBox(height: 120,
                        child: Center(child: Text(_tr('Immagine non generata')))),
                      Text(_scenes[i].caption),
                      if (_scenes[i].image == null ||
                          !_hasConfirmedBubbles(_scenes[i], _panelSize(_scenes[i])))
                        Text(_scenes[i].dialogueForReview),
                      if (_scenes[i].image != null)
                        OutlinedButton(key: Key('comic_speech_edit_$i'),
                          onPressed: _busy ? null : () => _editSpeech(_scenes[i]),
                          child: Text(_tr('Modifica nuvolette'))),
                      if (_scenes[i].recipe != null)
                        OutlinedButton(key: Key('comic_regenerate_panel_$i'),
                          onPressed: _busy ? null : () => _regeneratePanel(_scenes[i]),
                          child: Text(_tr('Rigenera questa vignetta'))),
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
