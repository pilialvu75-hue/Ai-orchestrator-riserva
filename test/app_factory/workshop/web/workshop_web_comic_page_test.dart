import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_comic_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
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
    expect(find.byKey(const Key('comic_export_png')), findsNothing);
    expect(requests, 0);
    expect(tester.takeException(), isNull);
  });
}
