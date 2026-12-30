import 'dart:typed_data';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:ai_orchestrator/app_factory/workshop/web/comic_image_metadata.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/comic_continuity.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/comic_continuity_editor.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/comic_speech_bubbles.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_comic_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';

Future<Uint8List> _comicPng(int width, int height, {ui.Color color = const ui.Color(0xff336699)}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..color = color);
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
      throwsA(isA<ComicPanelSizeError>()
        .having((e) => e.message, 'message',
          'Dimensioni della vignetta non valide. Ricrea il fumetto.')
        .having((e) => e.requested, 'requested', (480, 320))
        .having((e) => e.received, 'received', (320, 480))));
    expect(comicPanelFailureMessage(
      ComicPanelSizeError((480, 320), (320, 480)), 2, 6, (value) => value),
      'Vignetta 2/6: Dimensioni della vignetta non valide. Ricrea il fumetto. (480×320 → 320×480)');
    expect(comicPanelFailureMessage(StateError('fixture_failure'), 2, 6,
      (value) => value == 'Vignetta' ? 'Case' : value),
      'Case 2/6: fixture_failure');
    expect(comicPanelFailureMessage(const FormatException('private payload'),
      2, 6, (value) => value), 'Vignetta 2/6: Immagine IA non valida.');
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
      expect(comicReferenceSize(valid), (256, 256));
      expect(() => comicIntrinsicSize(valid, maxEncodedBytes: valid.length - 1), throwsFormatException);
      expect(await decodeComicPanelResponse(response(valid), canvas), valid);
    }
    for (final (oversized, width) in [
      (oversizedPng, 100000),
      (oversizedJpeg, 32768),
      (oversizedWebp, 16384),
    ]) {
      // Container metadata can be read without decompressing impossible pixels.
      expect(comicIntrinsicSize(oversized), (width, 256));
      expect(() => comicReferenceSize(oversized), throwsFormatException);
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
      expect(() => comicReferenceSize(malformed), throwsFormatException);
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
      expect(input.prompt.toLowerCase(), contains('palette'));
      expect(input.prompt.toLowerCase(), contains('hair'));
      expect(input.prompt.toLowerCase(), contains('outfit'));
      expect(input.prompt.toLowerCase(), contains('limbs'));
      expect(input.prompt.toLowerCase(), contains('no swaps'));
      expect(input.prompt.toLowerCase(), contains('text/bubbles'));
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
    expect(longScene.prompt, contains('Img0=C1;1=C2;2=C3;3=C4'));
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
      expect(comicPanelStylePrefix(style), style=='storybook_doll'
        ? 'Full-color storybook doll.' : 'Full-color $style comic.');
      expect(comicPortraitPrompt(style, 'original art'),
        'Transform this private portrait into a original art. Preserve distinctive personal features. Original illustrated character, no text.');
    }
  });


  test('global render/palette and portrait anatomy constraints survive every cast size and budget', () {
    for (final style in ['chibi','storybook_doll','manga','cartoon','watercolor','photo_color','photo_bw']) {
      final characters=List.generate(4,(i)=>ComicCharacter('Name ${i+1}',
        ComicInputMode.photo,style,Uint8List.fromList([i+1])));
      for(var n=1;n<=4;n++) {
        final indices=List.generate(n,(i)=>3-i);
        final scene=(indices.map((i)=>'C${i+1}').join(' ')+' ').padRight(320,'x');
        final input=comicPanelInput(characters,indices,scene);
        expect(input.prompt.length,lessThanOrEqualTo(500));
        expect(input.prompt,endsWith(scene));
        expect(input.references,[for(final i in indices) characters[i].image]);
        for(var slot=0;slot<n;slot++) {
          final binding='C${indices[slot]+1}';
          expect(input.prompt,anyOf(contains('image $slot = $binding'),
            contains('$slot=$binding')));
        }
        expect(input.prompt.toLowerCase(),contains('hair'));
        expect(input.prompt.toLowerCase(),contains('outfit'));
        expect(input.prompt.toLowerCase(),contains('limbs'));
        expect(input.prompt.toLowerCase(),contains('no swaps'));
        if(style=='photo_bw') {
          expect(input.prompt,startsWith('Real B&W photo.'));
          expect(input.prompt,contains('grayscale'));
          expect(input.prompt,anyOf(contains('no color/sepia'),contains('no color, sepia')));
          expect(input.prompt,anyOf(contains('tone/print'),contains('pattern and grayscale tones')));
        } else {
          expect(input.prompt,startsWith(style=='photo_color'?'Real color photo.':'Full-color '));
          expect(input.prompt,contains('palette'));
          expect(input.prompt,anyOf(contains('no sepia/BW'),contains('no sepia, B&W')));
          expect(input.prompt,anyOf(contains('hue/print'),contains('pattern and colors')));
        }
      }
      final short=comicPanelInput(characters,[0],'C1 eats with chopsticks.');
      expect(short.prompt,contains('halftone shifts'));
      expect(short.prompt,contains('correct visible hands/arms'));
      expect(short.prompt,contains('no extra or duplicated limbs'));
      expect(short.prompt,contains('Scene actions never override appearance.'));
    }
  });

  test('reviewed wardrobe override only, original portraits and optional location stay ordered', () {
    final characters=List.generate(3,(i)=>ComicCharacter('Character ${i+1}',
      ComicInputMode.photo,'manga',Uint8List.fromList([i+1])));
    final loc=Uint8List.fromList([9]);
    final scenes=List.generate(3,(_)=>ComicScene('C3 and C1 sit','','',[2,0]));
    const state=ComicPanelState(locationId:'L1',propIds:[],wardrobeIds:['W1'],transition:'');
    const plan=ComicContinuityPlan(locations:[ComicStateDescriptor('L1','Restaurant')],
      props:[],wardrobe:[ComicStateDescriptor('W1','Navy cable-knit sweater',castIndex:0)],
      panels:[state,state,state]);
    final review=ComicContinuityReview(plan:plan,
      actions:scenes.map((scene)=>scene.scene).toList(),locationPhotos:{'L1':[loc]},
      angles:[[0],[0],[0]]);
    final inputs=comicPanelInputs(characters,scenes,review:review);
    for(final input in inputs) {
      expect(input.references,[characters[2].image,characters[0].image,loc]);
      expect(input.prompt,contains('image 2 = location L1 view 1'));
      expect(input.prompt,contains('Locations only, no people from these photos.'));
      expect(input.prompt,contains('C1:W1="Navy cable-knit sweater"'));
      expect(input.prompt,anyOf(contains('State outfits only override'),contains('reviewed State outfits override clothes')));
      expect(input.prompt,contains('palette'));
    }
    final raw=comicPanelInput(characters,[0],'C1 changes into a red sweater.');
    expect(raw.prompt,contains('Scene actions never override appearance.'));
    expect(raw.prompt,isNot(contains('State outfits')));
    expect(()=>comicPanelInput(characters,[0],'C1 sits.',reviewedWardrobe:true),throwsStateError);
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

  test('continuity requires an explicit state change and reuses stable descriptors', () {
    const locations = [ComicStateDescriptor('L1','Living room'),
      ComicStateDescriptor('L2','Corridor')];
    const props = [ComicStateDescriptor('P1','Square table'),
      ComicStateDescriptor('P2','Playing cards'),ComicStateDescriptor('P3','Round table')];
    const wardrobe = [ComicStateDescriptor('W1','Navy outfit',castIndex:0),
      ComicStateDescriptor('W2','Red outfit',castIndex:0)];
    ComicPanelState state(String location,List<String> props,List<String> clothes,[String transition = '']) =>
      ComicPanelState(locationId:location,propIds:props,wardrobeIds:clothes,transition:transition);
    ComicContinuityPlan plan(List<ComicPanelState> panels) => ComicContinuityPlan(
      locations:locations,props:props,wardrobe:wardrobe,panels:panels);
    final first=state('L1',['P1','P2'],['W1']);
    final same=state('L1',['P2','P1'],['W1']);
    final last=state('L2',[],['W1'],'Walk to corridor; table and cards not visible');
    final valid=plan([first,same,last]);
    validateComicContinuity(valid,[[0,1],[0,2],[0,2]],3);
    expect(comicContinuityPrompt(valid,0),contains('P1="Square table"'));
    expect(comicContinuityPrompt(valid,1),contains('P1="Square table"'));
    expect(comicContinuityPrompt(valid,1),contains('P2="Playing cards"'));
    expect(comicContinuityPrompt(valid,2),contains('L2="Corridor"'));
    for(final changed in [
      state('L2',['P1','P2'],['W1']),
      state('L1',['P3','P2'],['W1']),
      state('L1',['P1'],['W1']),
      state('L1',['P1','P2'],['W2']),
    ]) {
      expect(()=>validateComicContinuity(plan([first,changed,last]),[[0,1],[0,2],[0,2]],3),
        throwsStateError);
    }
    final returning=plan([first,state('L1',['P1','P2'],[]),
      state('L1',['P1','P2'],['W2'])]);
    expect(()=>validateComicContinuity(returning,[[0,1],[1],[0]],3),throwsStateError);
    expect(comicContinuityFromJson(null,[null,null,null],[[0],[0],[0]],1),isNull);
  });

  test('optional exact location photos follow all cast slots with bounded preflight', () {
    final characters=List.generate(4,(i)=>ComicCharacter('Fixture ${i+1}',
      ComicInputMode.photo,'photo_color',Uint8List.fromList([i+1])));
    final scenes=[
      ComicScene('C1 and C2 play','','',[0,1]),
      ComicScene('C1 C2 C3 talk','','',[0,1,2]),
      ComicScene('C1 C2 C3 C4 talk','','',[0,1,2,3]),
    ];
    const state=ComicPanelState(locationId:'L1',propIds:['P1','P2'],wardrobeIds:[],transition:'');
    const plan=ComicContinuityPlan(locations:[ComicStateDescriptor('L1','Living room')],
      props:[ComicStateDescriptor('P1','Square table'),ComicStateDescriptor('P2','Playing cards')],
      wardrobe:[],panels:[state,state,state]);
    final a=Uint8List.fromList([9]),b=Uint8List.fromList([8]);
    ComicContinuityReview review(List<List<int>> angles,Map<String,List<Uint8List>> photos,
        {List<String>? actions}) => ComicContinuityReview(plan:plan,
      actions:actions??scenes.map((scene)=>scene.scene).toList(),locationPhotos:photos,angles:angles);
    final noPhoto=comicPanelInputs(characters,scenes,review:review([[],[],[]],{}));
    expect(noPhoto[2].references,characters.map((row)=>row.image).toList());
    expect(noPhoto[0].prompt,contains('P1="Square table"'));
    expect(noPhoto[0].prompt,isNot(contains('location L1 view')));
    final withPhoto=comicPanelInputs(characters,scenes,
      review:review([[1,0],[0],[]],{'L1':[a,b]}));
    expect(withPhoto[0].references,[characters[0].image,characters[1].image,b,a]);
    expect(withPhoto[0].prompt,contains('image 2 = location L1 view 2'));
    expect(withPhoto[0].prompt,contains('image 3 = location L1 view 1'));
    expect(withPhoto[1].references,[characters[0].image,characters[1].image,characters[2].image,a]);
    expect(withPhoto[2].references,characters.map((row)=>row.image).toList());
    var submitted=0;
    for(final bad in [
      review([[],[],[0]],{'L1':[a]}), // all four actors already occupy the slots
      review([[0,0],[],[]],{'L1':[a]}),
      review([[0],[],[]],{}),
      review([[],[],[]],{},actions:[
        scenes[0].scene,scenes[1].scene,'C1 C2 C3 C4 '.padRight(320,'x')]),
    ]) {
      expect(() {for(final input in comicPanelInputs(characters,scenes,review:bad)) {
        expect(input.references,isNotEmpty);submitted++;
      }},throwsStateError);
      expect(submitted,0);
    }
  });

  testWidgets('location camera is local, photo optional, and four-actor panel cannot select a fifth input',
      (tester) async {
    tester.view.physicalSize=const Size(1200,1000);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);addTearDown(tester.view.resetDevicePixelRatio);
    final png=base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    final huge = base64Decode('iVBORw0KGgoAAAANSUhEUgABhqAAAAEACAIAAAC/N1mTAAAADElEQVR4nGNgYGAAAAAEAAH2FzhVAAAAAElFTkSuQmCC');
    final malformed = Uint8List.fromList(png.sublist(0, png.length - 2));
    var captures=0, submissions=0;
    ComicContinuityReview? selected;
    const state=ComicPanelState(locationId:'L1',propIds:[],wardrobeIds:[],transition:'');
    const plan=ComicContinuityPlan(locations:[ComicStateDescriptor('L1','Living room')],
      props:[],wardrobe:[],panels:[state,state,state]);
    await tester.pumpWidget(MaterialApp(home:Builder(builder:(context)=>Scaffold(
      body:FilledButton(onPressed:() async {
        selected=await showDialog<ComicContinuityReview>(context:context,
          builder:(_)=>ComicContinuityEditor(initial:plan, previousReview:selected,
            actions:const ['C1 waits','C1 C2 C3 C4 talk','C1 waits'],
            ownerLocation:'Living room',casts:const [[0],[0,1,2,3],[0]],
            names:const ['A','B','C','D'],translate:(s)=>s,
            capturePhoto:() async {
              final bytes=[huge,malformed,png][captures++];
              return XFile.fromData(bytes,mimeType:'image/png');
            },
            preflight:(_){submissions++;}));
      },child:const Text('Open review')),
    ))));
    debugPrint('COMIC_LOCATION_QA open-review');
    await tester.tap(find.text('Open review'));await tester.pumpAndSettle();
    expect(submissions,0);
    final camera=find.text('Scatta una foto');
    final rejection=find.text('Massimo 3 foto per luogo, 6 in totale, 20 MB complessivi e 4096 pixel per lato; JPG, PNG o WebP validi.');
    final angle=find.byKey(const Key('comic_angle_0_0'));
    // cross_file's Web openRead uses a real browser FileReader event even
    // for XFile.fromData. Service that IO for every pick, not just the codec
    // for a valid photo, before running fake-time pumpAndSettle.
    Future<void> pickFixture(Finder receipt, int captureNumber) async {
      await tester.ensureVisible(camera);
      final settled=await tester.runAsync(() async {
        await tester.tap(camera);
        debugPrint('COMIC_LOCATION_QA fixture-tapped-$captureNumber');
        for (var i = 0; i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
          if (find.byType(LinearProgressIndicator).evaluate().isEmpty &&
              receipt.evaluate().isNotEmpty) return true;
        }
        return false;
      });
      expect(settled,isTrue,reason:'Camera fixture $captureNumber did not complete local IO and validation');
      await tester.pumpAndSettle();
      expect(captures,captureNumber);
    }
    for (var i = 0; i < 2; i++) {
      debugPrint('COMIC_LOCATION_QA reject-fixture-${i + 1}');
      await pickFixture(rejection,i+1);
      expect(rejection,findsOneWidget);
      expect(angle, findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(submissions,0);
    }
    debugPrint('COMIC_LOCATION_QA valid-camera');
    await pickFixture(angle,3);
    debugPrint('COMIC_LOCATION_QA camera-poll-complete');
    expect(captures,3);expect(submissions,0);
    final allowed=find.byKey(const Key('comic_angle_0_0'));
    final full=find.byKey(const Key('comic_angle_1_0'));
    debugPrint('COMIC_LOCATION_QA verify-slots');
    expect(tester.widget<FilterChip>(full).onSelected,isNull);
    await tester.ensureVisible(allowed);await tester.tap(allowed);await tester.pumpAndSettle();
    final confirm=find.byKey(const Key('comic_confirm_continuity'));
    debugPrint('COMIC_LOCATION_QA first-confirm');
    await tester.tap(confirm);await tester.pumpAndSettle();
    expect(submissions,1);expect(selected!.angles,[[0],[],[]]);
    expect(selected!.locationPhotos['L1']!.single,png);
    final preview=selected!.locationThumbnails['L1']!.single;
    final (width,height)=comicIntrinsicSize(preview);
    expect(width,lessThanOrEqualTo(128));expect(height,lessThanOrEqualTo(128));
    expect(identical(preview,selected!.locationPhotos['L1']!.single),isFalse);
    debugPrint('COMIC_LOCATION_QA verify-retained-preview');
    // Reopen the accepted draft after an illustration preflight failure.
    await tester.tap(find.text('Open review'));await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(allowed).selected,isTrue);
    expect(tester.widget<Image>(find.byType(Image)).image,isA<MemoryImage>());
    expect((tester.widget<Image>(find.byType(Image)).image as MemoryImage).bytes,preview);
    debugPrint('COMIC_LOCATION_QA second-confirm');
    await tester.tap(confirm);await tester.pumpAndSettle();
    expect(captures,3);expect(submissions,2);
    expect(selected!.locationPhotos['L1']!.single,png);
    expect(selected!.angles,[[0],[],[]]);
    expect(tester.takeException(),isNull);
    debugPrint('COMIC_LOCATION_QA passed');
  });

  testWidgets('remove one location photo preserves surviving angle order and other places',
      (tester) async {
    tester.view.physicalSize=const Size(1200,1000);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final png=base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    final a=Uint8List.fromList(png), b=Uint8List.fromList(png),
      c=Uint8List.fromList(png), d=Uint8List.fromList(png);
    final ta=Uint8List.fromList(png), tb=Uint8List.fromList(png),
      tc=Uint8List.fromList(png), td=Uint8List.fromList(png);
    const first=ComicPanelState(locationId:'L1',propIds:['P1'],wardrobeIds:['W1'],transition:'');
    const second=ComicPanelState(locationId:'L1',propIds:['P1'],wardrobeIds:['W1','W2'],transition:'');
    const last=ComicPanelState(locationId:'L2',propIds:['P1'],wardrobeIds:['W1'],
      transition:'Move to corridor');
    const plan=ComicContinuityPlan(
      locations:[ComicStateDescriptor('L1','Living room'),
        ComicStateDescriptor('L2','Corridor')],
      props:[ComicStateDescriptor('P1','Square table')],
      wardrobe:[ComicStateDescriptor('W1','Blue coat',castIndex:0),
        ComicStateDescriptor('W2','Red coat',castIndex:1)],panels:[first,second,last]);
    final scenes=[ComicScene('C1 waits','','',[0]),
      ComicScene('C1 C2 talk','','',[0,1]),ComicScene('C1 waits','','',[0])];
    final characters=[ComicCharacter('A',ComicInputMode.photo,'photo_color',png),
      ComicCharacter('B',ComicInputMode.photo,'photo_color',png)];
    final initial=ComicContinuityReview(plan:plan,
      actions:scenes.map((scene)=>scene.scene).toList(),
      locationPhotos:{'L1':[a,b,c],'L2':[d]},
      locationThumbnails:{'L1':[ta,tb,tc],'L2':[td]},
      angles:[[2,0,1],[1,2],[0]]);
    ComicContinuityReview? selected=initial;
    var submissions=0;
    await tester.pumpWidget(MaterialApp(home:Builder(builder:(context)=>Scaffold(
      body:FilledButton(onPressed:() async {
        selected=await showDialog<ComicContinuityReview>(context:context,
          builder:(_)=>ComicContinuityEditor(initial:plan,previousReview:selected,
            actions:initial.actions,ownerLocation:'Living room',
            casts:const [[0],[0,1],[0]],names:const ['A','B'],
            translate:(s)=>s,preflight:(candidate) {
              comicPanelInputs(characters,scenes,review:candidate);
              submissions++;
            }));
      },child:const Text('Open review')),
    ))));
    Future<void> tapKey(String key) async {
      final finder=find.byKey(Key(key));
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Open review'));await tester.pumpAndSettle();
    await tapKey('comic_location_remove_L1_1');
    expect(submissions,0);
    expect(find.byKey(const Key('comic_location_remove_L1_2')),findsNothing);
    expect(find.byKey(const Key('comic_location_remove_L2_0')),findsOneWidget);
    expect(find.text('Una foto selezionata è stata rimossa. Controlla le foto rimaste prima di confermare.'),findsNWidgets(2));
    final confirm=find.byKey(const Key('comic_confirm_continuity'));
    expect(tester.widget<FilledButton>(confirm).onPressed,isNull);
    await tapKey('comic_ack_location_removal');
    expect(submissions,0);
    expect(tester.widget<FilledButton>(confirm).onPressed,isNotNull);
    await tapKey('comic_confirm_continuity');
    expect(submissions,1);
    expect(selected!.locationPhotos['L1']!.length,2);
    expect(selected!.locationPhotos['L1']![0],same(a));
    expect(selected!.locationPhotos['L1']![1],same(c));
    expect(selected!.locationThumbnails['L1']![0],same(ta));
    expect(selected!.locationThumbnails['L1']![1],same(tc));
    expect(selected!.locationPhotos['L2']!.single,same(d));
    expect(selected!.locationThumbnails['L2']!.single,same(td));
    expect(selected!.angles,[[1,0],[1],[0]]);
    expect(selected!.plan!.props.single.description,'Square table');
    expect(selected!.plan!.wardrobe.map((row)=>row.description),['Blue coat','Red coat']);
    expect(selected!.plan!.panels.map((row)=>row.propIds),[['P1'],['P1'],['P1']]);
    expect(selected!.plan!.panels.map((row)=>row.wardrobeIds),[['W1'],['W1','W2'],['W1']]);
    final inputs=comicPanelInputs(characters,scenes,review:selected);
    expect(inputs[0].references[1],same(c));
    expect(inputs[0].references[2],same(a));
    expect(inputs[1].references[2],same(c));
    expect(inputs[2].references[1],same(d));
    expect(initial.angles,[[2,0,1],[1,2],[0]]);
    expect(initial.locationPhotos['L1']!.length,3);

    await tester.tap(find.text('Open review'));await tester.pumpAndSettle();
    await tapKey('comic_location_remove_L1_0');
    await tapKey('comic_location_remove_L1_0');
    expect(submissions,1);
    expect(tester.widget<FilledButton>(confirm).onPressed,isNull);
    await tapKey('comic_ack_location_removal');
    expect(submissions,1);
    await tapKey('comic_confirm_continuity');
    expect(submissions,2);
    expect(selected!.locationPhotos.containsKey('L1'),isFalse);
    expect(selected!.locationThumbnails.containsKey('L1'),isFalse);
    expect(selected!.angles,[[],[],[0]]);
    expect(selected!.plan!.panels.map((row)=>row.locationId),['L1','L1','L2']);
    expect(selected!.plan!.panels.map((row)=>row.propIds),[['P1'],['P1'],['P1']]);
    expect(selected!.plan!.panels.map((row)=>row.wardrobeIds),[['W1'],['W1','W2'],['W1']]);
    expect(selected!.locationPhotos['L2']!.single,same(d));

    await tester.tap(find.text('Open review'));await tester.pumpAndSettle();
    final removeAll=find.text('Rimuovi foto del luogo');
    await tester.ensureVisible(removeAll);await tester.tap(removeAll);await tester.pumpAndSettle();
    expect(find.text('Una foto selezionata è stata rimossa. Controlla le foto rimaste prima di confermare.'),findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed,isNull);
    expect(submissions,2);
    await tapKey('comic_ack_location_removal');
    await tapKey('comic_confirm_continuity');
    expect(submissions,3);
    expect(selected!.locationPhotos,isEmpty);
    expect(selected!.locationThumbnails,isEmpty);
    expect(selected!.angles,[[],[],[]]);
    expect(tester.takeException(),isNull);
  });

  test('one panel retry retains exact approved recipe and owner speech without stale placement', () {
    final cast=Uint8List.fromList([1,2,3]), location=Uint8List.fromList([4,5,6]);
    final canvas={'width':480,'height':320};
    final recipe=ComicPanelRecipe('Exact approved state and scene', [cast,location],canvas);
    final originalPayload=comicImagePayload([cast,location],recipe.prompt,canvas:canvas);
    expect(comicImagePayload(recipe.references,recipe.prompt,canvas:recipe.canvas),originalPayload);
    expect(() => recipe.references.add(cast),throwsUnsupportedError);
    expect(() => recipe.references.first[0]=9,throwsUnsupportedError);
    expect(() => recipe.canvas['width']=256,throwsUnsupportedError);
    final scene=ComicScene('C1 talks','Caption','Model words',[0],
      speeches:const [ComicSpeechSuggestion(0,'Model words')]).withReviewedAction('C1 plays',recipe:recipe);
    final other=ComicScene('C2 waits','Other','Other words',[1]);
    final old=Uint8List.fromList([7]),replacement=Uint8List.fromList([8]);
    scene.image=old;other.image=old;
    scene.bubbles=const [ComicSpeechBubble(speakerIndex:0,text:'Owner edited words',
      corner:ComicBubbleCorner.topLeft,tip:Offset(.35,.50))];
    expect(scene.recipe,same(recipe));
    scene.replaceIllustration(replacement);
    expect(scene.image,same(replacement));
    expect(other.image,same(old));
    expect(scene.bubbles,isEmpty);
    expect(scene.dialogueForReview,'Owner edited words');
    expect(scene.speechForReview.single.speakerIndex,0);
    expect(scene.speeches.single.text,'Model words');
    expect(comicImagePayload(scene.recipe!.references,scene.recipe!.prompt,
      canvas:scene.recipe!.canvas),originalPayload);
    scene.replaceIllustration(old); // another retry before repositioning
    expect(scene.dialogueForReview,'Owner edited words');
    expect(scene.bubbles,isEmpty);
  });


  test('optional anchor requires exact unbroken reviewed state and spare immutable slot', () {
    final cast=Uint8List.fromList([1,2,3]), photo=Uint8List.fromList([4,5,6]);
    final anchor=Uint8List.fromList([7,8,9]);
    final canvas={'width':480,'height':320};
    final recipe=ComicPanelRecipe('Exact state and scene', [cast,photo],canvas);
    final anchored=comicRecipeWithAnchor(recipe,anchor)!;
    expect(anchored.references, [cast,photo,anchor]);
    expect(anchored.canvas,canvas);
    expect(anchored.prompt,startsWith(recipe.prompt));
    expect(anchored.prompt,contains('Image 2: palette/clothes/place only; no pose/cast/layout/text.'));
    expect(recipe.references,[cast,photo]);
    expect(() => anchored.references.last[0]=0,throwsUnsupportedError);
    final later=ComicScene('C1 sits','Caption','',[0],recipe:recipe);
    later.useApprovedAnchor(anchored);
    expect(later.recipe,same(anchored));
    later.replaceIllustration(anchor);
    expect(later.invalidateAnchor(),isTrue);
    expect(later.recipe,same(recipe));
    expect(later.image,same(anchor));
    expect(later.invalidateAnchor(),isFalse);
    expect(comicRecipeWithAnchor(ComicPanelRecipe('x',[cast,photo,cast,photo],canvas),anchor),isNull);
    expect(comicRecipeWithAnchor(ComicPanelRecipe('x'*500,[cast],canvas),anchor),isNull);
    expect(comicRecipeWithAnchor(recipe,Uint8List(4200000)),isNull);
    final character=ComicCharacter('Personaggio 1',ComicInputMode.automatic,'chibi',cast);
    final full=comicPanelInput([character],[0],'C1 sits at table',
      continuity:'Location L1="Living room"; Props P1="Square table"');
    final compact=comicPanelInput([character],[0],'C1 sits at table',
      continuity:'Location L1="Living room"; Props P1="Square table"',compactOnly:true);
    final compactAnchor=comicRecipeWithAnchor(ComicPanelRecipe(full.prompt,full.references,canvas),
      anchor,compactPrompt:compact.prompt)!;
    expect(compactAnchor.prompt,contains('Full-color chibi'));
    expect(compactAnchor.prompt,contains('image 0 = C1'));
    expect(compactAnchor.prompt,contains('State: Location L1="Living room"; Props P1="Square table"'));
    expect(compactAnchor.prompt,contains('Scene: C1 sits at table'));
    expect(compactAnchor.references,[cast,anchor]);
    final scenes=[for(var i=0;i<3;i++) ComicScene('C1 sits','Caption','',[0])];
    ComicPanelState state({String place='L1',List<String> props=const ['P1'],
      List<String> clothes=const [],String change=''}) => ComicPanelState(
      locationId:place,propIds:props,wardrobeIds:clothes,transition:change);
    ComicContinuityReview review(List<ComicPanelState>? states,
      {List<List<int>> angles=const [[],[],[]]}) => ComicContinuityReview(
      plan:states==null?null:ComicContinuityPlan(locations:const [],props:const [],
        wardrobe:const [],panels:states),
      actions:scenes.map((scene)=>scene.scene).toList(),locationPhotos:const {},angles:angles);
    expect(comicAnchorStateMatches(review([state(),state(),state()]),scenes,2),isTrue);
    expect(comicAnchorStateMatches(review(null),scenes,1),isFalse);
    for(final changed in [state(place:'L2'),state(props:[]),
      state(clothes:['W1']),state(change:'Changed pose')]) {
      expect(comicAnchorStateMatches(review([state(),changed,state()]),scenes,1),isFalse);
      expect(comicAnchorStateMatches(review([state(),changed,state()]),scenes,2),isFalse);
    }
    expect(comicAnchorStateMatches(review([state(),state(),state()],angles:[[],[0],[]]),scenes,2),isFalse);
    expect(comicAnchorStateMatches(review([state(),state(),state()]),
      [scenes[0],ComicScene('C2 sits','Caption','',[1]),scenes[2]],2),isFalse);
  });

  for (final mode in ['ordinary','failure','acceptAnchor','skipAnchor']) {
  final initialFailure=mode=='failure';
  final offerAnchor=mode.endsWith('Anchor');
  testWidgets(initialFailure
      ? 'French initial comic generation stops on failed second panel and retains the first'
      : '$mode: one panel retry uses one explicitly confirmed identical image request and retains other panels',
      (tester) async {
    tester.view.physicalSize=const Size(1400,1600);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pictures=(await tester.runAsync(() async => [
      await _comicPng(480,320,color:const ui.Color(0xff111111)),
      await _comicPng(480,320,color:const ui.Color(0xff113399)),
      await _comicPng(480,320,color:const ui.Color(0xff226633)),
      await _comicPng(480,320,color:const ui.Color(0xff335511)),
      await _comicPng(480,320,color:const ui.Color(0xff993333)),
      await _comicPng(320,480,color:const ui.Color(0xff993333)),
    ]))!;
    var storyCalls=0,portraitCalls=0;
    final panelBodies=<String>[];
    final client=MockClient((request) async {
      if(request.url.path=='/api/cantiere/comic/story') {
        storyCalls++;
        return http.Response(jsonEncode({'version':2,
          'continuity':{'locations':[{'id':'L1','description':'Living room'}],
            'props':[{'id':'P1','description':'Square table'}],'wardrobe':[]},
          'panels':[for(var i=0;i<3;i++) {
            'scene':'C1 sits at table', 'caption':'Caption ${i+1}',
            'dialogue':'Model words ${i+1}', 'castIndices':[0],
            'speeches':[{'speakerIndex':0,'text':'Model words ${i+1}'}],
            'state':{'locationId':'L1','propIds':['P1'],'wardrobeIds':[],
              'transition':''},
          }]}),200);
      }
      expect(request.url.path,'/api/cantiere/image/edit');
      final payload=jsonDecode(request.body) as Map;
      if(payload['comicCanvas']==null) {
        portraitCalls++;
        return http.Response(jsonEncode({'image':base64Encode(pictures[0])}),200);
      }
      panelBodies.add(request.body);
      if(panelBodies.length==4) return http.Response('{"error":"fixture_failure"}',503);
      final index=initialFailure && panelBodies.length==2 ? 5 :
          panelBodies.length<=3?panelBodies.length:panelBodies.length==5?5:4;
      return http.Response(jsonEncode({'image':base64Encode(pictures[index]),
        'comicCanvas':payload['comicCanvas']}),200);
    });
    addTearDown(client.close);
    final language = WorkshopWebLanguage(initialCode: initialFailure ? 'fr' : 'it');
    await tester.pumpWidget(MaterialApp(home: WorkshopWebLanguageScope(
      language: language, child: WorkshopWebComicPage(client:client))));
    await tester.pumpAndSettle();

    // All real codec/blob and MockClient async work must complete outside
    // fake time, on both VM and Chrome. No product timeout change.
    Future<void> tapAwait(Finder control,bool Function() done,
        {bool complete=true}) async {
      await tester.ensureVisible(control);
      final ok=await tester.runAsync(() async {
        await tester.tap(control);
        for(var i=0;i<200;i++) {
          await Future<void>.delayed(const Duration(milliseconds:20));
          await tester.pump();
          if(done())return true;
        }
        return false;
      });
      expect(ok,isTrue,reason:'Expected closed-fixture UI receipt');
      if(complete) {
        expect(find.byType(LinearProgressIndicator),findsNothing);
        await tester.pumpAndSettle();
      }
    }
    await tester.tap(find.text(initialFailure ? 'Automatique' : 'Automatico'));
    await tester.pumpAndSettle();
    final create=find.byKey(const Key('comic_create_character'));
    await tapAwait(create,()=>portraitCalls==1 &&
      tester.widget<FilledButton>(create).onPressed!=null);
    expect(portraitCalls,1);
    expect(storyCalls,0);
    final where=find.byKey(const Key('comic_where'));
    final event=find.byKey(const Key('comic_event'));
    await tester.ensureVisible(where);await tester.enterText(where,initialFailure ? 'Salon' : 'Living room');
    await tester.ensureVisible(event);await tester.enterText(event,initialFailure ? 'C1 joue aux cartes.' : 'C1 plays cards.');
    final generate=find.byKey(const Key('comic_generate_story'));
    final confirmState=find.byKey(const Key('comic_confirm_continuity'));
    if (offerAnchor) {
      final checkbox=find.byKey(const Key('comic_offer_anchor'));
      await tester.ensureVisible(checkbox);await tester.tap(checkbox);await tester.pumpAndSettle();
    }
    // The pending story keeps _busy and its indeterminate progress animation
    // alive while the owner dialog is open, so do not pumpAndSettle here.
    await tapAwait(generate,()=>storyCalls==1&&confirmState.hitTestable().evaluate().isNotEmpty,
      complete:false);
    expect(confirmState.hitTestable(),findsOneWidget);
    expect(panelBodies,isEmpty);
    if (initialFailure) {
      const failure = 'Case 2/3: Dimensions de la case invalides. Recréez la BD. (480×320 → 320×480)';
      await tapAwait(confirmState,()=>panelBodies.length==2 &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        find.text(failure).evaluate().isNotEmpty);
      expect(storyCalls,1);expect(portraitCalls,1);
      expect(panelBodies,hasLength(2));
      expect(find.text(failure),findsOneWidget);
      expect(find.text('Image non générée'),findsNWidgets(2));
      final retryFirst=find.byKey(const Key('comic_regenerate_panel_0'));
      final firstCard=find.ancestor(of:retryFirst,matching:find.byType(Card));
      final firstImage=tester.widget<Image>(find.descendant(of:firstCard,matching:find.byType(Image)));
      expect((firstImage.image as MemoryImage).bytes,pictures[1]);
      expect(tester.widget<OutlinedButton>(retryFirst).onPressed,isNotNull);
      expect(tester.widget<OutlinedButton>(find.byKey(const Key('comic_regenerate_panel_1'))).onPressed,isNotNull);
      expect(tester.widget<FilledButton>(generate).onPressed,isNotNull);
      expect(tester.widget<FilledButton>(find.byKey(const Key('comic_export_png'))).onPressed,isNull);
      expect(find.byType(LinearProgressIndicator),findsNothing);
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      language.dispose();
      return;
    }
    if (offerAnchor) {
      final accept=find.byKey(const Key('comic_anchor_confirm'));
      final skip=find.byKey(const Key('comic_anchor_skip'));
      await tapAwait(confirmState,()=>panelBodies.length==1 && accept.hitTestable().evaluate().isNotEmpty,complete:false);
      expect(panelBodies,hasLength(1));
      await tapAwait(mode=='acceptAnchor'?accept:skip,()=>panelBodies.length==3 &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        find.text('Fumetto pronto. Puoi scaricarlo.').evaluate().isNotEmpty);
      final original=jsonDecode(panelBodies[0]) as Map;
      final second=jsonDecode(panelBodies[1]) as Map;
      if(mode=='acceptAnchor') {
        expect(second['references'],hasLength(2));
        expect(second['references'][0],original['reference']);
        expect(second['prompt'],contains('Image 1: palette/clothes/place only'));
        expect((jsonDecode(panelBodies[2]) as Map)['references'],second['references']);
      } else {
        expect(second['reference'],original['reference']);
        expect(second.containsKey('references'),isFalse);
      }
    } else {
      await tapAwait(confirmState,()=>panelBodies.length==3 &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        find.text('Fumetto pronto. Puoi scaricarlo.').evaluate().isNotEmpty);
    }
    expect(storyCalls,1);
    expect(panelBodies,hasLength(3));

    Finder retry(int index)=>find.byKey(Key('comic_regenerate_panel_$index'));
    Finder card(int index)=>find.ancestor(of:retry(index),matching:find.byType(Card));
    Uint8List panelImage(int index) {
      final image=tester.widget<Image>(find.descendant(of:card(index),matching:find.byType(Image)));
      return (image.image as MemoryImage).bytes;
    }
    Finder overlay(int index)=>find.descendant(of:card(index),matching:
      find.byWidgetPredicate((widget)=>widget is CustomPaint && widget.painter is ComicSpeechOverlay));
    await tester.ensureVisible(retry(0));
    expect(panelImage(0),pictures[1]);
    expect(panelImage(1),pictures[2]);
    expect(panelImage(2),pictures[3]);

    final edit=find.byKey(const Key('comic_speech_edit_0'));
    await tester.ensureVisible(edit);await tester.tap(edit);await tester.pumpAndSettle();
    final words=find.byKey(const Key('comic_speech_text_0'));
    await tester.ensureVisible(words);await tester.enterText(words,'Owner edited words');
    await tester.pumpAndSettle();
    final actualPanel=find.byKey(const Key('comic_speech_panel'));
    await tester.ensureVisible(actualPanel);
    final rect=tester.getRect(actualPanel);
    await tester.tapAt(rect.topLeft+Offset(rect.width*.35,rect.height*.50));
    await tester.pumpAndSettle();
    final confirmSpeech=find.byKey(const Key('comic_confirm_speech'));
    expect(tester.widget<FilledButton>(confirmSpeech).onPressed,isNotNull);
    await tester.tap(confirmSpeech);await tester.pumpAndSettle();
    expect(overlay(0),findsOneWidget);
    final oldBubble=(tester.widget<CustomPaint>(overlay(0)).painter as ComicSpeechOverlay).bubbles.single;
    expect(oldBubble.text,'Owner edited words');
    expect(oldBubble.speakerIndex,0);
    expect(find.text('Model words 1'),findsNothing);

    Future<void> openRetry([int index=0]) async {
      await tester.ensureVisible(retry(index));await tester.tap(retry(index));
      await tester.pumpAndSettle();
    }
    await openRetry();
    await tester.tap(find.byKey(const Key('comic_regenerate_cancel')));
    await tester.pumpAndSettle();
    expect(panelBodies,hasLength(3));
    expect(overlay(0),findsOneWidget);
    expect(panelImage(0),pictures[1]);

    final confirmRetry=find.byKey(const Key('comic_regenerate_confirm'));
    await openRetry();
    await tapAwait(confirmRetry,()=>panelBodies.length==4 &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.textContaining('fixture_failure').evaluate().isNotEmpty);
    expect(find.textContaining('Vignetta 1/3: Servizio immagini non disponibile (HTTP 503) (fixture_failure).'),findsOneWidget);
    expect(panelBodies[3],panelBodies[0]);
    expect(storyCalls,1);expect(portraitCalls,1);
    expect(panelImage(0),pictures[1]);
    expect(panelImage(1),pictures[2]);expect(panelImage(2),pictures[3]);
    expect(overlay(0),findsOneWidget);
    final failedBubble=(tester.widget<CustomPaint>(overlay(0)).painter as ComicSpeechOverlay).bubbles.single;
    expect(failedBubble,same(oldBubble));
    expect(failedBubble.text,'Owner edited words');

    await openRetry();
    await tapAwait(confirmRetry,()=>panelBodies.length==5 &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.textContaining('Vignetta 1/3: Dimensioni della vignetta non valide. Ricrea il fumetto. (480×320 → 320×480)').evaluate().isNotEmpty);
    expect(panelBodies[4],panelBodies[0]);
    expect(panelImage(0),pictures[1]);
    expect(panelImage(1),pictures[2]);expect(panelImage(2),pictures[3]);
    expect(overlay(0),findsOneWidget);

    await openRetry();
    await tapAwait(confirmRetry,()=>panelBodies.length==6 &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.text(mode=='acceptAnchor'
          ? 'Prima vignetta sostituita. Le prossime rigenerazioni useranno i riferimenti originali; le immagini esistenti non cambiano.'
          : 'Vignetta rigenerata. Verifica personaggi, ambiente e nuvolette.').evaluate().isNotEmpty);
    expect(panelBodies[5],panelBodies[0]);
    expect(storyCalls,1);expect(portraitCalls,1);
    expect(panelImage(0),pictures[4]);
    expect(panelImage(1),pictures[2]);expect(panelImage(2),pictures[3]);
    expect(overlay(0),findsNothing);
    expect(find.text('Owner edited words'),findsOneWidget);
    if(mode=='acceptAnchor') {
      // Replacing the first panel invalidates all later supplemental
      // references, including the old approved anchor. Retried requests
      // must use only the original portrait/state and leave images intact.
      await openRetry(1);
      await tapAwait(confirmRetry,()=>panelBodies.length==7 &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty);
      expect(panelBodies[6],panelBodies[0]);
      final retried=jsonDecode(panelBodies[6]) as Map;
      expect(retried.containsKey('references'),isFalse);
      expect(retried['reference'],(jsonDecode(panelBodies[0]) as Map)['reference']);
      expect(retried['prompt'],isNot(contains('palette/clothes/place only')));
      expect(panelImage(2),pictures[3]);
      expect(storyCalls,1);expect(portraitCalls,1);
    }
    await tester.ensureVisible(edit);await tester.tap(edit);await tester.pumpAndSettle();
    expect(tester.widget<TextField>(words).controller!.text,'Owner edited words');
    expect(tester.widget<FilledButton>(confirmSpeech).onPressed,isNull);
    if(mode=='acceptAnchor') {
      // New storyboard using the same cast must start without any previous
      // image reference. Keep opt-in enabled, then decline the new offer.
      await tester.tap(find.text('Annulla').hitTestable());await tester.pumpAndSettle();
      await tester.ensureVisible(event);await tester.enterText(event,'C1 reads a book.');
      await tapAwait(generate,()=>storyCalls==2 && confirmState.hitTestable().evaluate().isNotEmpty,complete:false);
      expect(panelBodies,hasLength(7));
      final skip=find.byKey(const Key('comic_anchor_skip'));
      await tapAwait(confirmState,()=>panelBodies.length==8 && skip.hitTestable().evaluate().isNotEmpty,complete:false);
      expect(panelBodies[7],panelBodies[0]);
      await tapAwait(skip,()=>panelBodies.length==10 &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty);
      for(final body in panelBodies.skip(7)) {
        final payload=jsonDecode(body) as Map;
        expect(payload.containsKey('references'),isFalse);
        expect(payload['reference'],(jsonDecode(panelBodies[0]) as Map)['reference']);
        expect(payload['prompt'],isNot(contains('palette/clothes/place only')));
      }
      expect(storyCalls,2);expect(portraitCalls,1);
    }
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    language.dispose();
  });
  }

  test('owner continuity review changes visual action without confirming or losing speech', () {
    final original=ComicScene('C1 and C3 talk','Caption','Hello',[0,2],
      speeches:const [ComicSpeechSuggestion(2,'Hello')]);
    final reviewed=original.withReviewedAction('C1 and C3 play cards');
    expect(reviewed.scene,'C1 and C3 play cards');
    expect(reviewed.caption,original.caption);
    expect(reviewed.dialogue,original.dialogue);
    expect(reviewed.castIndices,original.castIndices);
    expect(reviewed.speeches.single.speakerIndex,2);
    expect(reviewed.speeches.single.text,'Hello');
    expect(reviewed.bubbles,isEmpty);
    expect(reviewed.image,isNull);
    final legacy=ComicScene('C1 waits','','Legacy',[0]).withReviewedAction('C1 sits');
    expect(legacy.dialogue,'Legacy');
    expect(legacy.speeches,isEmpty);
    expect(legacy.bubbles,isEmpty);
  });

  test('optional speaker data retains plain dialogue and rejects inconsistent association', () {
    expect(comicSpeechSuggestions(null, [0, 2], 'Legacy dialogue'), isEmpty);
    final raw = [
      {'speakerIndex': 2, 'text': 'Good day'},
      {'speakerIndex': 0, 'text': 'Hello'},
    ];
    final suggestions = comicSpeechSuggestions(raw, [0, 2], 'Good day\nHello');
    expect(suggestions.map((s) => s.speakerIndex), [2, 0]);
    expect(suggestions.map((s) => s.text), ['Good day', 'Hello']);
    for (final (data, dialogue) in [
      ([{'speakerIndex': 1, 'text': 'Hello'}], 'Hello'),
      ([{'speakerIndex': '0', 'text': 'Hello'}], 'Hello'),
      ([{'speakerIndex': 0, 'text': ' '}], 'Hello'),
      ([{'speakerIndex': 0, 'text': 'Other'}], 'Hello'),
      ([], 'Hello'),
    ]) {
      expect(() => comicSpeechSuggestions(data, [0, 2], dialogue), throwsStateError);
    }
  });

  test('confirmed speech fits and rasterizes only in explicit panel geometry', () async {
    const source = Size(480, 320);
    const first = ComicSpeechBubble(speakerIndex: 0, text: 'Hello',
      corner: ComicBubbleCorner.topLeft, tip: Offset(.35, .50));
    const second = ComicSpeechBubble(speakerIndex: 2, text: 'Good day',
      corner: ComicBubbleCorner.topRight, tip: Offset(.80, .50));
    expect(comicSpeechBubblesFit(source, [0, 2], [first, second]), isTrue);
    expect(comicSpeechBubblesFit(source, [0], [second]), isFalse);
    for (final bubble in [
      const ComicSpeechBubble(speakerIndex: 0, text: '',
        corner: ComicBubbleCorner.topLeft, tip: Offset(.35, .50)),
      const ComicSpeechBubble(speakerIndex: 0, text: 'Inside bubble',
        corner: ComicBubbleCorner.topLeft, tip: Offset(.20, .15)),
      const ComicSpeechBubble(speakerIndex: 0, text: 'Outside panel',
        corner: ComicBubbleCorner.topLeft, tip: Offset(-.1, .5)),
      ComicSpeechBubble(speakerIndex: 0, text: List.filled(160, 'X').join(),
        corner: ComicBubbleCorner.topLeft, tip: const Offset(.35, .50)),
    ]) {
      expect(comicSpeechBubblesFit(source, [0, 2], [bubble]), isFalse);
    }
    expect(comicSpeechBubblesFit(source, [0, 2], [first, first]), isFalse);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(const Color(0xff336699), BlendMode.src);
    paintComicSpeechBubbles(canvas, const Rect.fromLTWH(20, 20, 420, 280),
      source, [0, 2], [first, second]);
    final picture = recorder.endRecording();
    final image = await picture.toImage(460, 320);
    try {
      final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      List<int> at(int x, int y) => List<int>.generate(4,
        (channel) => rgba.getUint8((y * 460 + x) * 4 + channel));
      expect(at(5, 5), [51, 102, 153, 255]);
      expect(at(48, 48), [255, 255, 255, 255]); // inside verified balloon
      expect(at(230, 250), [51, 102, 153, 255]); // original art remains
    } finally { image.dispose(); picture.dispose(); }
  });

  testWidgets('same-name speakers remain distinct and require an owner-placed tip', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final png = (await tester.runAsync(() => _comicPng(480, 320)))!;
    List<ComicSpeechBubble>? result;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
      body: FilledButton(onPressed: () async {
        result = await showDialog<List<ComicSpeechBubble>>(context: context,
          builder: (_) => ComicSpeechEditor(image: png, source: const Size(480, 320),
          speakers: const {0:'Fixture',2:'Fixture'},
          suggestions: const [ComicSpeechSuggestion(2, 'Hello')],
          dialogue: 'Hello', previous: const [], translate: (s) => s));
      }, child: const Text('Open speech editor')),
    ))));
    await tester.tap(find.text('Open speech editor'));
    await tester.pumpAndSettle();
    final confirm = find.byKey(const Key('comic_confirm_speech'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    final speaker = find.byKey(const Key('comic_speaker_0'));
    await tester.ensureVisible(speaker);
    await tester.tap(speaker);
    await tester.pumpAndSettle();
    expect(find.text('C1 · Fixture'), findsOneWidget);
    expect(find.text('C3 · Fixture').hitTestable(), findsOneWidget);
    await tester.tap(find.text('C1 · Fixture').last);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    final panel = find.byKey(const Key('comic_speech_panel'));
    await tester.ensureVisible(panel);
    final rect = tester.getRect(panel);
    await tester.tapAt(rect.topLeft + Offset(rect.width * .35, rect.height * .50));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(result, hasLength(1));
    expect(result!.single.speakerIndex, 0);
    expect(result!.single.text, 'Hello');
    expect(tester.takeException(), isNull);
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
  for (final code in ['it', 'fr']) {
  testWidgets('$code story rejection shows only safe localized diagnostics before any panel inference',
      (tester) async {
    tester.view.physicalSize=const Size(1400,1600);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final language=WorkshopWebLanguage(initialCode:code);
    final portrait=(await tester.runAsync(() => _comicPng(480,320)))!;
    var storyCalls=0, portraitCalls=0, panelCalls=0;
    final client=MockClient((request) async {
      final payload=jsonDecode(request.body) as Map;
      if(request.url.path=='/api/cantiere/comic/story') {
        storyCalls++;
        expect(payload['language'],code);
        expect(payload['panelCount'],3);
        expect((payload['characters'] as List),hasLength(1));
        expect(payload['continuityRecoveryReview'],1);
        if(storyCalls>=4) {
          return http.Response(jsonEncode({'version':2,
            'recoveryNeedsReview':storyCalls!=7,
            'continuityReason':storyCalls==4?'PRIVATE_PROVIDER_VALUE':
                storyCalls==9?'locations_invalid':'transition_missing_for_change',
            if(storyCalls!=8) 'panel':storyCalls==6?999:2,
            'panels':[for(var i=0;i<3;i++) {'scene':'C1 nage',
              'caption':'','dialogue':'','castIndices':[0],
              if(storyCalls==5 && i==0) 'state':null,
            }]}),200);
        }
        return http.Response(jsonEncode({'error':'comic_story_invalid',
          'validationStage':storyCalls == 1 ? 'speech' : 'continuity',
          'panel':storyCalls == 3 ? 999 : 2,
          if (storyCalls == 2) 'continuityReason':'transition_missing_for_change',
          if (storyCalls == 3) 'continuityReason':'PRIVATE_PROVIDER_VALUE'}),502);
      }
      expect(request.url.path,'/api/cantiere/image/edit');
      if(payload['comicCanvas']!=null) {
        panelCalls++;
        fail('No panel generation without validated story and owner review');
      }
      portraitCalls++;
      return http.Response(jsonEncode({'image':base64Encode(portrait)}),200);
    });
    addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(home:WorkshopWebLanguageScope(
      language:language,child:WorkshopWebComicPage(client:client))));
    await tester.pumpAndSettle();
    Future<void> tapAwait(Finder control,bool Function() done) async {
      await tester.ensureVisible(control);
      final ok=await tester.runAsync(() async {
        await tester.tap(control);
        for(var i=0;i<200;i++) {
          await Future<void>.delayed(const Duration(milliseconds:20));
          await tester.pump();
          if(done())return true;
        }
        return false;
      });
      expect(ok,isTrue,reason:'Expected closed-fixture UI receipt');
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(code == 'fr' ? 'Automatique' : 'Automatico'));await tester.pumpAndSettle();
    final create=find.byKey(const Key('comic_create_character'));
    await tapAwait(create,()=>portraitCalls==1 &&
      tester.widget<FilledButton>(create).onPressed!=null);
    final where=find.byKey(const Key('comic_where'));
    final event=find.byKey(const Key('comic_event'));
    await tester.ensureVisible(where);await tester.enterText(where,'Piscine');
    await tester.ensureVisible(event);await tester.enterText(event,'C1 nage.');
    final generate=find.byKey(const Key('comic_generate_story'));
    final message=code == 'fr'
      ? 'Storyboard non généré (HTTP 502). L’histoire ne respecte pas le format des cases. Case 2/3: Texte des bulles incohérent.'
      : 'Storyboard non generato (HTTP 502). La storia restituita non rispetta il formato delle vignette. Vignetta 2/3: Testo delle nuvolette non coerente.';
    await tapAwait(generate,()=>storyCalls==1 &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.text(message).evaluate().isNotEmpty);
    expect(find.text(message),findsOneWidget);
    expect(tester.widget<FilledButton>(generate).onPressed,isNotNull);
    expect(find.byKey(const Key('comic_confirm_continuity')),findsNothing);
    expect(find.byKey(const Key('comic_export_png')),findsNothing);
    expect(storyCalls,1);expect(portraitCalls,1);expect(panelCalls,0);
    expect(tester.widget<TextField>(where).controller!.text,'Piscine');
    expect(tester.widget<TextField>(event).controller!.text,'C1 nage.');
    // Retry is a fresh, explicit owner action, not an automatic provider call.
    final continuityMessage=code == 'fr'
      ? 'Storyboard non généré (HTTP 502). L’histoire ne respecte pas le format des cases. Case 2/3: Continuité de la scène invalide. [Code de diagnostic: transition_missing_for_change] Les personnages et le texte sont conservés. Si le lieu manque de précision, précisez-le puis appuyez de nouveau sur Créer la BD.'
      : 'Storyboard non generato (HTTP 502). La storia restituita non rispetta il formato delle vignette. Vignetta 2/3: Continuità della scena non valida. [Codice diagnostico: transition_missing_for_change] I personaggi e il testo sono conservati. Se il luogo è poco chiaro, precisalo e premi nuovamente Crea fumetto.';
    await tapAwait(generate,()=>storyCalls==2 &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.text(continuityMessage).evaluate().isNotEmpty);
    expect(find.text(continuityMessage),findsOneWidget);
    expect(tester.widget<TextField>(where).controller!.text,'Piscine');
    expect(tester.widget<TextField>(event).controller!.text,'C1 nage.');
    final unknownMessage=code == 'fr'
      ? 'Storyboard non généré (HTTP 502). L’histoire ne respecte pas le format des cases. Continuité de la scène invalide. Les personnages et le texte sont conservés. Si le lieu manque de précision, précisez-le puis appuyez de nouveau sur Créer la BD.'
      : 'Storyboard non generato (HTTP 502). La storia restituita non rispetta il formato delle vignette. Continuità della scena non valida. I personaggi e il testo sono conservati. Se il luogo è poco chiaro, precisalo e premi nuovamente Crea fumetto.';
    await tapAwait(generate,()=>storyCalls==3 &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.text(unknownMessage).evaluate().isNotEmpty);
    expect(find.text(unknownMessage),findsOneWidget);
    expect(find.textContaining('PRIVATE_PROVIDER_VALUE'),findsNothing);
    expect(find.textContaining('999/3'),findsNothing);
    final malformed=code=='fr'?'Scénario illustré IA invalide.':'Storyboard IA non valido.';
    for(var attempt=4;attempt<=9;attempt++) {
      await tapAwait(generate,()=>storyCalls==attempt &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        find.text(malformed).evaluate().isNotEmpty);
      expect(find.text(malformed),findsOneWidget);
      expect(find.byKey(const Key('comic_review_pending')),findsNothing);
      expect(find.byKey(const Key('comic_confirm_continuity')),findsNothing);
      expect(find.textContaining('PRIVATE_PROVIDER_VALUE'),findsNothing);
    }
    expect(portraitCalls,1);expect(panelCalls,0);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());language.dispose();
  });
  }


  for (final code in ['it','fr']) {
    testWidgets('$code recovered story cannot generate raw; explicit validated review after cancel',
        (tester) async {
      tester.view.physicalSize=const Size(1400,1600);
      tester.view.devicePixelRatio=1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final language=WorkshopWebLanguage(initialCode:code);
      final picture=(await tester.runAsync(() => _comicPng(480,320)))!;
      final longLocation=List.filled(90,'a').join();
      var storyCalls=0, portraitCalls=0;
      final panelBodies=<Map>[];
      final client=MockClient((request) async {
        final payload=jsonDecode(request.body) as Map;
        if(request.url.path=='/api/cantiere/comic/story') {
          storyCalls++;
          expect(payload['continuityRecoveryReview'],1);
          expect(payload['where'],longLocation);
          return http.Response(jsonEncode({'version':2,
            'recoveryNeedsReview':true,'continuityReason':'transition_missing_for_change','panel':2,
            'panels':[for(var i=0;i<3;i++) {
              'scene':'C1 sits at table', 'caption':'Caption ${i+1}',
              'dialogue':'','castIndices':[0],
            }]}),200);
        }
        expect(request.url.path,'/api/cantiere/image/edit');
        if(payload['comicCanvas']==null) {
          portraitCalls++;
          return http.Response(jsonEncode({'image':base64Encode(picture)}),200);
        }
        panelBodies.add(payload);
        return http.Response(jsonEncode({'image':base64Encode(picture),
          'comicCanvas':payload['comicCanvas']}),200);
      });
      addTearDown(client.close);
      await tester.pumpWidget(MaterialApp(home:WorkshopWebLanguageScope(
        language:language,child:WorkshopWebComicPage(client:client))));
      await tester.pumpAndSettle();
      Future<void> tapAwait(Finder control,bool Function() done,
          {bool complete=true}) async {
        await tester.ensureVisible(control);
        final ok=await tester.runAsync(() async {
          await tester.tap(control);
          for(var i=0;i<200;i++) {
            await Future<void>.delayed(const Duration(milliseconds:20));
            await tester.pump();
            if(done())return true;
          }
          return false;
        });
        expect(ok,isTrue,reason:'Expected closed-fixture UI receipt');
        if(complete) await tester.pumpAndSettle();
      }
      await tester.tap(find.text(code=='fr'?'Automatique':'Automatico'));
      await tester.pumpAndSettle();
      final create=find.byKey(const Key('comic_create_character'));
      await tapAwait(create,()=>portraitCalls==1 &&
        tester.widget<FilledButton>(create).onPressed!=null);
      final where=find.byKey(const Key('comic_where'));
      final event=find.byKey(const Key('comic_event'));
      await tester.ensureVisible(where);await tester.enterText(where,longLocation);
      await tester.ensureVisible(event);await tester.enterText(event,'C1 eats rice.');
      final generate=find.byKey(const Key('comic_generate_story'));
      final confirm=find.byKey(const Key('comic_confirm_continuity'));
      final location=find.byKey(const ValueKey('comic_state_L1'));
      final rawLabel=code=='fr'
        ? 'Générer sans état ni photo (continuité non vérifiée)'
        : 'Genera senza stato né foto (continuità non verificata)';
      final warning=code=='fr'
        ? 'L’état invalide généré par l’IA a été écarté. Vous devez vérifier et modifier les lieux, les objets et les vêtements avant de confirmer.'
        : 'Lo stato non valido generato dall’IA è stato scartato. Devi verificare e modificare luoghi, oggetti e abiti prima di confermare.';
      final diagnostic=code=='fr'
        ? 'Code de diagnostic: transition_missing_for_change · Case 2/3'
        : 'Codice diagnostico: transition_missing_for_change · Vignetta 2/3';
      await tapAwait(generate,()=>storyCalls==1&&confirm.hitTestable().evaluate().isNotEmpty,complete:false);
      expect(find.text(warning),findsOneWidget);
      expect(find.text(diagnostic),findsOneWidget);
      expect(find.text(rawLabel),findsNothing);
      expect(tester.widget<TextField>(location).controller!.text,longLocation);
      expect(panelBodies,isEmpty);
      // The unshortened 90-character user location fails the existing 80-char
      // descriptor preflight until the owner explicitly edits it.
      final invalid=code=='fr'
        ? 'Vérifiez transitions, personnages, photos et longueur du texte avant de générer.'
        : 'Verifica transizioni, personaggi, foto e limite del testo prima di generare.';
      await tapAwait(confirm,()=>find.text(invalid).evaluate().isNotEmpty,complete:false);
      expect(panelBodies,isEmpty);
      final cancel=find.text(code=='fr'?'Annuler':'Annulla');
      await tapAwait(cancel,()=>confirm.evaluate().isEmpty &&
        tester.widget<FilledButton>(generate).onPressed!=null);
      expect(storyCalls,1);expect(panelBodies,isEmpty);
      final reopen=find.byKey(const Key('comic_review_pending'));
      await tapAwait(reopen,()=>confirm.hitTestable().evaluate().isNotEmpty,complete:false);
      expect(storyCalls,1);
      expect(find.text(rawLabel),findsNothing);
      expect(tester.widget<TextField>(location).controller!.text,longLocation);
      await tester.ensureVisible(location);
      await tester.enterText(location,'Ristorante');
      await tester.pump();
      final ready=code=='fr'?'Votre BD est prête à être téléchargée.':'Fumetto pronto. Puoi scaricarlo.';
      await tapAwait(confirm,()=>panelBodies.length==3 &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        find.text(ready).evaluate().isNotEmpty);
      expect(storyCalls,1);expect(portraitCalls,1);
      for(final body in panelBodies) {
        expect(body['prompt'],contains('Ristorante'));
        expect(body['prompt'],contains('State:'));
        expect(body['reference'],isA<String>());
        expect(body['references'],isNull);
      }
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());language.dispose();
    });
  }


  testWidgets('ordinary legacy review still offers an explicit raw option', (tester) async {
    ComicContinuityReview? accepted;
    await tester.pumpWidget(MaterialApp(home:Builder(builder:(context)=>Scaffold(
      body:TextButton(onPressed:() async {
        accepted=await showDialog<ComicContinuityReview>(context:context,
          builder:(_)=>ComicContinuityEditor(initial:null,
            actions:const ['C1 waits','C1 sits','C1 smiles'],ownerLocation:'Ristorante',
            casts:const [[0],[0],[0]],names:const ['Test'],
            translate:(value)=>value,preflight:(candidate) {}));
      },child:const Text('Open legacy'))))));
    await tester.tap(find.text('Open legacy'));await tester.pumpAndSettle();
    final raw=find.text('Genera senza stato né foto (continuità non verificata)');
    expect(raw,findsOneWidget);
    expect(accepted,isNull);
    await tester.tap(raw);await tester.pumpAndSettle();
    expect(accepted,isNotNull);
    expect(accepted!.plan,isNull);
  });

  testWidgets('French last malformed portrait does not enter cast; explicit retry retains three',
      (tester) async {
    tester.view.physicalSize=const Size(1400,1600);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final language=WorkshopWebLanguage(initialCode:'fr');
    final portrait=(await tester.runAsync(() => _comicPng(480,320)))!;
    // This exact truncated PNG previously passed the signature-only check.
    final broken=Uint8List.fromList(portrait.take(8).toList());
    var portraitCalls=0, storyCalls=0;
    final client=MockClient((request) async {
      if(request.url.path=='/api/cantiere/comic/story') {
        storyCalls++;
        fail('Character retry must not start story inference');
      }
      expect(request.url.path,'/api/cantiere/image/edit');
      final payload=jsonDecode(request.body) as Map;
      expect(payload['comicCanvas'],isNull);
      portraitCalls++;
      return http.Response(jsonEncode({'image':base64Encode(
        portraitCalls==4?broken:portrait)}),200);
    });
    addTearDown(client.close);
    await tester.pumpWidget(MaterialApp(home:WorkshopWebLanguageScope(
      language:language,child:WorkshopWebComicPage(client:client))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Créer de zéro'));await tester.pumpAndSettle();
    Finder field(String label)=>find.byWidgetPredicate((widget)=>
      widget is TextField && widget.decoration?.labelText==label);
    final name=field('Nom (facultatif)');
    final description=field('Apparence du personnage');
    final create=find.byKey(const Key('comic_create_character'));
    Finder cast(String name)=>find.descendant(of:find.byType(ListTile),matching:find.text(name));
    Future<void> tapAwait(int calls) async {
      await tester.ensureVisible(create);
      final ok=await tester.runAsync(() async {
        await tester.tap(create);
        for(var i=0;i<200;i++) {
          await Future<void>.delayed(const Duration(milliseconds:20));
          await tester.pump();
          if(portraitCalls==calls &&
             find.byType(LinearProgressIndicator).evaluate().isEmpty)return true;
        }
        return false;
      });
      expect(ok,isTrue,reason:'Expected closed-fixture character receipt');
      await tester.pumpAndSettle();
    }
    for(var i=1;i<=4;i++) {
      await tester.ensureVisible(name);await tester.enterText(name,'Acteur $i');
      await tester.ensureVisible(description);await tester.enterText(description,'Portrait original');
      await tapAwait(i);
    }
    for(var i=1;i<=3;i++)expect(cast('Acteur $i'),findsOneWidget);
    expect(cast('Acteur 4'),findsNothing);
    expect(find.text('Image IA invalide.'),findsOneWidget);
    expect(tester.widget<TextField>(name).controller!.text,'Acteur 4');
    expect(tester.widget<TextField>(description).controller!.text,'Portrait original');
    expect(tester.widget<FilledButton>(create).onPressed,isNotNull);
    expect(portraitCalls,4);expect(storyCalls,0);
    await tapAwait(5);
    for(var i=1;i<=4;i++)expect(cast('Acteur $i'),findsOneWidget);
    expect(find.text('Image IA invalide.'),findsNothing);
    expect(tester.widget<FilledButton>(create).onPressed,isNull);
    expect(portraitCalls,5);expect(storyCalls,0);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());language.dispose();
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
