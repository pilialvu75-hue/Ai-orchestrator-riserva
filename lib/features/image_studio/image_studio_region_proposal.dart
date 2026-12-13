import 'dart:math' as math;
import 'dart:typed_data';

/// Deliberately narrow foreground locator. It neither names objects nor
/// guesses which body part or item a prompt refers to.
abstract final class ImageStudioRegionProposal {
  static const sampleSide = 64;

  /// Allow instructions about the whole main subject, but not a specific
  /// named object, its parts, or multiple edits. Unclear prompts stay manual.
  static bool requestsMainSubject(String prompt) {
    final text = prompt.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (text.isEmpty ||
        text.length > 200 ||
        RegExp(
          r'[;,\n]|\b(and|also|e|anche|et|aussi|y|también|background|sfondo|arrière-plan|fondo)\b',
        ).hasMatch(text)) {
      return false;
    }
    return _subjectPrompts.any((pattern) => pattern.hasMatch(text));
  }

  static final _subjectPrompts = <RegExp>[
    RegExp(
      r"^(make|recolor|paint|color|change the color of) (the )?(main )?(subject|object)( in| to)? (blue|red|green|yellow|white|black|orange|purple|pink|grey|gray|brown)[.!]?$",
    ),
    RegExp(
      r"^(colora|ricolora|dipingi|rendi|cambia il colore del) (il )?(soggetto|oggetto)( principale)?( (di|in))? (blu|rosso|verde|giallo|bianco|nero|arancione|viola|rosa|grigio|marrone)[.!]?$",
    ),
    RegExp(
      r"^(colore|recolore|peins|rends|change la couleur du) (le )?(sujet|objet)( principal)?( en)? (bleu|rouge|vert|jaune|blanc|noir|orange|violet|rose|gris|marron)[.!]?$",
    ),
    RegExp(
      r"^(colorea|recolorea|pinta|pon|cambia el color del) (el )?(sujeto|objeto)( principal)?( de| en)? (azul|rojo|verde|amarillo|blanco|negro|naranja|morado|rosa|gris|marrón)[.!]?$",
    ),
  ];

  /// Return a pixel box on a small RGBA preview only when the four borders
  /// agree on one background and exactly one compact foreground dominates.
  /// This is a proposal, not a mask: the caller must render it for review.
  static ({int left, int top, int right, int bottom})? locate(
    Uint8List rgba,
    int width,
    int height,
  ) {
    if (width < 16 ||
        height < 16 ||
        width > sampleSide ||
        height > sampleSide ||
        rgba.length != width * height * 4) {
      return null;
    }
    final area = width * height;
    final border = <int>[];
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (x == 0 || y == 0 || x == width - 1 || y == height - 1) {
          border.add((y * width + x) * 4);
        }
      }
    }
    final median = List<int>.generate(3, (channel) {
      final values = border.map((p) => rgba[p + channel]).toList()..sort();
      return values[values.length ~/ 2];
    });
    int distance(int i) => math.max(
      (rgba[i] - median[0]).abs(),
      math.max(
        (rgba[i + 1] - median[1]).abs(),
        (rgba[i + 2] - median[2]).abs(),
      ),
    );
    // Transparent edges, gradients, or subjects touching an edge are not
    // reliable enough for unattended proposal.
    if (border.any((i) => rgba[i + 3] < 250 || distance(i) > 18)) return null;

    final cells = Uint8List(area);
    var foreground = 0;
    for (var p = 0; p < area; p++) {
      if (rgba[p * 4 + 3] < 250) return null;
      if (distance(p * 4) >= 38) {
        cells[p] = 1;
        foreground++;
      }
    }
    if (foreground < area * .04 || foreground > area * .39) return null;
    final queue = Int32List(area);
    var biggest = 0;
    var left = 0, top = 0, right = 0, bottom = 0;
    for (var start = 0; start < area; start++) {
      if (cells[start] == 0) continue;
      var count = 1;
      var scan = 0;
      var l = width, t = height, r = 0, b = 0;
      queue[0] = start;
      cells[start] = 0;
      void enqueue(int next) {
        if (cells[next] == 0) return;
        cells[next] = 0;
        queue[count++] = next;
      }

      while (scan < count) {
        final pixel = queue[scan++];
        final x = pixel % width;
        final y = pixel ~/ width;
        l = math.min(l, x);
        t = math.min(t, y);
        r = math.max(r, x + 1);
        b = math.max(b, y + 1);
        if (x > 0) enqueue(pixel - 1);
        if (x + 1 < width) enqueue(pixel + 1);
        if (y > 0) enqueue(pixel - width);
        if (y + 1 < height) enqueue(pixel + width);
      }
      if (count > biggest) {
        biggest = count;
        left = l;
        top = t;
        right = r;
        bottom = b;
      }
    }
    final box = (right - left) * (bottom - top);
    if (biggest < foreground * .94 ||
        biggest < box * .60 ||
        right - left < 6 ||
        bottom - top < 6 ||
        left < 2 ||
        top < 2 ||
        right > width - 2 ||
        bottom > height - 2) {
      return null;
    }
    final padded = (right - left + 2) * (bottom - top + 2);
    if (padded > area * .46) return null;
    return (left: left - 1, top: top - 1, right: right + 1, bottom: bottom + 1);
  }
}
