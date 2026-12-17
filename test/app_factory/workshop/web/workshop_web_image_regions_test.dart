import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_local_edit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<Uint8List> _solid(int w, int h, Color color, {bool foreground = false}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder)..drawColor(color, BlendMode.src);
  if (foreground) {
    canvas.drawRect(const Rect.fromLTWH(20, 18, 24, 28),
        Paint()..color = const Color(0xff824231));
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<void> _until(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 160; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    if (target.evaluate().isNotEmpty) return;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
  }
  expect(target, findsOneWidget);
}

void main() {
  testWidgets('a local suggestion requires region review and separate consent',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const background = Color(0xfff0f0f0);
    final original = (await tester.runAsync(
        () => _solid(64, 64, background, foreground: true)))!;
    const side = ImageStudioLocalEdit.canvasSide;
    final edited =
        (await tester.runAsync(() => _solid(side, side, const Color(0xff0044dd))))!;
    var requests = 0;
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebImagePage(
        loadPhoto: () async => original,
        makeCloudClient: () => MockClient((request) async {
          requests++;
          return http.Response(jsonEncode({'image': base64Encode(edited)}), 200);
        }),
      ),
    ));
    await tester.tap(find.text('Carica fotografia'));
    await _until(tester, find.text('Modifica generativa'));
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Make the main subject blue');
    await tester.tap(find.text('Applica'));
    await _until(tester, find.text('Zona proposta'));
    expect(requests, 0);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Conferma zone'));
    await _until(tester, find.text('Rivedi le zone selezionate'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(requests, 0);

    // Reusing a region proposed for a different instruction is not allowed.
    await tester.enterText(find.byType(TextField), 'Make the shirt red');
    await tester.pump();
    await tester.tap(find.text('Applica'));
    await _until(tester, find.text('Indica almeno una zona da modificare.'));
    expect(requests, 0);

    await tester.enterText(find.byType(TextField), 'Make the main subject blue');
    await tester.tap(find.text('Applica'));
    await _until(tester, find.text('Zona proposta'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Conferma zone'));
    await _until(tester, find.text('Rivedi le zone selezionate'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Applica'));
    await _until(tester, find.text('Invia e modifica'));
    expect(requests, 0);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Invia e modifica'));
    await _until(tester, find.text('Risultato da verificare'));
    await tester.ensureVisible(find.text('Usa risultato'));
    await tester.tap(find.text('Usa risultato'));
    await _until(tester, find.text('Revisione esportabile'));
    expect(requests, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone-size Studio edits only selected areas and fails closed on wrong framing', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const originalColor = Color(0xff824231);
    const editColor = Color(0xff0044dd);
    final original = (await tester.runAsync(() => _solid(12, 6, originalColor)))!;
    const side = ImageStudioLocalEdit.canvasSide;
    final edited = (await tester.runAsync(() => _solid(side, side, editColor)))!;
    var requests = 0;
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebImagePage(
        loadPhoto: () async => original,
        makeCloudClient: () => MockClient((request) async {
          expect(request.url.path, '/api/cantiere/image/studio');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['prompt'], 'Cambia due aree in blu');
          expect(base64Decode(body['reference'] as String), isNotEmpty);
          requests++;
          return http.Response(jsonEncode({'image':base64Encode(requests == 1 ? original : edited)}), 200);
        }),
      ),
    ));
    await tester.tap(find.text('Carica fotografia'));
    await _until(tester, find.text('Modifica generativa'));
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Cambia due aree in blu');
    await tester.tap(find.text('Applica'));
    await _until(tester, find.text('Indica almeno una zona da modificare.'));
    expect(requests, 0);

    await tester.tap(find.text('Indica le zone'));
    final area = find.byKey(const ValueKey('image-region-hit-area'));
    await _until(tester, area);
    await tester.pump(const Duration(milliseconds: 350));
    final initial = tester.getRect(area);
    await tester.tap(find.byTooltip('Ingrandisci anteprima'));
    await tester.pump();
    expect(tester.getRect(area).width, greaterThan(initial.width * 1.5));
    await tester.tap(find.byTooltip('Ripristina dimensione'));
    await tester.pump();
    final r = tester.getRect(area);
    expect(r.width, closeTo(initial.width, 0.1));
    Future<void> tapArea(Offset point) async {
      final current = tester.getRect(area);
      await tester.tapAt(current.topLeft + Offset(point.dx * current.width, point.dy * current.height));
      await tester.pump();
    }
    await tapArea(const Offset(.08,.08));
    await tapArea(const Offset(.32,.43));
    await tester.tap(find.text('Ovale'));
    await tester.pump();
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Ovale')).selected, isTrue);
    await tapArea(const Offset(.66,.62));
    await tapArea(const Offset(.94,.94));
    await tester.tap(find.text('Conferma zone'));
    await _until(tester, find.text('Rivedi le zone selezionate'));
    await tester.pump(const Duration(milliseconds: 350));

    Future<void> approve() async {
      await tester.tap(find.text('Applica'));
      await _until(tester, find.text('Invia e modifica'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Invia e modifica'));
    }

    await approve();
    await _until(tester, find.text('Risultato non allineato: la foto non è stata modificata.'));
    expect(requests, 1);
    expect(find.text('Revisione esportabile'), findsNothing);
    await approve();
    await _until(tester, find.text('Risultato da verificare'));
    await tester.ensureVisible(find.text('Usa risultato'));
    await tester.tap(find.text('Usa risultato'));
    await _until(tester, find.text('Revisione esportabile'));
    expect(requests, 2);
    final image = tester.widget<Image>(find.byType(Image).last).image as MemoryImage;
    final pixels = (await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(image.bytes);
      final frame = (await codec.getNextFrame()).image;
      try {
        expect((frame.width, frame.height), (12, 6));
        final bytes = (await frame.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
      } finally {
        frame.dispose();
        codec.dispose();
      }
    }))!;
    List<int> at(int x, int y) => pixels.sublist((y * 12 + x) * 4, (y * 12 + x) * 4 + 4);
    expect(at(1, 1), [0, 68, 221, 255]);
    expect(at(10, 4), [0, 68, 221, 255]);
    expect(at(5, 2), [130, 66, 49, 255]);
    expect(tester.takeException(), isNull);
  });
}
