import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'image_studio_edit_mask.dart';
import 'image_studio_engine.dart';
import 'image_studio_raster.dart';
import 'image_studio_region_proposal.dart';

final class ImageStudioSelection {
  const ImageStudioSelection(this.bounds, {this.oval = false});
  final ui.Rect bounds;
  final bool oval;
}

/// The reference and result use one square provider canvas, with letterboxing
/// rather than stretching. No result with unexpected dimensions is accepted.
final class ImageStudioLocalEdit {
  const ImageStudioLocalEdit._(this.reference, this.width, this.height, this._placement);

  static const canvasSide = 480; // Multiple of 16, below the route's 512 px limit.
  static const maxRegions = 12;
  final Uint8List reference;
  final int width;
  final int height;
  final ui.Rect _placement;

  static Future<ImageStudioLocalEdit> prepare(Uint8List original) async {
    final image = await _decode(original);
    try {
      final scale = canvasSide / math.max(image.width, image.height);
      final w = math.max(1, (image.width * scale).round());
      final h = math.max(1, (image.height * scale).round());
      final fit = ui.Rect.fromLTWH(
          ((canvasSide - w) ~/ 2).toDouble(), ((canvasSide - h) ~/ 2).toDouble(),
          w.toDouble(), h.toDouble());
      final centered = await _render(
        image, _full(image), fit, canvasSide, canvasSide, fill: true,
      );
      try {
        return ImageStudioLocalEdit._(
            await _bytes(centered, ui.ImageByteFormat.png), image.width, image.height, fit);
      } finally {
        centered.dispose();
      }
    } finally {
      image.dispose();
    }
  }

  /// Derive only a suggested local region; no service or network is called.
  static Future<ImageStudioSelection?> suggestMainSubject(
      Uint8List original, String prompt) async {
    if (!ImageStudioRegionProposal.requestsMainSubject(prompt)) return null;
    final image = await _decode(original);
    try {
      final scale = ImageStudioRegionProposal.sampleSide /
          math.max(image.width, image.height);
      final w = math.max(1, (image.width * scale).round());
      final h = math.max(1, (image.height * scale).round());
      final sample = await _render(
        image, _full(image), ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), w, h,
      );
      try {
        final box = ImageStudioRegionProposal.locate(
          await _bytes(sample, ui.ImageByteFormat.rawRgba), w, h,
        );
        if (box == null) return null;
        final selection = ImageStudioSelection(ui.Rect.fromLTRB(
          box.left / w, box.top / h, box.right / w, box.bottom / h,
        ));
        coverageFor(image.width, image.height, [selection]);
        return selection;
      } finally {
        sample.dispose();
      }
    } finally {
      image.dispose();
    }
  }

  /// Selections are normalized against the source photo, never the UI or
  /// letterboxed provider canvas. Multiple selections are OR-ed together.
  Future<Uint8List> apply(Uint8List original, Uint8List result, List<ImageStudioSelection> regions) async {
    final coverage = coverageFor(width, height, regions);
    final source = await _decode(original);
    try {
      if (source.width != width || source.height != height) {
        throw const FormatException('Source dimensions changed.');
      }
      final output = await _decode(result);
      try {
        if (output.width != canvasSide || output.height != canvasSide) {
          throw const FormatException('Provider geometry does not match the reference.');
        }
        final aligned = await _render(output, _placement, _full(source), width, height);
        try {
          final blended = ImageStudioEditMask.composite(
            original: await _bytes(source, ui.ImageByteFormat.rawRgba),
            edited: await _bytes(aligned, ui.ImageByteFormat.rawRgba),
            coverage: coverage,
            width: width,
            height: height,
          );
          final buffer = await ui.ImmutableBuffer.fromUint8List(blended);
          try {
            final descriptor = ui.ImageDescriptor.raw(buffer, width: width,
                height: height, pixelFormat: ui.PixelFormat.rgba8888);
            try {
              final codec = await descriptor.instantiateCodec();
              try {
                final frame = (await codec.getNextFrame()).image;
                try {
                  return await _bytes(frame, ui.ImageByteFormat.png);
                } finally {
                  frame.dispose();
                }
              } finally {
                codec.dispose();
              }
            } finally {
              descriptor.dispose();
            }
          } finally {
            buffer.dispose();
          }
        } finally {
          aligned.dispose();
        }
      } finally {
        output.dispose();
      }
    } finally {
      source.dispose();
    }
  }

  static Uint8List coverageFor(int width, int height, List<ImageStudioSelection> regions) {
    if (width < 1 || height < 1 || width > 4096 || height > 4096 ||
        width * height > ImageStudioRaster.maxPixels ||
        regions.isEmpty || regions.length > maxRegions) {
      throw const FormatException('No valid local edit region.');
    }
    final mask = Uint8List(width * height);
    bool selected = false;
    for (final selection in regions) {
      final region = selection.bounds;
      if (!region.isFinite || region.isEmpty || region.left < 0 || region.top < 0 ||
          region.right > 1 || region.bottom > 1) {
        throw const FormatException('Region outside the source photo.');
      }
      // Test pixel centers so a shared edge doesn't pick up adjacent pixels.
      final left = (region.left * width - 0.5).ceil();
      final right = (region.right * width - 0.5).ceil();
      final top = (region.top * height - 0.5).ceil();
      final bottom = (region.bottom * height - 0.5).ceil();
      if (left >= right || top >= bottom) continue;
      for (var y = top; y < bottom; y++) {
        if (!selection.oval) {
          mask.fillRange(y * width + left, y * width + right, 255);
          selected = true;
          continue;
        }
        final dy = ((y + 0.5) / height - region.center.dy) / (region.height / 2);
        final rx = region.width * math.sqrt(math.max(0.0, 1 - dy * dy)) / 2;
        final rowLeft = math.max(left, ((region.center.dx - rx) * width - 0.5).ceil());
        final rowRight = math.min(right, ((region.center.dx + rx) * width - 0.5).ceil());
        if (rowLeft < rowRight) {
          mask.fillRange(y * width + rowLeft, y * width + rowRight, 255);
          selected = true;
        }
      }
    }
    if (!selected) throw const FormatException('Selected region is smaller than one pixel.');
    return mask;
  }

  static ui.Rect _full(ui.Image image) =>
      ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());

  static Future<ui.Image> _render(ui.Image source, ui.Rect from, ui.Rect to,
      int width, int height, {bool fill = false}) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    if (fill) canvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
    canvas.drawImageRect(source, from, to, ui.Paint()..filterQuality = ui.FilterQuality.low);
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  static Future<ui.Image> _decode(Uint8List bytes) async {
    if (bytes.length > ImageStudioEngine.maxImageBytes) {
      throw const FormatException('Image input exceeds budget.');
    }
    ImageStudioEngine.extension(bytes);
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final image = (await codec.getNextFrame()).image;
      if (image.width > 4096 || image.height > 4096 ||
          image.width * image.height > ImageStudioRaster.maxPixels) {
        image.dispose();
        throw const FormatException('Photo too large for local editing.');
      }
      return image;
    } finally {
      codec.dispose();
    }
  }

  static Future<Uint8List> _bytes(ui.Image image, ui.ImageByteFormat format) async {
    final bytes = await image.toByteData(format: format);
    if (bytes == null) throw const FormatException('Could not read photo pixels.');
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  }
}
