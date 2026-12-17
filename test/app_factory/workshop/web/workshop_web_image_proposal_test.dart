import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  testWidgets(
      'a generated proposal must be accepted before it becomes exportable',
      (tester) async {
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    const unrelatedResult =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4rxEFAAOrAYKTNZGsAAAAAElFTkSuQmCC';
    var calls = 0;
    final references = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebImagePage(
        capturePhoto: () async =>
            XFile.fromData(base64Decode(png), mimeType: 'image/png'),
        makeCloudClient: () => MockClient((request) async {
          calls++;
          expect(request.url.path, '/api/cantiere/image/studio');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['prompt'], 'Cambia lo stile del ritratto');
          references.add(body['reference'] as String);
          return http.Response(jsonEncode({'image': unrelatedResult}), 200);
        }),
      ),
    ));
    await tester.tap(find.text('Scatta una foto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modifica generativa'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modifica tutta la foto'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byType(TextField), 'Cambia lo stile del ritratto');

    final apply = find.widgetWithText(FilledButton, 'Applica');
    Future<void> prepare() async {
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Invia e modifica'));
        await tester.pump();
        for (var i = 0; i < 80; i++) {
          if (find.text('Risultato da verificare').evaluate().isNotEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('Risultato da verificare'), findsOneWidget);
      expect(find.text('Scarica PNG'), findsNothing);
      expect(tester.widget<FilledButton>(apply).onPressed, isNull);
    }

    await prepare();
    expect(calls, 1);
    await tester.tap(find.text('Scarta risultato'));
    await tester.pumpAndSettle();
    expect(find.text('Risultato da verificare'), findsNothing);
    expect(tester.widget<FilledButton>(apply).onPressed, isNotNull);
    expect(calls, 1);

    await prepare();
    expect(calls, 2);
    expect(references.first, references.last,
        reason: 'Rejected result must not become the next source.');
    await tester.tap(find.text('Usa risultato'));
    await tester.pumpAndSettle();
    expect(find.text('Risultato da verificare'), findsNothing);
    final download = find.text('Scarica PNG');
    await tester.scrollUntilVisible(download, 300,
        scrollable: find.byType(Scrollable).first);
    expect(download, findsOneWidget);
    expect(calls, 2);
  });
}
