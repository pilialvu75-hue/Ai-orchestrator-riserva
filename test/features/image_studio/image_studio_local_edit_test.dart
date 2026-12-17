import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_orchestrator/features/image_studio/image_studio_local_edit.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Uint8List> _paint(int width, int height, void Function(ui.Canvas) draw) async {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<Uint8List> _raw(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  try {
    final b = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return b.buffer.asUint8List(b.offsetInBytes, b.lengthInBytes);
  } finally {
    image.dispose();
    codec.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('two disjoint regions do not include pixels between them', () {
    expect(ImageStudioLocalEdit.coverageFor(4, 2, const [
      ImageStudioSelection(ui.Rect.fromLTRB(0, 0, 0.25, 0.5)),
      ImageStudioSelection(ui.Rect.fromLTRB(0.75, 0.5, 1, 1)),
    ]), [255, 0, 0, 0, 0, 0, 0, 255]);
    expect(() => ImageStudioLocalEdit.coverageFor(4, 2, const []), throwsFormatException);
    expect(() => ImageStudioLocalEdit.coverageFor(4, 2, const [
      ImageStudioSelection(ui.Rect.fromLTRB(-0.1, 0, 0.5, 1)),
    ]), throwsFormatException);
  });

  test('an oval preserves the corners of its containing rectangle', () {
    expect(ImageStudioLocalEdit.coverageFor(4, 4, const [
      ImageStudioSelection(ui.Rect.fromLTRB(0, 0, 1, 1), oval: true),
    ]), [0,255,255,0, 255,255,255,255, 255,255,255,255, 0,255,255,0]);
  });

  test('letterboxed cloud output cannot change other source pixels', () async {
    const w = 12, h = 6, side = ImageStudioLocalEdit.canvasSide;
    final original = await _paint(w, h, (c) {
      c.drawColor(const ui.Color(0xff59733d), ui.BlendMode.src);
      c.drawRect(const ui.Rect.fromLTRB(0, 0, 6, 6),
          ui.Paint()..color = const ui.Color(0xffa05030));
    });
    final edit = await ImageStudioLocalEdit.prepare(original);
    expect(edit.width, w);
    expect(edit.height, h);
    expect((await _raw(edit.reference)).length, side * side * 4);
    final output = await _paint(side, side, (c) {
      c.drawColor(const ui.Color(0xfff00000), ui.BlendMode.src);
      c.drawRect(ui.Rect.fromLTRB(0, side / 4, side.toDouble(), side * 0.75),
          ui.Paint()..color = const ui.Color(0xff1133dd));
    });
    const regions = [
      ImageStudioSelection(ui.Rect.fromLTRB(0, 0, 0.25, 0.5)),
      ImageStudioSelection(ui.Rect.fromLTRB(0.75, 0.5, 1, 1)),
    ];
    final after = await _raw(await edit.apply(original, output, regions));
    final before = await _raw(original);
    final mask = ImageStudioLocalEdit.coverageFor(w, h, regions);
    expect(after.length, before.length);
    for (var i = 0; i < mask.length; i++) {
      final j = i * 4;
      expect(after.sublist(j, j + 4), mask[i] == 0 ? before.sublist(j, j + 4) : [17, 51, 221, 255]);
    }
    await expectLater(edit.apply(original, original, regions), throwsFormatException);
  });
}
