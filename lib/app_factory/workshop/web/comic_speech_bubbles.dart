import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PathOperation;

import 'package:flutter/material.dart';

class ComicSpeechSuggestion {
  const ComicSpeechSuggestion(this.speakerIndex, this.text);
  final int speakerIndex;
  final String text;
}

/// Optional version-2 story extension; a plain legacy dialogue is retained.
List<ComicSpeechSuggestion> comicSpeechSuggestions(
    Object? raw, List<int> cast, String dialogue) {
  if (raw == null) return const [];
  if (raw is! List || raw.length > 2 || dialogue.length > 160 ||
      (raw.isEmpty && dialogue.isNotEmpty)) {
    throw StateError('Dialogo strutturato non valido.');
  }
  final result = <ComicSpeechSuggestion>[];
  for (final item in raw) {
    if (item is! Map || item['speakerIndex'] is! int ||
        !cast.contains(item['speakerIndex']) || item['text'] is! String) {
      throw StateError('Dialogo strutturato non valido.');
    }
    final text = item['text'] as String;
    if (text.isEmpty || text != text.trim() || text.length > 160) {
      throw StateError('Dialogo strutturato non valido.');
    }
    result.add(ComicSpeechSuggestion(item['speakerIndex'] as int, text));
  }
  if (result.map((item) => item.text).join('\n') != dialogue) {
    throw StateError('Dialogo strutturato non valido.');
  }
  return List<ComicSpeechSuggestion>.unmodifiable(result);
}

enum ComicBubbleCorner { topLeft, topRight, bottomLeft, bottomRight }

/// The owner chooses both the speaker and the tip on the actual rendered image.
class ComicSpeechBubble {
  const ComicSpeechBubble({
    required this.speakerIndex,
    required this.text,
    required this.corner,
    required this.tip,
  });
  final int speakerIndex;
  final String text;
  final ComicBubbleCorner corner;
  final Offset tip; // normalized panel coordinates, not model-generated.
}

class _BubbleGeometry {
  _BubbleGeometry(this.box, this.tail, this.outline, this.text);
  final Rect box;
  final Path tail, outline;
  final TextPainter text;
  void dispose() => text.dispose();
}

const _designWidth = 420.0;
const _bubbleWidth = 186.0;
const _padding = 10.0;
const _margin = 12.0;

Size? _designSize(Size source) {
  if (!source.width.isFinite || !source.height.isFinite ||
      source.width <= 0 || source.height <= 0 ||
      source.aspectRatio < 256 / 480 || source.aspectRatio > 480 / 256) {
    return null;
  }
  return Size(_designWidth, _designWidth / source.aspectRatio);
}

