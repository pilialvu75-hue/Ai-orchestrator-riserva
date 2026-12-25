import 'dart:typed_data';
import 'dart:convert';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_comic_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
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
