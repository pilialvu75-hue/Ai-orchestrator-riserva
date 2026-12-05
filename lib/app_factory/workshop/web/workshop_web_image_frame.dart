import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_raster.dart';

class WorkshopWebImageFrame {
  static Future<ui.Image> _decode(Uint8List bytes) async {
    if (bytes.length > ImageStudioEngine.maxImageBytes) {
      throw const FormatException('Image exceeds memory budget');
    }
    ImageStudioEngine.extension(bytes);
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final image = (await codec.getNextFrame()).image;
      if (image.width * image.height > ImageStudioRaster.maxPixels) {
        image.dispose();
        throw const FormatException('Image dimensions exceed memory budget');
      }
      return image;
    } finally {
      codec.dispose();
    }
  }

  static Future<double> aspectRatio(Uint8List bytes) async {
    final image = await _decode(bytes);
    try {
      return image.width / image.height;
    } finally {
      image.dispose();
    }
  }

  /// Areas use coordinates from zero to one relative to the source photograph.
  static Future<Uint8List> render({
    required Uint8List source,
    required Uint8List result,
    required List<ui.Rect> areas,
  }) async {
    final original = await _decode(source);
    ui.Image? edited;
    ui.Image? output;
    try {
      edited = await _decode(result);
      final sourceRatio = original.width / original.height;
      final resultRatio = edited.width / edited.height;
      if ((resultRatio / sourceRatio - 1).abs() > 0.035) {
        throw const ImageFrameMismatch();
      }
      final scale = areas.isEmpty
          ? math.min(
              edited.width / original.width, edited.height / original.height)
          : 1.0;
      final width = math.max(1, (original.width * scale).round());
      final height = math.max(1, (original.height * scale).round());
      final target =
          ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
      final resultRect = ui.Rect.fromLTWH(
          0, 0, edited.width.toDouble(), edited.height.toDouble());
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      if (areas.isNotEmpty) {
        canvas.drawImage(original, ui.Offset.zero, ui.Paint());
        final mask = ui.Path();
        for (final area in areas) {
          final rect = ui.Rect.fromLTRB(area.left * width, area.top * height,
              area.right * width, area.bottom * height);
          mask.addRRect(ui.RRect.fromRectAndRadius(
              rect, ui.Radius.circular(rect.shortestSide * 0.15)));
        }
        canvas.clipPath(mask);
      }
      canvas.drawImageRect(edited, resultRect, target,
          ui.Paint()..filterQuality = ui.FilterQuality.high);
      final picture = recorder.endRecording();
      try {
        output = await picture.toImage(width, height);
        final png = await output.toByteData(format: ui.ImageByteFormat.png);
        if (png == null ||
            png.lengthInBytes > ImageStudioEngine.maxImageBytes) {
          throw const FormatException('Image export exceeds memory budget');
        }
        return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
      } finally {
        picture.dispose();
      }
    } finally {
      output?.dispose();
      edited?.dispose();
      original.dispose();
    }
  }
}

class ImageFrameMismatch implements Exception {
  const ImageFrameMismatch();
}