_BubbleGeometry? _one(Size size, ComicSpeechBubble bubble) {
  if (!bubble.tip.dx.isFinite || !bubble.tip.dy.isFinite ||
      bubble.tip.dx <= 0 || bubble.tip.dx >= 1 ||
      bubble.tip.dy <= 0 || bubble.tip.dy >= 1 ||
      bubble.text.trim().isEmpty || bubble.text != bubble.text.trim() ||
      bubble.text.length > 160) return null;
  final text = TextPainter(
    text: TextSpan(text: bubble.text, style: const TextStyle(
      color: Colors.black, fontSize: 16, height: 1.15)),
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.center,
  )..layout(minWidth: _bubbleWidth - 2 * _padding,
      maxWidth: _bubbleWidth - 2 * _padding);
  final height = math.max(48.0, text.height + 2 * _padding).toDouble();
  if (!height.isFinite || height > math.min(150.0, size.height * .43)) {
    text.dispose();
    return null;
  }
  final right = bubble.corner == ComicBubbleCorner.topRight ||
      bubble.corner == ComicBubbleCorner.bottomRight;
  final bottom = bubble.corner == ComicBubbleCorner.bottomLeft ||
      bubble.corner == ComicBubbleCorner.bottomRight;
  final box = Rect.fromLTWH(
    right ? size.width - _margin - _bubbleWidth : _margin,
    bottom ? size.height - _margin - height : _margin,
    _bubbleWidth, height);
  final tip = Offset(bubble.tip.dx * size.width, bubble.tip.dy * size.height);
  final nearest = Offset(tip.dx.clamp(box.left, box.right).toDouble(),
    tip.dy.clamp(box.top, box.bottom).toDouble());
  final distance = (tip - nearest).distance;
  if (box.inflate(8).contains(tip) || distance < 12 || distance > 200) {
    text.dispose();
    return null;
  }
  final xGap = (tip.dx - nearest.dx).abs();
  final yGap = (tip.dy - nearest.dy).abs();
  late Offset a, b;
  if (xGap >= yGap && xGap > 0) {
    final x = tip.dx < box.left ? box.left : box.right;
    final y = tip.dy.clamp(box.top + 20, box.bottom - 20).toDouble();
    a = Offset(x, y - 8);
    b = Offset(x, y + 8);
  } else {
    final y = tip.dy < box.top ? box.top : box.bottom;
    final x = tip.dx.clamp(box.left + 20, box.right - 20).toDouble();
    a = Offset(x - 8, y);
    b = Offset(x + 8, y);
  }
  // The tail overlaps its own box by 1px so the union has a continuous outline.
  final inward = xGap >= yGap && xGap > 0
      ? Offset(tip.dx < box.left ? 1 : -1, 0)
      : Offset(0, tip.dy < box.top ? 1 : -1);
  a += inward;
  b += inward;
  final tail = Path()..moveTo(a.dx, a.dy)..lineTo(tip.dx, tip.dy)
    ..lineTo(b.dx, b.dy)..close();
  final rounded = Path()..addRRect(RRect.fromRectAndRadius(box,
    const Radius.circular(15)));
  return _BubbleGeometry(box, tail,
    Path.combine(PathOperation.union, rounded, tail), text);
}

List<_BubbleGeometry>? _layout(Size source, List<int> cast,
    List<ComicSpeechBubble> bubbles) {
  final size = _designSize(source);
  if (size == null || bubbles.length > 2 ||
      bubbles.any((bubble) => !cast.contains(bubble.speakerIndex) || bubble.text.length > 160) ||
      bubbles.fold<int>(bubbles.isEmpty ? 0 : bubbles.length - 1,
        (sum, bubble) => sum + bubble.text.length) > 160) return null;
  final result = <_BubbleGeometry>[];
  for (final bubble in bubbles) {
    final next = _one(size, bubble);
    if (next == null) {
      for (final geometry in result) { geometry.dispose(); }
      return null;
    }
    if (result.any((other) =>
        other.box.inflate(2).overlaps(next.box) ||
        other.box.inflate(2).overlaps(next.tail.getBounds().inflate(2)) ||
        next.box.inflate(2).overlaps(other.tail.getBounds().inflate(2)) ||
        next.tail.getBounds().inflate(2).overlaps(other.tail.getBounds().inflate(2)))) {
      next.dispose();
      for (final geometry in result) { geometry.dispose(); }
      return null;
    }
    result.add(next);
  }
  return result;
}

/// Check the same fixed design geometry used by preview and PNG export.
bool comicSpeechBubblesFit(Size source, List<int> cast,
    List<ComicSpeechBubble> bubbles) {
  final layout = _layout(source, cast, bubbles);
  if (layout == null) return false;
  for (final geometry in layout) { geometry.dispose(); }
  return true;
}

