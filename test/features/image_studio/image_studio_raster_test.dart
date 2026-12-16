import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_raster.dart';

Future<Uint8List> fixture({int scale = 1}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final side = scale.toDouble();
  canvas.drawRect(ui.Rect.fromLTWH(0, 0, side, side),
      ui.Paint()..color = const ui.Color(0xffff0000));
  canvas.drawRect(ui.Rect.fromLTWH(side, 0, side, side),
      ui.Paint()..color = const ui.Color(0xff0000ff));
  final picture = recorder.endRecording();
  final image = await picture.toImage(scale * 2, scale);
  try {
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<(int, int, Uint8List)> decode(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  try {
    final pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return (image.width, image.height,
        pixels.buffer.asUint8List(pixels.offsetInBytes, pixels.lengthInBytes));
  } finally {
    image.dispose();
    codec.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PhotoCraft transfer functions round trip normalized channels', () {
    for (final value in [0.0, 0.02, 0.1, 0.5, 1.0]) {
      expect(ImageStudioRaster.linearToSrgb(
          ImageStudioRaster.srgbToLinear(value)), closeTo(value, 1e-8));
    }
  });

  test('exposure changes RGB but preserves alpha and original pixels', () {
    final source = Uint8List.fromList([80, 60, 40, 128, 0, 0, 0, 0]);
    final result = ImageStudioRaster.exposurePixels(source, 0.5);
    expect(result[0], greaterThan(source[0]));
    expect(result[0], lessThanOrEqualTo(128));
    expect(result[3], 128);
    expect(result.sublist(4), [0, 0, 0, 0]);
    expect(source, [80, 60, 40, 128, 0, 0, 0, 0]);
  });

  test('raster mirror reverses actual pixel positions', () async {
    final source = await fixture();
    final result = await ImageStudioRaster.apply(source, ImageStudioRasterOperation.mirror);
    final decoded = await decode(result);
    expect((decoded.$1, decoded.$2), (2, 1));
    expect(decoded.$3, [0, 0, 255, 255, 255, 0, 0, 255]);
    expect((await decode(source)).$3, [255, 0, 0, 255, 0, 0, 255, 255]);
  });

  test('resize produces a PNG reference within the Workers AI size limit',
      () async {
    final result = await ImageStudioRaster.apply(
      await fixture(scale: 512), ImageStudioRasterOperation.resize, maxSide: 511);
    final decoded = await decode(result);
    expect((decoded.$1, decoded.$2), (511, 256));
    expect(decoded.$3.sublist(0, 4), [255, 0, 0, 255]);
    expect(decoded.$3.sublist((511 - 1) * 4, 511 * 4), [0, 0, 255, 255]);
  });

  test('rotation swaps dimensions and retains pixels', () async {
    final result = await ImageStudioRaster.apply(
        await fixture(), ImageStudioRasterOperation.rotateRight);
    final decoded = await decode(result);
    expect((decoded.$1, decoded.$2), (1, 2));
    expect(decoded.$3, [255, 0, 0, 255, 0, 0, 255, 255]);
  });

  test('upscales a small FLUX reference without changing its proportions', () async {
    final source = await fixture(scale: 40);
    final ordinary = await ImageStudioRaster.apply(
        source, ImageStudioRasterOperation.resize, maxSide: 511);
    final reference = await ImageStudioRaster.apply(
        source, ImageStudioRasterOperation.resize,
        minLongSide: 496, maxSide: 511);
    final (originalWidth, originalHeight, _) = await decode(ordinary);
    final (width, height, _) = await decode(reference);
    expect((originalWidth, originalHeight), (80, 40));
    expect((width, height), (496, 248));
  });

  test('rejects invalid exposure and image data', () async {
    expect(() => ImageStudioRaster.exposurePixels(Uint8List(4), double.nan),
        throwsFormatException);
    await expectLater(ImageStudioRaster.apply(Uint8List(10),
        ImageStudioRasterOperation.mirror), throwsFormatException);
  });
}
