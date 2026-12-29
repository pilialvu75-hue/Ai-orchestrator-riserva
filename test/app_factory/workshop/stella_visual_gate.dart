import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

// Trusted independent pixel detector used for both control fixtures and
// the actual guarded, applied Stella workspace. Do not copy model code here.
Future<RenderedStellaVisual> captureStellaVisual(
    WidgetTester tester, GlobalKey boundaryKey) async {
  final visual = await tester.runAsync(() async {
    final boundary = boundaryKey.currentContext!.findRenderObject()!
        as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.0);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return RenderedStellaVisual(image.width, image.height, bytes!);
    } finally {
      image.dispose();
    }
  });
  return visual!;
}

/// Capture the already-mounted application from its actual Flutter View.
/// QA only: no widget class name or generated wrapper is required.
Future<RenderedStellaVisual> captureStellaView(WidgetTester tester) async {
  final view = tester.binding.renderViews.singleWhere(
    (candidate) => candidate.flutterView.viewId == tester.view.viewId,
  );
  final layer = view.debugLayer;
  if (layer is! OffsetLayer || view.size.isEmpty) {
    throw StateError('Stella entry point did not paint a capturable Flutter View.');
  }
  final visual = await tester.runAsync(() async {
    final image = await layer.toImage(Offset.zero & view.size, pixelRatio: 1.0);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bytes == null) throw StateError('Rendered Stella image is unavailable.');
      return RenderedStellaVisual(image.width, image.height, bytes);
    } finally {
      image.dispose();
    }
  });
  if (visual == null) throw StateError('Stella capture did not complete.');
  return visual;
}

/// Independent owner acceptance for every rendered state, not just first.
void expectStellaState(RenderedStellaVisual shot, Color expected) {
  expect(shot.width, 320, reason: 'Unexpected view width');
  expect(shot.height, 480, reason: 'Unexpected view height');
  expect(shot.blackCorners, isTrue, reason: 'Black background required');
  expect(shot.fivePointSilhouette, isTrue, reason: 'Not a five-point star');
  expect(shot.approximateWidthRatio, closeTo(0.6, 0.045));
  expect(shot.centerColor.toARGB32(), expected.toARGB32());
}

class RenderedStellaVisual {
  const RenderedStellaVisual(this.width, this.height, this.bytes);
  final int width;
  final int height;
  final ByteData bytes;

  Color get centerColor => _colorAt(width ~/ 2, height ~/ 2);

  bool get blackCorners => <Color>[
    _colorAt(2, 2), _colorAt(width - 3, 2),
    _colorAt(2, height - 3), _colorAt(width - 3, height - 3),
  ].every((color) => color.toARGB32() == Colors.black.toARGB32());

  Color _colorAt(int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height) return Colors.black;
    final offset = (y * width + x) * 4;
    return Color.fromARGB(bytes.getUint8(offset + 3), bytes.getUint8(offset),
        bytes.getUint8(offset + 1), bytes.getUint8(offset + 2));
  }

  bool _foreground(int x, int y) =>
      (_colorAt(x, y).toARGB32() & 0x00ffffff) != 0;

  double get approximateWidthRatio {
    var minX = width;
    var maxX = -1;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (_foreground(x, y)) {
          minX = math.min(minX, x);
          maxX = math.max(maxX, x);
        }
      }
    }
    return maxX < minX ? 0 : (maxX - minX + 1) / width;
  }

  bool get fivePointSilhouette {
    // Observe five separated peaks and five valleys at one radial sample.
    // Rotation is not fixed, but a filled circle cannot pass this pattern.
    final r = approximateWidthRatio * width * 0.4;
    if (r <= 0) return false;
    bool inside(double angle) => _foreground(
        (width / 2 + r * math.cos(angle)).round(),
        (height / 2 + r * math.sin(angle)).round());
    for (var rotation = 0; rotation < 72; rotation++) {
      final start = rotation * math.pi / 180;
      var matches = true;
      for (var index = 0; index < 5; index++) {
        final peak = start + index * 2 * math.pi / 5;
        if (!inside(peak) || inside(peak + math.pi / 5)) {
          matches = false;
          break;
        }
      }
      if (matches) return true;
    }
    return false;
  }
}