void paintComicSpeechBubbles(Canvas canvas, Rect panel, Size source,
    List<int> cast, List<ComicSpeechBubble> bubbles) {
  final size = _designSize(source);
  if (size == null || !panel.width.isFinite || !panel.height.isFinite ||
      panel.width <= 0 || panel.height <= 0 ||
      (panel.width / panel.height - source.aspectRatio).abs() > .001) return;
  final layout = _layout(source, cast, bubbles);
  if (layout == null) return;
  canvas.save();
  try {
    canvas.clipRect(panel);
    canvas.translate(panel.left, panel.top);
    canvas.scale(panel.width / size.width, panel.height / size.height);
    for (final geometry in layout) {
      canvas.drawPath(geometry.outline, Paint()..color = Colors.white);
      canvas.drawPath(geometry.outline, Paint()..color = Colors.black
        ..style = PaintingStyle.stroke..strokeWidth = 1.8);
      geometry.text.paint(canvas, Offset(
        geometry.box.left + _padding,
        geometry.box.center.dy - geometry.text.height / 2));
    }
  } finally {
    canvas.restore();
    for (final geometry in layout) { geometry.dispose(); }
  }
}

class ComicSpeechOverlay extends CustomPainter {
  const ComicSpeechOverlay(this.source, this.cast, this.bubbles);
  final Size source;
  final List<int> cast;
  final List<ComicSpeechBubble> bubbles;
  @override
  void paint(Canvas canvas, Size size) => paintComicSpeechBubbles(
    canvas, Offset.zero & size, source, cast, bubbles);
  @override
  bool shouldRepaint(covariant ComicSpeechOverlay oldDelegate) => true;
}

class _DraftBubble {
  _DraftBubble(this.speaker, String text, this.corner, [this.tip])
    : text = TextEditingController(text: text);
  int? speaker;
  final TextEditingController text;
  ComicBubbleCorner corner;
  Offset? tip;
  ComicSpeechBubble? confirmed() {
    final index = speaker, point = tip;
    if (index == null || point == null) return null;
    return ComicSpeechBubble(speakerIndex: index, text: text.text,
      corner: corner, tip: point);
  }
}

class ComicSpeechEditor extends StatefulWidget {
  const ComicSpeechEditor({super.key, required this.image,
    required this.source, required this.speakers, required this.suggestions,
    required this.dialogue, required this.previous, required this.translate});
  final Uint8List image;
  final Size source;
  final Map<int, String> speakers;
  final List<ComicSpeechSuggestion> suggestions;
  final String dialogue;
  final List<ComicSpeechBubble> previous;
  final String Function(String) translate;
  @override
  State<ComicSpeechEditor> createState() => _ComicSpeechEditorState();
}

