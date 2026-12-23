import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_ai_coder_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _owner = <String, Object>{'ok': true, 'role': 'owner', 'canUseStudio': true};

void main() {
  test('Web entry and drawer require owner; backend has not been wired', () {
    final entry = File('lib/web_main.dart').readAsStringSync().replaceAll('\r\n', '\n');
    final page = File('lib/app_factory/workshop/web/workshop_web_ai_coder_page.dart').readAsStringSync();
    expect(entry, contains("initialCoderPage: access.owner && Uri.base.queryParameters['view'] == 'ai-coder'"));
    expect(entry, contains('if (widget.initialCoderPage && widget.projectStorage.accountScope == null)'));
    expect(entry, contains('if (widget.projectStorage.accountScope != null) return;'));
    expect(entry, contains("if (widget.projectStorage.accountScope == null)\n                ListTile(\n                  key: const Key('web_drawer_ai_coder')"));
    expect(page, contains("data['role'] == 'owner'"));
    expect(page, isNot(contains('.post(')));
    expect(page, isNot(contains('api.github.com')));
  });

  testWidgets('Owner prepares local drafts, never sends and only opens fixed public links', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final requests = <http.Request>[];
    final opened = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode(_owner), 200);
    });
    await tester.pumpWidget(MaterialApp(home: WorkshopWebAiCoderPage(
      accessClient: client,
      openLink: (uri) async { opened.add(uri); return true; },
    )));
    await tester.pumpAndSettle();
    final submit = find.byKey(const Key('ai_coder_submit'));
    expect(find.text('Invio automatico non configurato'), findsOneWidget);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    final prompt = find.byKey(const Key('ai_coder_prompt'));
    final draft = find.byKey(const Key('ai_coder_prepare_draft'));
    await tester.enterText(prompt, 'Richiesta generica privata: non inviare');
    await tester.tap(draft);
    await tester.pumpAndSettle();
    expect(find.text('Richiesta generica privata: non inviare'), findsOneWidget);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(requests, hasLength(1));
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '/api/cantiere/access/status');
    expect(requests.single.body, isEmpty);
    await tester.tap(find.byKey(const Key('ai_coder_repository')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Altri repository (non collegati)').last);
    await tester.pumpAndSettle();
    expect(find.text('Apri issue GitHub'), findsNothing);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.tap(find.byKey(const Key('ai_coder_repository')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(WorkshopWebAiCoderPage.pilotRepository).last);
    await tester.pumpAndSettle();
    final issue = find.text('Apri issue GitHub');
    await tester.scrollUntilVisible(issue, 180, scrollable: find.byType(Scrollable).first);
    await tester.tap(issue);
    await tester.pumpAndSettle();
    expect(opened, <Uri>[Uri.parse(WorkshopWebAiCoderPage.pilotIssue)]);
    expect(requests, hasLength(1));
  });

  testWidgets('Savings default, Power switch and immutable local draft modes', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(jsonEncode(_owner), 200);
    });
    await tester.pumpWidget(MaterialApp(home: WorkshopWebAiCoderPage(accessClient: client)));
    await tester.pumpAndSettle();
    final savings = find.byKey(const Key('ai_coder_mode_savings'));
    final power = find.byKey(const Key('ai_coder_mode_power'));
    final description = find.byKey(const Key('ai_coder_mode_description'));
    final submit = find.byKey(const Key('ai_coder_submit'));
    expect(tester.widget<ChoiceChip>(savings).selected, isTrue);
    expect(tester.widget<ChoiceChip>(power).selected, isFalse);
    expect(tester.widget<Text>(description).data, startsWith('Prima Gemini'));
    final prompt = find.byKey(const Key('ai_coder_prompt'));
    final draft = find.byKey(const Key('ai_coder_prepare_draft'));
    final outerScroll = find.byType(Scrollable).first;

    // ListView lays out descendants lazily. Scroll before interacting and
    // assert each saved mode within its own draft tile, not merely among the
    // widgets that happen to be built in the current viewport.
    Future<void> reveal(Finder target, double delta) async {
      await tester.scrollUntilVisible(target, delta, scrollable: outerScroll);
      await tester.pumpAndSettle();
    }

    Future<void> save(String text) async {
      await reveal(prompt, 160);
      await tester.enterText(prompt, text);
      await reveal(draft, 160);
      expect(tester.widget<OutlinedButton>(draft).onPressed, isNotNull);
      await tester.tap(draft);
      await tester.pumpAndSettle();
      expect(tester.widget<OutlinedButton>(draft).onPressed, isNull);
    }

    Future<void> expectDraft(String text, String mode) async {
      final title = find.text(text);
      await reveal(title, 160);
      final tile = find.ancestor(of: title, matching: find.byType(ListTile));
      expect(tile, findsOneWidget);
      expect(find.descendant(
        of: tile,
        matching: find.text('${WorkshopWebAiCoderPage.pilotRepository} · $mode'),
      ), findsOneWidget);
    }

    await save('Bozza modalità risparmio');
    await reveal(power, -160);
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(savings).selected, isFalse);
    expect(tester.widget<ChoiceChip>(power).selected, isTrue);
    expect(tester.widget<Text>(description).data, startsWith('Prima Copilot'));
    await save('Bozza modalità potenza');
    await reveal(savings, -160);
    await tester.tap(savings);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(savings).selected, isTrue);
    // Newest draft is first; check both individually after switching back.
    await expectDraft('Bozza modalità potenza', 'Potenza');
    await expectDraft('Bozza modalità risparmio', 'Risparmio');
    await reveal(submit, -160);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    expect(requests, hasLength(1));

    // Reopening creates a new page session, not a stored user preference.
    await tester.pumpWidget(MaterialApp(home: WorkshopWebAiCoderPage(
      key: const ValueKey('reopened'), accessClient: client,
    )));
    await tester.pumpAndSettle();
    await reveal(savings, -160);
    expect(tester.widget<ChoiceChip>(savings).selected, isTrue);
    // The empty-list message must be visible, not just absence of offscreen text.
    await reveal(find.text('Nessuna bozza.'), 160);
    expect(find.text('Nessuna bozza.'), findsOneWidget);
    expect(find.text('Bozza modalità potenza'), findsNothing);
    expect(find.text('Bozza modalità risparmio'), findsNothing);
    expect(requests, hasLength(2));
    expect(requests.every((request) => request.method == 'GET' && request.body.isEmpty), isTrue);
  });

  test('Mode labels and conditional route descriptions are translated', () {
    for (final (code, savings, power) in [
      ('fr', 'Économie', 'Puissance'), ('en', 'Economy', 'Power'), ('es', 'Ahorro', 'Potencia'),
    ]) {
      final language = WorkshopWebLanguage(initialCode: code);
      expect(language.text('Risparmio'), savings);
      expect(language.text('Potenza'), power);
      const description = 'Prima Copilot se la quota e il tetto autorizzato lo consentono. Poi Gemini, Nemotron e altre rotte gratuite verificate.';
      expect(language.text(description), isNot(description));
    }
  });

  testWidgets('Mobile layout remains scrollable and submission disabled', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final language = WorkshopWebLanguage(initialCode: 'it');
    final client = MockClient((_) async => http.Response(jsonEncode(_owner), 200));
    await tester.pumpWidget(MaterialApp(home: WorkshopWebLanguageScope(language: language,
      child: WorkshopWebAiCoderPage(accessClient: client))));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final power = find.byKey(const Key('ai_coder_mode_power'));
    await tester.scrollUntilVisible(power, 160, scrollable: find.byType(Scrollable).first);
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(power).selected, isTrue);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.byKey(const Key('ai_coder_submit')), 200, scrollable: find.byType(Scrollable).first);
    expect(tester.widget<FilledButton>(find.byKey(const Key('ai_coder_submit'))).onPressed, isNull);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Apri issue GitHub'), 220, scrollable: find.byType(Scrollable).first);
    expect(tester.takeException(), isNull);
    await language.select('fr');
    await tester.pumpAndSettle();
    expect(find.text('Ouvrir le ticket GitHub'), findsOneWidget);
  });

  for (final (label, status, body) in [
    ('invited client', 200, '{"ok":true,"role":"client","canUseStudio":true}'),
    ('uninvited', 200, '{"ok":true,"role":"owner","canUseStudio":false}'),
    ('unauthenticated', 401, '{}'),
    ('malformed', 200, 'not json'),
  ]) {
    testWidgets('$label cannot access prompt or repository', (tester) async {
      final client = MockClient((_) async => http.Response(body, status));
      await tester.pumpWidget(MaterialApp(home: WorkshopWebAiCoderPage(accessClient: client)));
      await tester.pumpAndSettle();
      expect(find.text('Accesso riservato al proprietario.'), findsOneWidget);
      expect(find.byKey(const Key('ai_coder_mode_savings')), findsNothing);
      expect(find.byKey(const Key('ai_coder_mode_power')), findsNothing);
      expect(find.byKey(const Key('ai_coder_prompt')), findsNothing);
      expect(find.byKey(const Key('ai_coder_repository')), findsNothing);
      expect(find.byKey(const Key('ai_coder_submit')), findsNothing);
    });
  }
}
