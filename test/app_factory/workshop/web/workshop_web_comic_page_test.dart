import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_comic_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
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
    expect(find.text('Chibi'), findsNWidgets(2));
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
    await tester.tap(find.text('12 vignette').last);
    await tester.pumpAndSettle();
    expect(find.text('Crea fumetto (12 vignette)'), findsOneWidget);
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


  testWidgets('a 12-panel comic uses immutable visible references, redraws one panel and exports balloons',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const first = 'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGN4JsYFRwzEcQC3wxBh122ViAAAAABJRU5ErkJggg==';
    const second = 'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGMQkbsHRwzEcQCtoxEBkXLP2wAAAABJRU5ErkJggg==';
    final comicRequests = <Map<String, dynamic>>[];
    final storyRequests = <Map<String, dynamic>>[];
    var portraits = 0;
    Uint8List? exported;
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (request.url.path.endsWith('/story')) {
        storyRequests.add(body);
        return http.Response(jsonEncode({'version':2, 'panels':List.generate(12, (i) => {
          'scene':'At the gate, panel ${i+1}.', 'caption':'Caption ${i+1}', 'dialogue':'Here!',
          'cast': i == 11 ? [2,1] : i.isEven ? [1] : [2],
        })}), 200);
      }
      final prompt = body['prompt'] as String;
      if (!prompt.startsWith('One drawn comic panel.')) {
        return http.Response(jsonEncode({'image': portraits++ == 0 ? first : second}), 200);
      }
      comicRequests.add(body);
      return http.Response(jsonEncode({'image':first}), 200);
    });
    await tester.pumpWidget(MaterialApp(home: WorkshopWebComicPage(
      client:client, onPng:(png) => exported = png,
    )));
    Future<void> tap(Finder finder) async {
      if (finder.evaluate().isEmpty) {
        await tester.scrollUntilVisible(finder, 350, scrollable: find.byType(Scrollable).first);
      }
      await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(finder.hitTestable());
      await tester.pump();
    }
    Future<void> settleWhen(bool Function() finished) async {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!finished() && DateTime.now().isBefore(deadline)) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(finished(), isTrue);
      await tester.pumpAndSettle();
    }
    await tap(find.text('Automatico'));
    final create = find.byKey(const Key('comic_create_character'));
    await tap(create);
    await settleWhen(() => find.text('Personaggio 1').evaluate().isNotEmpty);
    await tap(create);
    await settleWhen(() => find.text('Personaggio 2').evaluate().isNotEmpty);
    final location = find.byKey(const Key('comic_where'));
    await tester.ensureVisible(location);
    await tester.enterText(location, 'In un giardino');
    final event = find.byKey(const Key('comic_event'));
    await tester.ensureVisible(event);
    await tester.enterText(event, 'Aprono un cancello');
    await tap(find.byKey(const ValueKey('comic_story_style_chibi')));
    await tester.pumpAndSettle();
    await tap(find.text('Manga').last);
    await tester.pumpAndSettle();
    await tap(find.byKey(const Key('comic_panel_count')));
    await tester.pumpAndSettle();
    await tap(find.text('12 vignette').last);
    await tester.pumpAndSettle();
    await tap(find.byKey(const Key('comic_generate_story')));
    await settleWhen(() => find.text('Controlla i volti e lo stile prima di scaricare.')
      .evaluate().isNotEmpty);

    expect(storyRequests.single['storyStyle'], 'manga');
    expect(storyRequests.single['panelCount'], 12);
    expect(comicRequests, hasLength(12));
    expect(comicRequests[0]['reference'], comicRequests[2]['reference']);
    expect(comicRequests[0]['reference'], isNot(comicRequests[1]['reference']));
    expect(comicRequests[11]['references'],
      [comicRequests[1]['reference'], comicRequests[0]['reference']]);
    for (final request in comicRequests) {
      expect(request['prompt'], contains('original manga-like comic art'));
      expect(request['prompt'], contains('No extra people'));
      expect(request['prompt'], contains('In un giardino'));
      expect((request['prompt'] as String).length, lessThanOrEqualTo(500));
    }
    final firstBalloon = find.byKey(const ValueKey('comic_balloon_0'));
    if (firstBalloon.evaluate().isEmpty) {
      await tester.scrollUntilVisible(firstBalloon, 350, scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(firstBalloon);
    await tester.pumpAndSettle();
    expect(firstBalloon, findsOneWidget);
    final redraw = find.byKey(const ValueKey('comic_redraw_0'));
    await tap(redraw);
    await settleWhen(() => comicRequests.length == 13 && tester.widget<OutlinedButton>(redraw).enabled);
    expect(storyRequests, hasLength(1));
    expect(comicRequests.last, comicRequests.first);

    final export = find.byKey(const Key('comic_export_png'));
    await tap(export);
    await settleWhen(() => exported != null);
    final data = ByteData.sublistView(exported!);
    expect(data.getUint32(16), 1800);
    expect(data.getUint32(20), 3480);
    final pixels = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(exported!);
      final image = (await codec.getNextFrame()).image;
      try {
        final raw = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return [(100 * image.width + 450) * 4, (423 * image.width + 450) * 4]
            .map((offset) => raw.getUint32(offset)).toList();
      } finally {
        image.dispose();
        codec.dispose();
      }
    });
    expect(pixels, [0xe6160aff, 0xffffffff]);
    expect(tester.takeException(), isNull);
  });
}