class _ComicSpeechEditorState extends State<ComicSpeechEditor> {
  final drafts = <_DraftBubble>[];
  final retired = <_DraftBubble>[];
  int active = 0;
  String tr(String source) => widget.translate(source);
  @override
  void initState() {
    super.initState();
    if (widget.previous.isNotEmpty) {
      for (final bubble in widget.previous) {
        drafts.add(_DraftBubble(bubble.speakerIndex, bubble.text, bubble.corner, bubble.tip));
      }
    } else if (widget.suggestions.isNotEmpty) {
      for (final suggestion in widget.suggestions) {
        drafts.add(_DraftBubble(suggestion.speakerIndex, suggestion.text,
          drafts.isEmpty ? ComicBubbleCorner.topLeft : ComicBubbleCorner.topRight));
      }
    } else {
      drafts.add(_DraftBubble(null, widget.dialogue, ComicBubbleCorner.topLeft));
    }
  }
  @override
  void dispose() {
    for (final draft in [...drafts, ...retired]) { draft.text.dispose(); }
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final cast = widget.speakers.keys.toList();
    final bubbles = drafts.map((draft) => draft.confirmed()).whereType<ComicSpeechBubble>().toList();
    final fit = comicSpeechBubblesFit(widget.source, cast, bubbles);
    final ready = drafts.isNotEmpty && bubbles.length == drafts.length && fit;
    String cornerLabel(ComicBubbleCorner corner) => tr(switch (corner) {
      ComicBubbleCorner.topLeft => 'In alto a sinistra',
      ComicBubbleCorner.topRight => 'In alto a destra',
      ComicBubbleCorner.bottomLeft => 'In basso a sinistra',
      ComicBubbleCorner.bottomRight => 'In basso a destra',
    });
    return AlertDialog(
      title: Text(tr('Modifica nuvolette')),
      content: SizedBox(width: 420, child: SingleChildScrollView(child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr('Verifica chi parla, il testo e la posizione sulla vignetta reale.')),
          for (var i = 0; i < drafts.length; i++) ...[
            const Divider(),
            DropdownButtonFormField<int>(
              key: ValueKey('comic_speaker_$i'),
              initialValue: drafts[i].speaker,
              isExpanded: true,
              decoration: InputDecoration(labelText: tr('Personaggio che parla')),
              items: [for (final entry in widget.speakers.entries)
                DropdownMenuItem(value: entry.key, child: Text('C${entry.key + 1} · ${entry.value}', overflow: TextOverflow.ellipsis))],
              onChanged: (value) => setState(() => drafts[i].speaker = value),
            ),
            TextField(key: ValueKey('comic_speech_text_$i'), controller: drafts[i].text,
              maxLength: 160, maxLines: 3,
              decoration: InputDecoration(labelText: tr('Testo della nuvoletta')),
              onChanged: (_) => setState(() {})),
            DropdownButtonFormField<ComicBubbleCorner>(
              key: ValueKey('comic_speech_corner_$i'),
              initialValue: drafts[i].corner,
              isExpanded: true,
              items: [for (final corner in ComicBubbleCorner.values)
                DropdownMenuItem(value: corner, child: Text(cornerLabel(corner)))],
              onChanged: (value) {
                if (value != null) setState(() => drafts[i].corner = value);
              }),
            OutlinedButton(key: ValueKey('comic_speech_tip_$i'),
              onPressed: () => setState(() => active = i),
              child: Text(tr(active == i ? 'Tocca la vignetta per scegliere la punta' : 'Scegli punta'))),
          ],
          if (drafts.length > 1)
            TextButton(onPressed: () => setState(() {
              retired.add(drafts.removeLast()); active = 0;
            }), child: Text(tr('Rimuovi ultima nuvoletta'))),
          if (drafts.length < 2)
            TextButton(onPressed: () => setState(() {
              drafts.add(_DraftBubble(null, '', ComicBubbleCorner.topRight)); active = drafts.length - 1;
            }), child: Text(tr('Aggiungi nuvoletta'))),
          Text(tr('La punta deve indicare il personaggio scelto senza coprire altri elementi.')),
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = width / widget.source.aspectRatio;
            return GestureDetector(
              key: const Key('comic_speech_panel'),
              onTapUp: (details) {
                if (active >= drafts.length) return;
                setState(() => drafts[active].tip = Offset(
                  details.localPosition.dx / width, details.localPosition.dy / height));
              },
              child: SizedBox(width: width, height: height,
                child: Stack(fit: StackFit.expand, children: [
                  Image.memory(widget.image, fit: BoxFit.contain),
                  if (fit) CustomPaint(painter: ComicSpeechOverlay(widget.source, cast, bubbles)),
                ])));
          }),
          if (!fit)
            Text(tr('Nuvolette sovrapposte, troppo grandi o punta non valida.'),
              style: const TextStyle(color: Colors.orange)),
          Text(tr('Solo le nuvolette confermate sostituiscono il dialogo sotto la vignetta.')),
        ],
      ))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Annulla'))),
        TextButton(onPressed: () => Navigator.pop(context, <ComicSpeechBubble>[]),
          child: Text(tr('Usa dialogo sotto'))),
        FilledButton(key: const Key('comic_confirm_speech'),
          onPressed: ready ? () => Navigator.pop(context,
            List<ComicSpeechBubble>.unmodifiable(bubbles)) : null,
          child: Text(tr('Conferma nuvolette'))),
      ],
    );
  }
}
