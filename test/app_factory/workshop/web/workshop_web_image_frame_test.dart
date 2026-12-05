import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_frame.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Uint8List> _solidPng(int width, int height, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const red = ui.Color(0xffff0000);
  const blue = ui.Color(0xff0000ff);

  test('selected zones edit pixels without changing the rest of the photo',
      () async {
    final png = await WorkshopWebImageFrame.render(
      source: await _solidPng(80, 40, red),
      result: await _solidPng(160, 80, blue),
      areas: const [
        ui.Rect.fromLTRB(.1, .2, .4, .8),
        ui.Rect.fromLTRB(.6, .2, .9, .8),
      ],
    );
    final codec = await ui.instantiateImageCodec(png);
    final image = (await codec.getNextFrame()).image;
    try {
      expect((image.width, image.height), (80, 40));
      final pixels = (await image.toByteData())!.buffer.asUint8List();
      Iterable<int> at(int x, int y) => pixels.skip((y * 80 + x) * 4).take(4);
      expect(at(20, 20), [0, 0, 255, 255]);
      expect(at(60, 20), [0, 0, 255, 255]);
      expect(at(40, 20), [255, 0, 0, 255]);
      expect(at(0, 0), [255, 0, 0, 255]);
    } finally {
      image.dispose();
      codec.dispose();
    }
  });

  test('rejects a square generation for a landscape photograph', () async {
    await expectLater(
      WorkshopWebImageFrame.render(
        source: await _solidPng(80, 40, red),
        result: await _solidPng(80, 80, blue),
        areas: const [],
      ),
      throwsA(isA<ImageFrameMismatch>()),
    );
  });
}
