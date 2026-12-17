import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_viewer.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  testWidgets(
      'phone preview zooms locally and closes without changing the project',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final language = WorkshopWebLanguage(initialCode: 'fr');
    addTearDown(language.dispose);
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebLanguageScope(
        language: language,
        child: WorkshopWebImagePage(
          capturePhoto: () async => XFile.fromData(png, mimeType: 'image/png'),
        ),
      ),
    ));
    final open = find.text('Agrandir la photo');
    expect(open, findsNothing);
    await tester.runAsync(() async {
      await tester.tap(find.text('Prendre une photo'));
      await tester.pump();
      // Chrome reads a real Blob asynchronously; allow its FileReader event.
      for (var i = 0; i < 80; i++) {
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(open, 220,
        scrollable: find.byType(Scrollable).first);
    expect(open, findsOneWidget);
    await tester.tap(open);
    await tester.pumpAndSettle();

    final viewer = find.byType(InteractiveViewer);
    expect(viewer, findsOneWidget);
    expect(find.text('Photo originale'), findsOneWidget);
    final transform =
        tester.widget<InteractiveViewer>(viewer).transformationController!;
    expect(transform.value.getMaxScaleOnAxis(), 1);
    final increase = find.byTooltip('Agrandir');
    for (var i = 0; i < 5; i++) {
      await tester.tap(increase);
      await tester.pump();
      if (transform.value.getMaxScaleOnAxis() == 5) break;
    }
    expect(transform.value.getMaxScaleOnAxis(), 5);
    expect(
        tester
            .widget<IconButton>(
                find.ancestor(of: increase, matching: find.byType(IconButton)))
            .onPressed,
        isNull);
    await tester.tap(find.byTooltip('Réduire le zoom'));
    await tester.pump();
    expect(transform.value.getMaxScaleOnAxis(), lessThan(5));
    await tester.tap(find.byTooltip('Réinitialiser le zoom'));
    await tester.pump();
    expect(transform.value.getMaxScaleOnAxis(), 1);
    final center = tester.getCenter(viewer);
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
    await tester.tap(find.byTooltip('Fermer l’aperçu'));
    await tester.pumpAndSettle();
    expect(viewer, findsNothing);
    expect(open, findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('comparison switches bytes without changing the zoom',
      (tester) async {
    final original = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final revision = Uint8List.fromList(original);
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebImageViewer(
        original: original,
        revision: revision,
        showOriginal: false,
        translate: (text) => text,
      ),
    ));
    final viewer = find.byType(InteractiveViewer);
    final transform =
        tester.widget<InteractiveViewer>(viewer).transformationController!;
    Uint8List shownBytes() =>
        (tester.widget<Image>(find.byType(Image)).image as MemoryImage).bytes;
    expect(identical(shownBytes(), revision), isTrue);
    await tester.tap(find.byTooltip('Aumenta zoom'));
    await tester.pump();
    expect(transform.value.getMaxScaleOnAxis(), 1.5);
    await tester.tap(find.text('Mostra originale'));
    await tester.pumpAndSettle();
    expect(find.text('Foto originale'), findsOneWidget);
    expect(identical(shownBytes(), original), isTrue);
    expect(transform.value.getMaxScaleOnAxis(), 1.5);
    await tester.tap(find.text('Mostra modifica'));
    await tester.pumpAndSettle();
    expect(identical(shownBytes(), revision), isTrue);
  });
}
