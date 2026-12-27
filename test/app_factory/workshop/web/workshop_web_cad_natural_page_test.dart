import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cad_preview_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:url_launcher/link.dart';

void main() {
  for (final brief in [
    'Riproduci la statuetta da fotografia del Getty Museum, Roma o Virtus, altezza originale 331 mm.',
    'Crea la statuetta da più foto',
    'Parti da una fotografia',
    'Reconstitue la figurine à partir de plusieurs photos',
    'Create a sculpture from a photo',
  ]) {
    testWidgets('local photo draft: $brief', (tester) async {
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        return http.Response('{}', 500);
      });
      await tester.pumpWidget(MaterialApp(home: WorkshopWebCadPreviewPage(
        client: client, projectId: 'photo', title: 'Statuetta',
        description: brief,
        startOnOpen: true,
      )));
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(find.text('Statuetta'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  }

  testWidgets('a new ball project goes straight to the indispensable question', (tester) async {
    final requests = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        expect(request.url.path, '/api/cantiere/cad/revision');
        expect(request.url.queryParameters['file'], 'history');
        return http.Response('{"ok":true,"revisions":[]}', 200);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      requests.add(body);
      expect(request.url.path, '/api/cantiere/cad/job');
      final reply = switch (body['action']) {
        'natural_brief_capability' => {'ok':true, 'enabled':true},
        'natural_brief' when body['followUp'] == null => {
          'brief': {'state':'clarify', 'question':'Qual è il diametro?'},
        },
        _ => {'brief': {'state':'draft', 'assumptions':<String>[], 'geometry':'{"version":1,"shape":{"op":"sphere","diameter":40}}'}},
      };
      return http.Response.bytes(utf8.encode(jsonEncode(reply)), 200);
    });
    await tester.pumpWidget(MaterialApp(home: WorkshopWebCadPreviewPage(
      client:client, projectId:'ball', title:'Pallone', description:'Crea un pallone pieno',
      startOnOpen:true,
    )));
    await tester.pumpAndSettle();
    expect(find.text('Pallone'), findsOneWidget);
    expect(find.text('Crea un pallone pieno'), findsOneWidget);
    expect(find.text('Qual è il diametro?'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), '40 mm');
    await tester.tap(find.text('Rispondi'));
    await tester.pumpAndSettle();
    expect(requests.length, 3);
    expect(requests.last, {'action':'natural_brief', 'description':'Crea un pallone pieno',
      'locale':'it', 'followUp':'40 mm'});
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Bozza proposta. Non è stato generato alcun STL.'), findsOneWidget);
  });

  testWidgets('complete vase dimensions do not create an extra form', (tester) async {
    const description = 'Vaso alto 80 mm, diametro 40 alla base e 60 alla bocca, fondo 4 mm';
    final requests = <String>[];
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        expect(request.url.path, '/api/cantiere/cad/revision');
        expect(request.url.queryParameters['file'], 'history');
        return http.Response('{"ok":true,"revisions":[]}', 200);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      requests.add(body['action'] as String);
      if (body['action'] == 'natural_brief_capability') {
        return http.Response('{"ok":true,"enabled":true}', 200);
      }
      expect(body['description'], description);
      return http.Response('{"brief":{"state":"draft","assumptions":[]}}', 200);
    });
    await tester.pumpWidget(MaterialApp(home: WorkshopWebCadPreviewPage(
      client:client, projectId:'vase', title:'Vaso', description:description,
    )));
    await tester.pumpAndSettle();
    expect(requests, ['natural_brief_capability']);
    await tester.tap(find.text('Prepara proposta'));
    await tester.pumpAndSettle();
    expect(requests, ['natural_brief_capability', 'natural_brief']);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('a proposed phone fit links to its manufacturer evidence', (tester) async {
    const source = 'https://support.apple.com/en-us/111831';
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        expect(request.url.path, '/api/cantiere/cad/revision');
        expect(request.url.queryParameters['file'], 'history');
        return http.Response('{"ok":true,"revisions":[]}', 200);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['action'] == 'natural_brief_capability') {
        return http.Response('{"ok":true,"enabled":true}', 200);
      }
      return http.Response(jsonEncode({'brief': {
        'state':'draft', 'assumptions':<String>[],
        'phoneDimensions':{'width':71.6, 'depth':7.8, 'source':source},
      }}), 200);
    });
    await tester.pumpWidget(MaterialApp(home: WorkshopWebCadPreviewPage(
      client:client, projectId:'holder', description:'Supporto per iPhone 15',
      startOnOpen:true,
    )));
    await tester.pumpAndSettle();
    expect(find.text('71.6 × 7.8 mm'), findsOneWidget);
    expect(find.text('Misure disponibili, inserimento non verificato.'), findsOneWidget);
    expect(tester.widget<Link>(find.byType(Link)).uri, Uri.parse(source));
    expect(find.byType(TextField), findsNothing);
  });
  testWidgets('French narrow view asks for case dimensions without the box wizard', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const description = 'Un socle pour mon téléphone Galaxy S24 FE avec une housse, avec une fente sur toute la largeur';
    const question = 'Quelle est la largeur et l’épaisseur du téléphone en millimètres, avec la coque si vous en utilisez une ?';
    final requests = <Map<String, dynamic>>[];
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        expect(request.url.path, '/api/cantiere/cad/revision');
        expect(request.url.queryParameters['file'], 'history');
        return http.Response('{"ok":true,"revisions":[]}', 200);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      requests.add(body);
      final reply = switch (body['action']) {
        'natural_brief_capability' => {'ok':true, 'enabled':true},
        'natural_brief' when body['followUp'] == null => {
          'brief': {'state':'clarify', 'question':question},
        },
        _ => {'brief': {'state':'draft', 'assumptions':<String>[],
          'phoneDimensions':{'width':80, 'depth':11, 'kind':'measured'},
          'phoneFit':{'state':'opening_checked','openingMm':[81,12]},
        }},
      };
      return http.Response.bytes(utf8.encode(jsonEncode(reply)), 200);
    });
    final language = WorkshopWebLanguage(initialCode:'fr');
    addTearDown(language.dispose);
    await tester.pumpWidget(WorkshopWebLanguageScope(language:language, child:MaterialApp(
      home: WorkshopWebCadPreviewPage(
        client:client, projectId:'holder-fr', title:'Socle', description:description, startOnOpen:true,
      ),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Socle'), findsOneWidget);
    expect(find.text(description), findsOneWidget);
    expect(find.text(question), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Rispondi'), findsNothing);
    expect(find.textContaining('Boîte ouverte'), findsNothing);
    await tester.enterText(find.byType(TextField), 'largeur 80 mm, épaisseur 11 mm');
    await tester.ensureVisible(find.text('Répondre'));
    await tester.tap(find.text('Répondre'));
    await tester.pumpAndSettle();
    expect(requests.length, 3);
    expect(requests.last, {'action':'natural_brief', 'description':description,
      'locale':'fr', 'followUp':'largeur 80 mm, épaisseur 11 mm'});
    expect(find.text('Ouverture vérifiée dans le dessin: 81 × 12 mm'), findsOneWidget);
    expect(find.text('Brouillon proposé. Aucun STL n’a été généré.'), findsOneWidget);
    expect(find.text('Fonte delle misure'), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

}
