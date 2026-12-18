import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';

enum ImageStudioRasterOperation { rotateRight, rotateLeft, mirror, resize, brighten, darken }

/// Local raster operations through Flutter's native image codecs and canvas.
/// The sRGB transfer functions are adapted from PhotoCraft crates/color/src/convert.rs,
/// commit c5ca44cd2f13f2098b7895283343472702b03b2a.
/// Copyright (c) 2026 ArtCraft Team and the PhotoCraft contributors.
/// MIT license: docs/licenses/photocraft-MIT.txt.
class ImageStudioRaster {
  static const maxPixels = 16 * 1024 * 1024;
  static bool _licenseRegistered = false;

  static void registerLicense() {
    if (_licenseRegistered) return;
    _licenseRegistered = true;
    LicenseRegistry.addLicense(() async* {
      yield const LicenseEntryWithLineBreaks(
          ['PhotoCraft (adapted sRGB transfer functions)'], _photoCraftLicense);
    });
  }

  static const _photoCraftLicense = '''MIT License

Copyright (c) 2026 ArtCraft Team and the PhotoCraft contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
''';


  static double srgbToLinear(double value) => value <= 0.04045
      ? value / 12.92 : math.pow((value + 0.055) / 1.055, 2.4).toDouble();

  static double linearToSrgb(double value) => value <= 0.0031308
      ? value * 12.92 : 1.055 * math.pow(value, 1 / 2.4).toDouble() - 0.055;

  /// A bounded linear-light exposure adjustment on premultiplied RGBA.
  /// Alpha is unchanged; transparent pixels are never made opaque.
  static Uint8List exposurePixels(Uint8List rgba, double stops) {
    if (!stops.isFinite || stops.abs() > 2 || rgba.length % 4 != 0 ||
        rgba.length > maxPixels * 4) {
      throw const FormatException('Invalid exposure parameters');
    }
    final gain = math.pow(2, stops).toDouble();
    final lut = List<int>.generate(256, (i) =>
        (linearToSrgb((srgbToLinear(i / 255) * gain).clamp(0.0, 1.0).toDouble()) * 255)
            .round().clamp(0, 255).toInt());
    final output = Uint8List.fromList(rgba);
    for (var i = 0; i < output.length; i += 4) {
      final a = output[i + 3];
      if (a == 0) {
        output[i] = output[i + 1] = output[i + 2] = 0;
        continue;
      }
      for (var c = 0; c < 3; c++) {
        final straight = (output[i + c] * 255 / a).round().clamp(0, 255).toInt();
        output[i + c] = (lut[straight] * a / 255).round();
      }
    }
    return output;
  }

  static Future<Uint8List> apply(Uint8List source, ImageStudioRasterOperation operation,
      {int maxSide = 1024, int minLongSide = 1}) async {
    if (source.length > ImageStudioEngine.maxImageBytes || maxSide < 64 ||
        maxSide > 4096 || minLongSide < 1 || minLongSide > maxSide) {
      throw const FormatException('Raster input exceeds budget');
    }
    ImageStudioEngine.extension(source);
    final input = await ui.ImmutableBuffer.fromUint8List(source);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    ui.Image? rendered;
    try {
      if (kIsWeb) {
        // Encoded image descriptors do not expose dimensions on Flutter Web.
        codec = await ui.instantiateImageCodec(source);
        image = (await codec.getNextFrame()).image;
      } else {
        descriptor = await ui.ImageDescriptor.encoded(input);
      }
      final w = image?.width ?? descriptor!.width;
      final h = image?.height ?? descriptor!.height;
      if (w <= 0 || h <= 0 || w * h > maxPixels) {
        throw const FormatException('Raster dimensions exceed memory budget');
      }
      if (image == null) {
        codec = await descriptor!.instantiateCodec();
        image = (await codec.getNextFrame()).image;
      }
      if (operation == ImageStudioRasterOperation.brighten ||
          operation == ImageStudioRasterOperation.darken) {
        final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (raw == null) throw StateError('Unable to decode pixels');
        final data = raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes);
        final stops = operation == ImageStudioRasterOperation.brighten ? 0.5 : -0.5;
        final adjusted = await compute(_exposureWorker, (data, stops));
        final buffer = await ui.ImmutableBuffer.fromUint8List(adjusted);
        ui.ImageDescriptor? rawDescriptor;
        ui.Codec? rawCodec;
        try {
          rawDescriptor = ui.ImageDescriptor.raw(buffer, width: w, height: h,
              pixelFormat: ui.PixelFormat.rgba8888);
          rawCodec = await rawDescriptor.instantiateCodec();
          rendered = (await rawCodec.getNextFrame()).image;
        } finally {
          rawCodec?.dispose();
          rawDescriptor?.dispose();
          buffer.dispose();
        }
      } else {
        final rotate = operation == ImageStudioRasterOperation.rotateRight ||
            operation == ImageStudioRasterOperation.rotateLeft;
        var width = rotate ? h : w;
        var height = rotate ? w : h;
        if (operation == ImageStudioRasterOperation.resize) {
          final longest = math.max(w, h);
          final factor = longest.clamp(minLongSide, maxSide) / longest;
          width = math.max(1, (w * factor).round());
          height = math.max(1, (h * factor).round());
        }
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        // Exact orthogonal transforms must not interpolate adjacent pixels.
        final paint = ui.Paint()
          ..isAntiAlias = false
          ..filterQuality = operation == ImageStudioRasterOperation.resize
              ? ui.FilterQuality.high : ui.FilterQuality.none;
        switch (operation) {
          case ImageStudioRasterOperation.rotateRight:
            canvas.translate(h.toDouble(), 0);
            canvas.rotate(math.pi / 2);
            canvas.drawImage(image, ui.Offset.zero, paint);
            break;
          case ImageStudioRasterOperation.rotateLeft:
            canvas.translate(0, w.toDouble());
            canvas.rotate(-math.pi / 2);
            canvas.drawImage(image, ui.Offset.zero, paint);
            break;
          case ImageStudioRasterOperation.mirror:
            canvas.translate(w.toDouble(), 0);
            canvas.scale(-1, 1);
            canvas.drawImage(image, ui.Offset.zero, paint);
            break;
          case ImageStudioRasterOperation.resize:
            canvas.drawImageRect(image, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
                ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), paint);
            break;
          default:
            throw StateError('Unsupported raster operation');
        }
        final picture = recorder.endRecording();
        try {
          rendered = await picture.toImage(width, height);
        } finally {
          picture.dispose();
        }
      }
      final png = await rendered.toByteData(format: ui.ImageByteFormat.png);
      if (png == null || png.lengthInBytes > ImageStudioEngine.maxImageBytes) {
        throw const FormatException('Raster output exceeds budget');
      }
      return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    } finally {
      rendered?.dispose();
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      input.dispose();
    }
  }
}

Uint8List _exposureWorker((Uint8List, double) job) =>
    ImageStudioRaster.exposurePixels(job.$1, job.$2);
