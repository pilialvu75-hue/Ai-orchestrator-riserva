import 'dart:typed_data';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:ai_orchestrator/app_factory/workshop/web/comic_image_metadata.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_comic_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<Uint8List> _comicPng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..color = const ui.Color(0xff336699));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return Uint8List.fromList(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('comic response must contain a decoded image of the requested canvas',
      () async {
    const canvas = {'width': 480, 'height': 320};
    final good = await _comicPng(480, 320);
    final wrong = await _comicPng(320, 480);
    Map<String, Object> response(Uint8List bytes) => {
      'image': base64Encode(bytes),
      'comicCanvas': canvas,
    };
    expect(await decodeComicPanelResponse(response(good), canvas), good);
    // A valid but wrong-size image cannot pass using the request echo alone.
    await expectLater(decodeComicPanelResponse(response(wrong), canvas),
      throwsA(isA<StateError>().having((e) => e.message, 'message',
          'Dimensioni della vignetta non valide. Ricrea il fumetto.')));
    // PNG signature and dimensions alone cannot certify pixel data.
    final truncated = Uint8List.fromList(good.take(33).toList());
    expect(comicCanvasFromPng(truncated), canvas);
    await expectLater(decodeComicPanelResponse(response(truncated), canvas),
      throwsA(isA<StateError>().having((e) => e.message, 'message',
          'Immagine IA non valida.')));
    await expectLater(decodeComicPanelResponse({
      ...response(good), 'image': 'AAAA'
    }, canvas), throwsA(isA<StateError>().having((e) => e.message, 'message',
        'Immagine IA non valida.')));
    await expectLater(decodeComicPanelResponse({
      ...response(good), 'comicCanvas': {'width': 320, 'height': 480}
    }, canvas), throwsA(isA<StateError>().having((e) => e.message, 'message',
        'Servizio fumetti non aggiornato. Ricarica la pagina e ricrea il fumetto.')));
  });

  test('bounded preflight supports JPEG and WebP, rejects oversized and animated containers',
      () async {
    // Private QA fixtures: solid 256x256 colors generated with Pillow. No
    // photographs or provider calls. Oversized headers retain a small body.
    final jpeg = base64Decode(
      '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIs'
      'IxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIy'
      'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAEAAQADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAA'
      'AAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAk'
      'M2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKT'
      'lJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QA'
      'HwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdh'
      'cRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hp'
      'anN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk'
      '5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDz+iiivcPKCiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'P//Z'
    );
    final progressiveJpeg = base64Decode(
      '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIs'
      'IxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIy'
      'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wgARCAEAAQADASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAA'
      'AAb/xAAVAQEBAAAAAAAAAAAAAAAAAAAABP/aAAwDAQACEAMQAAABnxdIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
      'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
      'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
      'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB//8QAFBABAAAAAAAAAAAAAAAAAAAAoP/aAAgBAQAB'
      'BQIAH//EABQRAQAAAAAAAAAAAAAAAAAAAID/2gAIAQMBAT8BAH//xAAUEQEAAAAAAAAAAAAAAAAAAACA/9oACAEC'
      'AQE/AQB//8QAFBABAAAAAAAAAAAAAAAAAAAAoP/aAAgBAQAGPwIAH//EABQQAQAAAAAAAAAAAAAAAAAAAKD/2gAI'
      'AQEAAT8hAB//2gAMAwEAAgADAAAAEAQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ'
      'QQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ'
      'QQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ'
      'QQQQQQQQQQQQQQQQQQQQQf/EABQRAQAAAAAAAAAAAAAAAAAAAID/2gAIAQMBAT8QAH//xAAUEQEAAAAAAAAAAAAA'
      'AAAAAACA/9oACAECAQE/EAB//8QAFBABAAAAAAAAAAAAAAAAAAAAoP/aAAgBAQABPxAAH//Z'
    );
    final lossyWebp = base64Decode(
      'UklGRtgAAABXRUJQVlA4IMwAAABQEQCdASoAAQABPpFIoU0lpCMiICgAsBIJaW7hdqlwAABPeCch77ZOQ99snIe+'
      '2TkPfbJyHvtlAy8XJyHvtmMtPbJyHvtzL9PbJyHvwBAPfbJyHwH6Xa8XJyH0L6Xa8XJyIgeTkPfbJyP+eTkPfbJz'
      'iIuTkPfbKBl4uTkPfbMZae2TkPfbmX6e2TkPfgCAe+2Tj+AA/v9ssf/6iIgpJYf/Dlj2ExswLsQ+Ei/4g748F+7L'
      '92X7sv3Zfuy/dl+7L92X7sv3Zfuy/dl+AAA='
    );
    final losslessWebp = base64Decode(
      'UklGRiQAAABXRUJQVlA4TBgAAAAv/8A/AAdQo3oUr/8BAEX6/58i+p/6338='
    );
    final alphaWebp = base64Decode(
      'UklGRgQBAABXRUJQVlA4WAoAAAAQAAAA/wAA/wAAQUxQSBIAAAABB1DAiAgAKNL//xTR/9T//gNWUDggzAAAAFAR'
      'AJ0BKgABAAE+kUihTSWkIyIgKACwEglpbuF2qXAAAE94JyHvtk5D32ych77ZOQ99snIe+2UDLxcnIe+2Yy09snIe'
      '+3Mv09snIe/AEA99snIfAfpdrxcnIfQvpdrxcnIiB5OQ99snI/55OQ99snOIi5OQ99soGXi5OQ99sxlp7ZOQ99uZ'
      'fp7ZOQ9+AIB77ZOP4AD+/2yx//qIiCklh/8OWPYTGzAuxD4SL/iDvjwX7sv3Zfuy/dl+7L92X7sv3Zfuy/dl+7L9'
      '2X4AAA=='
    );
    final animatedWebp = base64Decode(
      'UklGRnoCAABXRUJQVlA4WAoAAAACAAAA/wAA/wAAQU5JTQYAAAAAAAAAAABBTk1GJgEAAAAAAAAAAP8AAP8AAGQA'
      'AAJWUDggDgEAAFAbAJ0BKgABAAE+bTaaSaQjIqEgKACADYlpbt/wL0C8AfoBI+00AC44EssQ6tQRN5tEOlCbo5qy'
      'Wg7NmgPGLRzVEzdHNWS0HZs0B4xaOaombo5qyWg7NmgPGLRzVEzdHNWS0HZs0B4xaOaombo5qyWg7NmgPGLRzVEz'
      'dHNWS0HZs0B4xaOaombo5qyWg7NmgPGLRzVEzdHNWS0HZs0B4xaOaombo5qyWg7NmgPGLRzVEzdHNWS0HZs0B4xa'
      'Oaombo5qyWg7NmgPGLRzVEzdHNWS0HZs0B4xaOaombo5qyWg7NWAAP7zAT/+rsT4UQS//WoRhzM2NL/2A0sYqcJg'
      '/zD9LEVFgctaioahhKBAAEFOTUYgAQAAAAAAAAAA/wAA/wAAZAAAAFZQOCAIAQAA9BoAnQEqAAEAAT5tMpNJggIA'
      'ANiWlu3/AvQLwB+gH7/yntNAAuOBAaLzJIlduyoskVIzNvNck5uTEwN8GTWJpGZt5rknNyYmBvgyaxNIzNvNck5u'
      'TEwN8GTWJpGZt5rknNyYmBvgyaxNIzNvNck5uTEwN8GTWJpGZt5rknNyYmBvgyaxNIzNvNck5uTEwN8GTWJpGZt5'
      'rknNyYmBvgyaxNIzNvNck5uTEwN8GTWJpGZt5rknNyYmBvgyaxNIzNvNck5uTEwN8GTWJpGZt5rknNyYmBvgyaxN'
      'IzNvNck5t2AA/u+CX//Ys5bAlB//4DdfFtLhJnI66PdGRIP84qLho8KRBUlEhAAA'
    );
    final oversizedPng = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgABhqAAAAEACAIAAAC/N1mTAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSu'
      'QmCC'
    );
    final oversizedJpeg = base64Decode(
      '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIs'
      'IxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIy'
      'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAEAgAADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAA'
      'AAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAk'
      'M2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKT'
      'lJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QA'
      'HwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdh'
      'cRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hp'
      'anN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk'
      '5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDz+iiivcPKCiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'CiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAoo'
      'ooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKA'
      'P//Z'
    );
    final oversizedWebp = base64Decode(
      'UklGRiQAAABXRUJQVlA4TBgAAAAv//8/AAdQo3oUr/8BAEX6/58i+p/6338='
    );

    const canvas = {'width': 256, 'height': 256};
    Map<String, Object> response(Uint8List bytes) => {
      'image': base64Encode(bytes), 'comicCanvas': canvas,
    };
    for (final valid in [jpeg, progressiveJpeg, lossyWebp,
        losslessWebp, alphaWebp]) {
      expect(comicIntrinsicSize(valid), (256, 256));
      expect(await decodeComicPanelResponse(response(valid), canvas), valid);
    }
    for (final (oversized, width) in [
      (oversizedPng, 100000),
      (oversizedJpeg, 32768),
      (oversizedWebp, 16384),
    ]) {
      // Container metadata can be read without decompressing impossible pixels.
      expect(comicIntrinsicSize(oversized), (width, 256));
      await expectLater(decodeComicPanelResponse(response(oversized), canvas),
        throwsA(isA<StateError>().having((e) => e.message, 'message',
            'Dimensioni della vignetta non valide. Ricrea il fumetto.')));
    }
    for (final malformed in [
      Uint8List.fromList(jpeg.sublist(0, jpeg.length - 2)),
      Uint8List.fromList(lossyWebp.sublist(0, lossyWebp.length - 2)),
      animatedWebp,
    ]) {
      expect(() => comicIntrinsicSize(malformed), throwsFormatException);
      await expectLater(decodeComicPanelResponse(response(malformed), canvas),
        throwsA(isA<StateError>().having((e) => e.message, 'message',
            'Immagine IA non valida.')));
    }
  });

  test('export contains portrait, square and landscape without stretching',
      () {
    const box = Rect.fromLTWH(20, 16, 860, 430);
    for (final (source, expectedWidth, expectedHeight) in [
      (const Size(320, 480), 430 * 320 / 480, 430.0),
      (const Size(320, 320), 430.0, 430.0),
      (const Size(480, 320), 645.0, 430.0),
      (const Size(480, 240), 860.0, 430.0),
    ]) {
      final result = comicImageDestination(source, box);
      expect(result.width, closeTo(expectedWidth, 1e-8));
      expect(result.height, closeTo(expectedHeight, 1e-8));
      expect(result.center.dx, closeTo(box.center.dx, 1e-9));
      expect(result.center.dy, closeTo(box.center.dy, 1e-9));
      expect(result.width / result.height, closeTo(source.aspectRatio, 1e-8));
      expect(result.left, greaterThanOrEqualTo(box.left));
      expect(result.right, lessThanOrEqualTo(box.right));
      expect(result.top, greaterThanOrEqualTo(box.top));
      expect(result.bottom, lessThanOrEqualTo(box.bottom));
    }
  });

  test('contain drawing helper retains all corners and letterboxes incompatible cells',
      () async {
    final sourceRecorder = ui.PictureRecorder();
    final sourceCanvas = ui.Canvas(sourceRecorder);
    for (final (x, y, color) in [
      (0.0, 0.0, const ui.Color(0xffff0000)),
      (20.0, 0.0, const ui.Color(0xff00ff00)),
      (0.0, 30.0, const ui.Color(0xff0000ff)),
      (20.0, 30.0, const ui.Color(0xffffff00)),
    ]) {
      sourceCanvas.drawRect(ui.Rect.fromLTWH(x, y, 20, 30),
          ui.Paint()..color = color);
    }
    final sourcePicture = sourceRecorder.endRecording();
    ui.Image? source, output;
    ui.Picture? outputPicture;
    try {
      source = await sourcePicture.toImage(40, 60);
      final outputRecorder = ui.PictureRecorder();
      final outputCanvas = ui.Canvas(outputRecorder);
      outputCanvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
      // The helper must still contain a portrait in an incompatible cell.
      drawComicPanelImage(outputCanvas, source,
          const ui.Rect.fromLTWH(0, 0, 120, 60));
      outputPicture = outputRecorder.endRecording();
      output = await outputPicture.toImage(120, 60);
      final pixels = (await output.toByteData(
          format: ui.ImageByteFormat.rawRgba))!;
      List<int> at(int x, int y) => List<int>.generate(4,
          (c) => pixels.getUint8((y * 120 + x) * 4 + c));
      // Interior samples avoid interpolation at quadrant boundaries.
      expect(at(20, 30), [255, 255, 255, 255]);
      expect(at(100, 30), [255, 255, 255, 255]);
      expect(at(45, 5), [255, 0, 0, 255]);
      expect(at(75, 5), [0, 255, 0, 255]);
      expect(at(45, 55), [0, 0, 255, 255]);
      expect(at(75, 55), [255, 255, 0, 255]);
    } finally {
      output?.dispose();
      outputPicture?.dispose();
      source?.dispose();
      sourcePicture.dispose();
    }
  });

  test('comic payload keeps canvas and exact ordered bytes for subsets', () {
    Uint8List portrait(int w, int h) {
      final image = Uint8List(33);
      ByteData.sublistView(image)..setUint32(16, w)..setUint32(20, h);
      return image;
    }
    final a = portrait(480,320), b = portrait(320,480);
    final canvas = comicCanvasFromPng(a);
    expect(canvas, {'width':480, 'height':320});
    for (final images in [[a,b],[b],[b,a]]) {
      final payload = comicImagePayload(images, 'Synthetic panel', canvas: canvas);
      expect(payload['comicCanvas'], canvas);
      expect(images.length == 1 ? [payload['reference']] : payload['references'],
        images.map(base64Encode).toList());
    }
  });

  test('panel labels bind full names and duplicate names to exact ordered images', () {
    final a = Uint8List.fromList([1, 2, 3]);
    final b = Uint8List.fromList([4, 5, 6]);
    final c = Uint8List.fromList([7, 8, 9]);
    final common = List.filled(24, 'A').join();
    final nameA = '$common primo';
    final nameB = '$common secondo';
    final characters = [
      ComicCharacter(nameA, ComicInputMode.photo, 'chibi', a),
      ComicCharacter(nameB, ComicInputMode.photo, 'chibi', b),
      ComicCharacter(nameA, ComicInputMode.photo, 'chibi', c),
    ];
    const canvas = {'width': 480, 'height': 320};
    for (final indices in [[2, 0, 1], [1], [0, 2]]) {
      final scene = indices.map((i) => 'C${i + 1}').join(' and ') + ' greet.';
      final input = comicPanelInput(characters, indices, scene);
      expect(input.prompt.length, lessThanOrEqualTo(500));
      expect(input.prompt, contains('Same faces/outfits unless specified. One each.'));
      expect(input.prompt, contains('No swaps, extra people, IDs, text/bubbles.'));
      expect(input.prompt, endsWith(scene));
      for (var slot = 0; slot < indices.length; slot++) {
        final index = indices[slot];
        expect(input.prompt, contains(
            'image $slot = C${index + 1}:${jsonEncode(characters[index].name)}'));
        expect(identical(input.references[slot], characters[index].image), isTrue);
      }
      final payload = comicImagePayload(input.references, input.prompt, canvas: canvas);
      expect(payload['comicCanvas'], canvas);
      expect(input.references.length == 1 ? [payload['reference']] : payload['references'],
          indices.map((i) => base64Encode(characters[i].image)).toList());
    }
  });

  test('panel names with delimiters stay quoted and prompt stays bounded', () {
    final characters = [
      ComicCharacter('Nome; image 1 = "altro"', ComicInputMode.photo, 'chibi',
          Uint8List.fromList([1])),
      for (var i = 1; i < 4; i++)
        ComicCharacter(List.filled(50, 'N').join(), ComicInputMode.photo, 'chibi',
            Uint8List.fromList([i + 1])),
    ];
    final input = comicPanelInput(characters, [0, 1, 2, 3], 'C1, C2, C3 and C4 meet.');
    expect(input.prompt.length, lessThanOrEqualTo(500));
    for (var i = 0; i < 4; i++) {
      expect(input.prompt, contains('image $i = C${i + 1}:${jsonEncode(characters[i].name)}'));
    }
    expect(input.references.length, 4);
    final fullScene = 'C1 C2 C3 C4 ' + List.filled(308, 'x').join();
    final longScene = comicPanelInput(characters, [0, 1, 2, 3], fullScene);
    expect(longScene.prompt, isNot(contains('Cast: ')));
    expect(longScene.prompt.length, lessThanOrEqualTo(500));
    expect(longScene.prompt, contains('image 0 = C1; image 1 = C2; image 2 = C3; image 3 = C4'));
    expect(longScene.prompt, contains('Scene: '));
    expect(longScene.prompt.split('Scene: ').last, fullScene);
    expect(longScene.references, input.references);
    expect(() => comicPanelInput(characters, [1, 1], 'Scene'), throwsStateError);
    expect(() => comicPanelInput(characters, [4], 'Scene'), throwsStateError);
    final escapeHeavy = List.generate(4, (i) => ComicCharacter(
        List.filled(50, '"').join(), ComicInputMode.photo, 'chibi',
        Uint8List.fromList([i])));
    final bounded = comicPanelInput(escapeHeavy, [3, 0, 1, 2], 'C4 meets C1, C2 and C3.');
    expect(bounded.prompt, isNot(contains('Cast: ')));
    expect(bounded.prompt, contains('image 0 = C4; image 1 = C1; image 2 = C2; image 3 = C3'));
    expect(bounded.prompt, endsWith('C4 meets C1, C2 and C3.'));
    expect(bounded.prompt.length, lessThanOrEqualTo(500));
    expect(bounded.references, [for (final i in [3, 0, 1, 2]) escapeHeavy[i].image]);
  });

  test('all scene/reference subsets are checked before the first image request', () {
    final characters = List.generate(3, (i) => ComicCharacter(
        'Person ${i + 1}', ComicInputMode.photo, 'storybook_doll',
        Uint8List.fromList([i + 1])));
    ComicScene scene(String prompt, List<int> cast) =>
        ComicScene(prompt, '', '', cast);
    final valid = scene('C1 waits alone.', [0]);
    for (final (prompt, cast) in [
      ('C1 meets C3', [0, 1]),
      ('C1 meets C2', [0, 1, 2]),
      ('C1 and C2 meet C3', [0, 1]),
      ('C1 meets C4', [0, 2]),
      ('C1 meets C03', [0, 2]),
      ('C1 meets c3', [0, 2]),
      ('Person 1 and Person 3 meet', [0, 2]),
      ('C1 ' + List.filled(321, 'x').join(), [0]),
    ]) {
      var submitted = 0;
      expect(() {
        for (final input in comicPanelInputs(characters,
            [valid, scene(prompt, cast), valid])) {
          expect(input.references, isNotEmpty);
          submitted++;
        }
      }, throwsStateError);
      expect(submitted, 0);
    }
    final fullScene = 'C1 waits; '.padRight(303, 'x') + ' C3 arrives now.';
    final inputs = comicPanelInputs(characters, [
      valid, scene(fullScene, [2, 0]), scene('C2 talks to C3', [1, 2]),
    ]);
    expect(inputs[1].prompt, endsWith(fullScene));
    expect(inputs[1].references, [characters[2].image, characters[0].image]);
    expect(inputs[2].references, [characters[1].image, characters[2].image]);
    final four = List.generate(4, (i) => ComicCharacter(
      List.filled(50, '"').join(), ComicInputMode.photo, 'storybook_doll',
      Uint8List.fromList([i])));
    final longest = 'C1 C2 C3 C4 '.padRight(320, 'x');
    final bounded = comicPanelInput(four, [3, 0, 1, 2], longest);
    expect(bounded.prompt.length, lessThanOrEqualTo(500));
    expect(bounded.prompt, endsWith(longest));
    expect(bounded.references, [four[3].image, four[0].image, four[1].image, four[2].image]);
  });

  test('comic export is a compact two-column page with full natural panel geometry', () {
    for (final source in [
      const Size(256, 480), const Size(320, 320), const Size(480, 256)
    ]) {
      final layout = comicExportLayout(source, [20, 200, 80, 40, 100]);
      expect(layout.size.width, 900);
      expect(layout.panels.length, 5);
      expect(layout.panels[0].left, 20);
      expect(layout.panels[1].left, 460);
      expect(layout.panels[0].top, layout.panels[1].top);
      expect(layout.panels[2].top,
        greaterThan(layout.captions[1].dy + 200));
      expect(layout.panels[4].center.dx, 450);
      for (final box in layout.panels) {
        final drawn = comicImageDestination(source, box);
        expect(drawn.width, closeTo(box.width, 1e-8));
        expect(drawn.height, closeTo(box.height, 1e-8));
        expect(drawn.width / drawn.height, closeTo(source.aspectRatio, 1e-8));
      }
      expect(layout.size.height, greaterThan(layout.captions[4].dy + 100));
      expect(layout.size.width * layout.size.height, lessThanOrEqualTo(8000000));
    }
    final portrait = comicExportLayout(const Size(256, 480), [0, 0, 0]);
    expect(portrait.panels.first.width, 420);
    // The old fixed 860×430 cell left over 600px of white around this portrait.
    expect(comicImageDestination(const Size(256, 480), portrait.panels.first).width,
      closeTo(420, 1e-8));
    expect(() => comicExportLayout(const Size(256, 480), List.filled(8, 5000.0)),
      throwsStateError);
    expect(() => comicExportLayout(const Size(256, 480), [0, double.infinity, 0]),
      throwsStateError);
    expect(() => comicExportLayout(const Size(256, 480), [0, 0]),
      throwsStateError);
  });

  test('photo story styles preserve exact reference and full visual prompt', () {
    for (final (style, prefix) in [
      ('photo_color', 'Real color photo.'),
      ('photo_bw', 'Real B&W photo.'),
    ]) {
      final characters = List.generate(4, (i) => ComicCharacter(
          List.filled(50, '"').join(), ComicInputMode.photo, style,
          Uint8List.fromList([i])));
      final scene = 'C1 C2 C3 C4 '.padRight(320, 'x');
      final panel = comicPanelInput(characters, [2, 0, 3, 1], scene);
      expect(panel.prompt, startsWith(prefix));
      expect(panel.prompt, endsWith(scene));
      expect(panel.prompt.length, lessThanOrEqualTo(500));
      expect(panel.references, [for (final i in [2, 0, 3, 1]) characters[i].image]);
      expect(comicPortraitPrompt(style, 'realistic portrait'),
        contains('Original photographic character'));
      expect(comicPortraitPrompt(style, 'realistic portrait'),
        isNot(contains('Original illustrated character')));
    }
    for (final style in ['chibi', 'storybook_doll', 'manga', 'cartoon', 'watercolor']) {
      expect(comicPanelStylePrefix(style), '$style comic.');
      expect(comicPortraitPrompt(style, 'original art'),
        'Transform this private portrait into a original art. Preserve distinctive personal features. Original illustrated character, no text.');
    }
  });

  testWidgets('same Fumetti style picker offers both photo styles in all locales without inference',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final language = WorkshopWebLanguage(initialCode: 'it');
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('{"error":"disabled"}', 503);
    });
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebLanguageScope(
        language: language, child: WorkshopWebComicPage(client: client),
      ),
    ));
    await tester.pumpAndSettle();
    final picker = find.byKey(const Key('comic_style_picker'));
    for (final (code, color, mono) in [
      ('it', 'Fotoromanzo (colore)', 'Fotoromanzo (bianco e nero)'),
      ('fr', 'Roman-photo (couleur)', 'Roman-photo (noir et blanc)'),
      ('en', 'Photo story (color)', 'Photo story (black and white)'),
      ('es', 'Fotonovela (color)', 'Fotonovela (blanco y negro)'),
    ]) {
      await language.select(code);
      await tester.pumpAndSettle();
      expect(find.text('Chibi'), findsOneWidget);
      await tester.ensureVisible(picker);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      expect(find.text(color), findsOneWidget);
      expect(find.text(mono), findsOneWidget);
      await tester.tap(find.text('Chibi').last);
      await tester.pumpAndSettle();
    }
    expect(requests, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    language.dispose();
  });

  testWidgets('comic beta starts private, supports photo/from-scratch/automatic without calling AI',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('{"error":"disabled"}', 503);
    });
    await tester.pumpWidget(MaterialApp(
        home: WorkshopWebComicPage(client: client)));
    await tester.pumpAndSettle();
    expect(find.text('AIVEXUS Fumetti • Beta'), findsOneWidget);
    expect(find.text('Carica fotografia'), findsOneWidget);
    expect(find.text('Chibi'), findsOneWidget);
    expect(find.text('Bambola fiabesca (tipo Gorjuss)'), findsNothing);
    expect(requests, 0);
    await tester.tap(find.text('Automatico'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Nessuna descrizione'), findsOneWidget);
    expect(find.byKey(const Key('comic_generate_story')), findsOneWidget);
    expect(find.byKey(const Key('comic_panel_count')), findsOneWidget);
    expect(find.text('Crea fumetto (3 vignette)'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('comic_panel_count')));
    await tester.tap(find.byKey(const Key('comic_panel_count')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('6 vignette').last);
    await tester.pumpAndSettle();
    expect(find.text('Crea fumetto (6 vignette)'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('comic_panel_count')));
    await tester.tap(find.byKey(const Key('comic_panel_count')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('8 vignette').last);
    await tester.pumpAndSettle();
    expect(find.text('Crea fumetto (8 vignette)'), findsOneWidget);
    expect(find.byKey(const Key('comic_export_png')), findsNothing);
    expect(requests, 0);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Comic controls update in FR EN ES without inference',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final language = WorkshopWebLanguage(initialCode: 'it');
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('{"error":"disabled"}', 503);
    });
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebLanguageScope(
        language: language, child: WorkshopWebComicPage(client: client),
      ),
    ));
    await tester.pumpAndSettle();
    for (final (code, title, mode, action, panels) in [
      ('fr', 'AIVEXUS Bandes dessinées • Bêta', 'Automatique',
        'Créer la BD (3 cases)', 'Nombre de cases'),
      ('en', 'AIVEXUS Comics • Beta', 'Automatic',
        'Create comic (3 panels)', 'Number of panels'),
      ('es', 'AIVEXUS Cómics • Beta', 'Automático',
        'Crear cómic (3 viñetas)', 'Número de viñetas'),
    ]) {
      await language.select(code);
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(find.text(mode), findsOneWidget);
      expect(find.text(action), findsOneWidget);
      expect(find.text(panels), findsOneWidget);
      expect(find.text('AIVEXUS Fumetti • Beta'), findsNothing);
    }
    expect(requests, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    language.dispose();
  });

}
