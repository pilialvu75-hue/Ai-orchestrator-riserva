import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  testWidgets('camera previews locally, and cancelling preserves the photo',
      (tester) async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebImagePage(
        capturePhoto: () async =>
            calls++ == 0 ? XFile.fromData(png, mimeType: 'image/png') : null,
      ),
    ));
    final camera = find.text('Scatta una foto');
    expect(camera, findsOneWidget);
    expect(find.text('Scegli dalla galleria'), findsOneWidget);
    expect(find.byType(Image), findsNothing);

    await tester.tap(camera);
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Anteprima non disponibile.'), findsNothing);
    expect(find.text('Elaborare la foto con Cloudflare?'), findsNothing);

    await tester.tap(camera);
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('unavailable camera leaves the gallery enabled', (tester) async {
    final language = WorkshopWebLanguage(initialCode: 'fr');
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebLanguageScope(
        language: language,
        child: WorkshopWebImagePage(
          capturePhoto: () async => throw StateError('unavailable'),
        ),
      ),
    ));
    final shutter = find.text('Prendre une photo');
    final gallery = find.widgetWithText(TextButton, 'Choisir dans la galerie');
    await tester.tap(shutter);
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Appareil photo indisponible. Vous pouvez choisir une photo dans la galerie.',
      ),
      findsOneWidget,
    );
    expect(tester.widget<TextButton>(gallery).onPressed, isNotNull);
  });
}
