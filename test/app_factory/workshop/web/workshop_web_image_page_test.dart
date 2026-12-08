import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_download.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _tinyPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABgAAAAgCAIAAACHPC9vAAAAJ0lEQVR42mOM95ZloAZgYqASGDVo1KBRg0YNGjVo1KBRg0YNGliDAEQsAQd0WJIAAAAAAElFTkSuQmCC');

const _portraitBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAASAAAAIACAIAAACtpSZ8AAAED0lEQVR42u3TQQ0AMAgAsTEfqMEjehFB+LUSLrmozgfc+BKAwcBggMHAYGAwwGBgMDAYYDAwGBgMMBgYDAwGGAwMBgYDDAYGAwwGBgODAQYDg4HBAIOBwcBggMHAYGAwwGBgMDAYYDAwGGAwMBgYDDAYGAwMBhgMDAYGAwwGBgODAQYDg4HBAIOBwQCDgcHAYIDBwGBgMMBgYDAwGGAwMBgYDDAYGAwMBhgMDAYYDAwGBgMMBgYDgwEGA4OBwQCDgcHAYIDBwGBgMMBgYDDAYGAwMBhgMDAYGAwwGBgMDAYYDAwGBgMMBgYDgwEGA4MBBgODgcEAg4HBwGCAwcBgYDDAYGAwMBhgMDAYGAwwGBgMMBgYDAwGGAwMBgYDDAYGA4MBBgODgcEAg4HBwGCAwcBggMHAYGAwwGBgMDAYYDAwGBgMMBgYDAwGGAwMBgYDDAYGAwwGBgODAQYDg4HBAIOBwcBggMHAYGAwwGBgMDAYYDAwGGAwMBgYDDAYGAwMBhgMDAYGAwwGBgODAQYDg4HBAIOBwQCDgcHAYIDBwGBgMMBgYDAwGGAwMBgYDDAYGAwMBhgMDAYYDAwGBgMMBgYDgwEGA4OBwQCDgcHAYIDBwGBgMMBgYDDAYGAwMBhgMDAYGAwwGBgMDAYYDAwGBgMMBgYDgwEGA4MBBgODgcEAg4HBwGCAwcBgYDDAYGAwMBhgMDAYGAwwGBgMDCYBGAwMBhgMDAYGAwwGBgODAQYDg4HBAIOBwcBggMHAYGAwwGBgMMBgYDAwGGAwMBgYDDAYGAwMBhgMDAYGAwwGBgODAQYDgwEGA4OBwQCDgcHAYIDBwGBgMMBgYDAwGGAwMBgYDDAYGAwwGBgMDAYYDAwGBgMMBgYDgwEGA4OBwQCDgcHAYIDBwGCAwcBgYDDAYGAwMBhgMDAYGAwwGBgMDAYYDAwGBgMMBgYDDAYGA4MBBgODgcEAg4HBwGCAwcBgYDDAYGAwMBhgMDAYYDAwGBgMMBgYDAwGGAwMBgYDDAYGA4MBBgODgcEAg4HBAIOBwcBggMHAYGAwwGBgMDAYYDAwGBgMMBgYDAwGGAwMBhgMDAYGAwwGBgODAQYDg4HBAIOBwcBggMHAYGAwwGBgMMBgYDAwGGAwMBgYDDAYGAwMBhgMDAYGAwwGBgODAQYDgwEGA4OBwQCDgcHAYIDBwGBgMMBgYDAwGGAwMBgYDDAYGAwwGBgMDAYYDAwGBgMMBgYDgwEGA4OBwQCDgcHAYIDBwGCAwcBgYDDAYGAwMBhgMDAYGAwwGBgMDAYYDAwGBgMMBgYDDAYGA4MBBgODgcEAg4HBwGCAwcBgYDDAYGAwMBhgMDAYYDAwGBgMMBgYDAwGGAwMBgYDDAYGA4MBGwNY0AT2t48P/gAAAABJRU5ErkJggg==';

void main() {
  testWidgets(
      'S24-sized Image Studio selects 9:16, opens zoom view and saves JPG',
      (tester) async {
    tester.view.physicalSize = const Size(393, 785);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var requests = 0;
    var exportedJpeg = false;
    final client = MockClient((request) async {
      requests++;
      expect(request.url.path, '/api/cantiere/image/studio');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['aspectRatio'], '9:16');
      expect(body['prompt'], 'A brighter toy');
      expect(body['reference'], isA<String>());
      expect(request.headers['x-aivexus-image-request-id'], isNotEmpty);
      return http.Response(jsonEncode({'image': _portraitBase64}), 200);
    });
    final page = WorkshopWebImagePage(
      client: client,
      pickImage: () async => _tinyPng,
      exportImage: (Uint8List png, bool jpeg) async {
        exportedJpeg = jpeg;
        expect(ByteData.sublistView(png).getUint32(16), 288);
        expect(ByteData.sublistView(png).getUint32(20), 512);
      },
    );
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.tap(find.text('Carica fotografia'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modifica generativa'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('studio-image-aspect-ratio')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('9:16 · Verticale').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'A brighter toy');
    await tester.runAsync(() async {
      await tester.tap(find.text('Applica'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Invia e modifica'));
      await tester.pump();
      // Real codec work is asynchronous in both Flutter Test and Chromium.
      for (var i = 0; i < 80; i++) {
        if (find.text('Revisione esportabile').evaluate().isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(requests, 1);
    await tester.drag(find.byType(ListView), const Offset(0, -580));
    await tester.pumpAndSettle();
    expect(find.text('Revisione esportabile'), findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((item) => item.data)
            .join(' | '));
    final open = find.text('Apri a schermo intero');
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    final transform = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!;
    expect(transform.value.getMaxScaleOnAxis(), 1);
    await tester.tap(find.byTooltip('Ingrandisci'));
    await tester.pumpAndSettle();
    expect(transform.value.getMaxScaleOnAxis(), closeTo(1.5, 0.0001));
    await tester.tap(find.byTooltip('Adatta allo schermo'));
    await tester.pumpAndSettle();
    expect(transform.value.getMaxScaleOnAxis(), 1);
    final center = tester.getCenter(find.byType(InteractiveViewer));
    final left = await tester.createGesture(pointer: 1);
    final right = await tester.createGesture(pointer: 2);
    await left.down(center - const Offset(45, 0));
    await right.down(center + const Offset(45, 0));
    await tester.pump();
    await left.moveTo(center - const Offset(92, 0));
    await right.moveTo(center + const Offset(92, 0));
    await tester.pump();
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));
    await tester.tap(find.byTooltip('Chiudi anteprima'));
    await tester.pumpAndSettle();
    final format = find.byKey(const ValueKey('studio-image-download-format'));
    await tester.ensureVisible(format);
    await tester.tap(format);
    await tester.pumpAndSettle();
    await tester.tap(find.text('JPG').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Scarica JPG'));
    await tester.tap(find.text('Scarica JPG'));
    await tester.pumpAndSettle();
    expect(exportedJpeg, true);
    expect(requests, 1);
    expect(tester.takeException(), isNull);
  });

  test(
      'browser JPEG export encodes true JPEG bytes without uploading the image',
      () async {
    final jpeg = await encodeWorkshopJpeg(base64Decode(_portraitBase64));
    expect(jpeg.take(2), [0xff, 0xd8]);
    expect(jpeg.skip(jpeg.length - 2), [0xff, 0xd9]);
  }, skip: !kIsWeb);
}
