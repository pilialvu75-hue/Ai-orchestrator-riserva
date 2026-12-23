import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_ai_coder_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_ai_coder_bridge.dart';

const _owner = <String, Object>{'ok': true, 'role': 'owner', 'canUseStudio': true};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('Web entry and drawer require owner; generic prompt path remains disabled', () {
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
    expect(requests, hasLength(2));
    expect(requests.first.method, 'GET');
    expect(requests.first.url.path, '/api/cantiere/access/status');
    expect(requests.first.body, isEmpty);
    expect(requests.last.url.queryParameters, {'capability':'1'});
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
    expect(requests, hasLength(2));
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
    expect(requests, hasLength(2));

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
    expect(requests, hasLength(4));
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
  testWidgets('Only fixed synthetic command after explicit preview; unknown POST retains receipt', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280,1100));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final requests=<http.Request>[];
    http.Response json(Object data,int code)=>http.Response(jsonEncode(data),code,headers:{'content-type':'application/json'});
    final client=MockClient((request) async {
      requests.add(request);
      if(request.url.path=='/api/cantiere/access/status') return json(_owner,200);
      if(request.url.queryParameters['capability']=='1') return json({'version':1,'ok':true,'task':aiCoderTask,'ready':true},200);
      if(request.method=='POST') return json({'version':1,'ok':false,'error':'dispatch_outcome_unavailable'},503);
      return json({'version':1,'ok':false,'error':'job_not_found'},404);
    });
    await tester.pumpWidget(MaterialApp(home:WorkshopWebAiCoderPage(accessClient:client)));
    await tester.pumpAndSettle();
    final prompt=find.byKey(const Key('ai_coder_prompt'));
    await tester.enterText(prompt,'Private draft not transmitted');
    final power=find.byKey(const Key('ai_coder_mode_power'));
    await tester.ensureVisible(power);
    await tester.pumpAndSettle();
    await tester.tap(power.hitTestable());
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(power).selected,isTrue);
    final pilotSubmit=find.byKey(const Key('ai_coder_pilot_submit'));
    await tester.scrollUntilVisible(pilotSubmit,160,scrollable:find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(pilotSubmit);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(pilotSubmit).onPressed,isNotNull);
    await tester.tap(pilotSubmit.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text(aiCoderPowerCommand),findsOneWidget);
    expect(requests.where((r)=>r.method=='POST'),isEmpty);
    await tester.tap(find.text('Annulla').last);
    await tester.pumpAndSettle();
    expect(requests.where((r)=>r.method=='POST'),isEmpty);
    await tester.tap(pilotSubmit.hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ai_coder_confirm_pilot')));
    await tester.pumpAndSettle();
    final post=requests.where((r)=>r.method=='POST').single;
    final data=jsonDecode(post.body) as Map<String,dynamic>;
    expect(data.keys.toSet(),{'requestId','mode','task','command'});
    expect(data['mode'],'power');
    expect(data['command'],aiCoderCommand);
    expect(post.body,isNot(contains('Private draft')));
    expect(tester.widget<FilledButton>(pilotSubmit).onPressed,isNull);
    final prefs=await SharedPreferences.getInstance();
    expect(prefs.getString(AiCoderReceiptStore.key),contains(data['requestId']));
    expect(prefs.getString(AiCoderReceiptStore.key),isNot(contains('Private draft')));
    await tester.pumpWidget(MaterialApp(home:WorkshopWebAiCoderPage(key:const ValueKey('reopen-receipt'),accessClient:client)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(pilotSubmit,180,scrollable:find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(pilotSubmit).onPressed,isNull);
    expect(requests.where((r)=>r.method=='POST'),hasLength(1));
    expect(requests.any((r)=>r.url.queryParameters['requestId']==data['requestId']),isTrue);
  });

  test('receipt reserve never overwrites unknown outcome; only verified job can close', () async {
    final store=AiCoderReceiptStore();
    final receipt=await store.reserve('savings');
    await expectLater(store.reserve('power'),throwsStateError);
    final replay=await store.reserve('savings',retry:receipt);
    expect(replay.requestId,receipt.requestId);
    final job=AiCoderJob.parse({
      'version':1,'ok':true,'task':aiCoderTask,'mode':'savings','requestId':receipt.requestId,
      'jobId':'12345678-1234-4123-8123-123456789abc','state':'comment_submitted','workflowStatus':'not_verified',
      'githubCommentId':17,'githubCommentUrl':'$aiCoderIssue#issuecomment-17',
    },receipt);
    expect(job.commentUrl,'$aiCoderIssue#issuecomment-17');
    await store.clearConfirmed(receipt,job);
    expect(await store.load(),isNull);
  });
  testWidgets('Owner revoked during explicit confirmation never reserves or posts', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280,1400));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    var owner=true;
    final requests=<http.Request>[];
    http.Response json(Object data,int code)=>http.Response(jsonEncode(data),code,headers:{'content-type':'application/json'});
    final client=MockClient((request) async {
      requests.add(request);
      if(request.url.path=='/api/cantiere/access/status') return owner?json(_owner,200):json({'ok':false},403);
      if(request.url.queryParameters['capability']=='1') return json({'version':1,'ok':true,'task':aiCoderTask,'ready':true},200);
      throw StateError('Unexpected request');
    });
    await tester.pumpWidget(MaterialApp(home:WorkshopWebAiCoderPage(accessClient:client)));
    await tester.pumpAndSettle();
    final button=find.byKey(const Key('ai_coder_pilot_submit'));
    await tester.scrollUntilVisible(button,160,scrollable:find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button.hitTestable());
    await tester.pumpAndSettle();
    owner=false;
    await tester.tap(find.byKey(const Key('ai_coder_confirm_pilot')));
    await tester.pumpAndSettle();
    expect(find.text('Accesso riservato al proprietario.'),findsOneWidget);
    expect(requests.where((r)=>r.method=='POST'),isEmpty);
    expect((await SharedPreferences.getInstance()).getString(AiCoderReceiptStore.key),isNull);
  });

  test('Concurrent receipt owners cannot reserve two fresh IDs', () async {
    final results=await Future.wait([
      for (final mode in ['savings','power'])
        () async {
          try { return await AiCoderReceiptStore().reserve(mode); }
          on StateError { return null; }
        }(),
    ]);
    final accepted=results.whereType<AiCoderPending>().toList();
    expect(accepted,hasLength(1));
    expect((await AiCoderReceiptStore().load())?.requestId,accepted.single.requestId);
  });
}
