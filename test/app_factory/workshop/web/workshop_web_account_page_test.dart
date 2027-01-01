import 'dart:async';
import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_account_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_workspace_access.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final (role, label, active) in [
    ('owner', 'Amministratore', true),
    ('client', 'Utente invitato', true),
    ('uninvited', 'Ospite', false),
  ]) {
    testWidgets('Account displays verified $role access and offers logout', (tester) async {
      final client = MockClient((request) async {
        expect(request.url.path, '/api/cantiere/access/status');
        return http.Response(jsonEncode({
          'ok': true, 'role': role, 'canUseStudio': active,
        }), 200);
      });
      await tester.pumpWidget(MaterialApp(home: WorkshopWebAccountPage(client: client)));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      expect(find.text(active ? 'Accesso attivo' : 'Accesso al Cantiere non attivo'), findsOneWidget);
      await tester.tap(find.text('Disconnetti'));
      await tester.pumpAndSettle();
      expect(find.text('Disconnettersi?'), findsOneWidget);
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    });
  }
  testWidgets('Account follows IT FR EN ES after switching locale, including dialog',
      (tester) async {
    final language = WorkshopWebLanguage(initialCode: 'it');
    final client = MockClient((request) async => http.Response(jsonEncode({
      'ok': true, 'role': 'owner', 'canUseStudio': true,
    }), 200));
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebLanguageScope(
        language: language, child: WorkshopWebAccountPage(client: client),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Amministratore'), findsOneWidget);
    for (final (code, role, logout, title, cancel) in [
      ('fr', 'Administrateur', 'Se déconnecter', 'Se déconnecter ?', 'Annuler'),
      ('en', 'Administrator', 'Sign out', 'Sign out?', 'Cancel'),
      ('es', 'Administrador', 'Cerrar sesión', '¿Cerrar sesión?', 'Cancelar'),
    ]) {
      await language.select(code);
      await tester.pumpAndSettle();
      expect(find.text(role), findsOneWidget);
      await tester.tap(find.text(logout));
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      await tester.tap(find.text(cancel));
      await tester.pumpAndSettle();
      expect(find.text(role), findsOneWidget);
      expect(find.text('Disconnetti'), findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    language.dispose();
  });

  final stable = Uri.parse('https://aivexus.pages.dev/');
  final preview = Uri.parse('https://preview123.aivexus.pages.dev/');
  final clientScope = List.filled(64, 'a').join();

  Future<WorkshopWebAccessResult> readStatus(
    int status, String body, {Uri? baseUri}
  ) async {
    final requests = <http.Request>[];
    final result = await readWorkshopWebAccess(
      baseUri: baseUri ?? stable,
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(body, status);
      }),
    );
    expect(requests, hasLength(1));
    final request = requests.single;
    expect(request.method, 'GET');
    expect(request.url, (baseUri ?? stable).resolve('/api/cantiere/access/status'));
    expect(request.headers['x-requested-with'], 'XMLHttpRequest');
    expect(request.body, isEmpty);
    expect(request.headers.containsKey('Authorization'), isFalse);
    return result;
  }

  test('Workspace bootstrap accepts verified owner and scoped client only', () async {
    final owner = await readStatus(200, jsonEncode({
      'ok': true, 'role': 'owner', 'canUseStudio': true, 'clientEnabled': false,
      'customerService': 'paused',
    }));
    expect(owner.allowed, isTrue);
    expect(owner.owner, isTrue);
    expect(owner.scope, isNull);
    expect(owner.canClaimInvitation, isFalse);

    // Authorized preview environments can return the same verified owner.
    final previewOwner = await readStatus(200, jsonEncode({
      'ok': true, 'role': 'owner', 'canUseStudio': true, 'clientEnabled': false,
    }), baseUri: preview);
    expect(previewOwner.owner, isTrue);

    final client = await readStatus(200, jsonEncode({
      'ok': true, 'role': 'client', 'canUseStudio': true, 'clientEnabled': true,
      'storageScope': clientScope,
    }));
    expect(client.allowed, isTrue);
    expect(client.owner, isFalse);
    expect(client.scope, clientScope);
    expect(client.canClaimInvitation, isFalse);
  });

  test('Workspace bootstrap requests invite only for a verified uninvited account', () async {
    final uninvited = await readStatus(200, jsonEncode({
      'ok': true, 'role': 'uninvited', 'canUseStudio': false, 'clientEnabled': true,
    }));
    expect(uninvited.state, WorkshopWebAccessState.uninvited);
    expect(uninvited.allowed, isFalse);
    expect(uninvited.canClaimInvitation, isTrue);

    final paused = await readStatus(200, jsonEncode({
      'ok': true, 'role': 'uninvited', 'canUseStudio': false, 'clientEnabled': false,
      'customerService': 'paused',
    }));
    expect(paused.state, WorkshopWebAccessState.enrollmentPaused);
    expect(paused.allowed, isFalse);
    expect(paused.canClaimInvitation, isFalse);
  });

  for (final (label, status, body, expected) in [
    ('expired session', 401, '<html>Access</html>', WorkshopWebAccessState.loginRequired),
    ('preview mismatch', 403, '{"ok":false,"error":"origin_forbidden"}', WorkshopWebAccessState.originForbidden),
    ('unknown denial', 403, '{"ok":false,"error":"forbidden"}', WorkshopWebAccessState.accessDenied),
    ('unavailable', 503, '{"ok":false,"error":"access_unavailable"}', WorkshopWebAccessState.unavailable),
    ('login HTML', 200, '<html>Access</html>', WorkshopWebAccessState.unavailable),
    ('invalid JSON', 200, '{', WorkshopWebAccessState.unavailable),
    ('unverified owner', 200, '{"ok":false,"role":"owner","canUseStudio":true}', WorkshopWebAccessState.unavailable),
    ('unknown role', 200, '{"ok":true,"role":"admin","canUseStudio":true}', WorkshopWebAccessState.unavailable),
    ('invalid client scope', 200, '{"ok":true,"role":"client","canUseStudio":true,"clientEnabled":true,"storageScope":"bad"}', WorkshopWebAccessState.unavailable),
    ('contradictory client', 200, jsonEncode({'ok':true,'role':'client','canUseStudio':true,'clientEnabled':false,'storageScope':clientScope}), WorkshopWebAccessState.unavailable),
    ('uninvited without verified status', 200, '{"role":"uninvited","canUseStudio":false,"clientEnabled":true}', WorkshopWebAccessState.unavailable),
  ]) {
    test('Workspace bootstrap fails closed for $label', () async {
      final result = await readStatus(status, body, baseUri: preview);
      expect(result.state, expected);
      expect(result.allowed, isFalse);
      expect(result.scope, isNull);
      expect(result.canClaimInvitation, isFalse);
    });
  }

  test('Workspace bootstrap treats transport and timeout as unavailable', () async {
    final failed = await readWorkshopWebAccess(
      baseUri: stable,
      client: MockClient((_) async => throw http.ClientException('synthetic failure')),
    );
    final timeout = await readWorkshopWebAccess(
      baseUri: stable,
      client: MockClient((_) => Completer<http.Response>().future),
      timeout: const Duration(milliseconds: 1),
    );
    for (final result in [failed, timeout]) {
      expect(result.state, WorkshopWebAccessState.unavailable);
      expect(result.allowed, isFalse);
      expect(result.canClaimInvitation, isFalse);
    }
  });

  for (final (status, body) in [
    (401, 'Access denied'),
    (403, '{"ok":false,"error":"origin_forbidden"}'),
    (403, '{"ok":false,"error":"forbidden"}'),
    (503, '{"ok":false,"error":"access_unavailable"}'),
    (200, '<html>Access</html>'),
  ]) {
    testWidgets('Workspace recovery does not display invitation for HTTP $status ($body)',
        (tester) async {
      final result = await readStatus(status, body, baseUri: preview);
      var retries = 0;
      await tester.pumpWidget(MaterialApp(home: WorkshopWebAccessGatePage(
        access: result, baseUri: preview, onRetry: () async { retries++; },
      )));
      await tester.pumpAndSettle();
      expect(find.text('Codice di invito'), findsNothing);
      expect(find.text('Attiva accesso'), findsNothing);
      expect(find.text('Account'), findsOneWidget);
      expect(find.text('Apri un’app condivisa'), findsOneWidget);
      expect(find.byKey(const Key('web_access_stable_site')), findsOneWidget);
      expect(find.byWidgetPredicate((widget) => widget is SelectableText &&
          widget.data == 'https://aivexus.pages.dev/'), findsOneWidget);
      await tester.tap(find.byKey(const Key('web_access_retry')));
      await tester.pumpAndSettle();
      expect(retries, 1);
    });
  }

  testWidgets('Origin mismatch cannot redirect to a lookalike or arbitrary host',
      (tester) async {
    final result = await readStatus(403, '{"ok":false,"error":"origin_forbidden"}');
    for (final baseUri in [
      stable,
      Uri.parse('https://aivexus.pages.dev.example.invalid/'),
    ]) {
      await tester.pumpWidget(MaterialApp(home: WorkshopWebAccessGatePage(
        access: result, baseUri: baseUri, onRetry: () async {},
      )));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('web_access_stable_site')), findsNothing);
      expect(find.text('Codice di invito'), findsNothing);
    }
  });

  testWidgets('Verified uninvited account can claim and retry verification',
      (tester) async {
    final result = await readStatus(200,
      '{"ok":true,"role":"uninvited","canUseStudio":false,"clientEnabled":true}');
    var claims = 0;
    var retries = 0;
    const invitationId = '12345678-1234-1234-1234-123456789abc';
    await tester.pumpWidget(MaterialApp(home: WorkshopWebAccessGatePage(
      access: result, baseUri: stable,
      onRetry: () async { retries++; },
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url, stable.resolve('/api/cantiere/access/claim'));
        expect(jsonDecode(request.body), {'invitationId': invitationId});
        claims++;
        return http.Response('{"ok":true,"status":"accepted"}', 200);
      }),
    )));
    await tester.pumpAndSettle();
    expect(find.text('Codice di invito'), findsOneWidget);
    await tester.enterText(find.byType(TextField), invitationId);
    await tester.tap(find.text('Attiva accesso'));
    await tester.pumpAndSettle();
    expect(claims, 1);
    expect(retries, 1);
    expect(result.allowed, isFalse); // The next status check must grant access.
  });

  testWidgets('Paused enrollment does not request an invitation', (tester) async {
    final result = await readStatus(200,
      '{"ok":true,"role":"uninvited","canUseStudio":false,"clientEnabled":false}');
    await tester.pumpWidget(MaterialApp(home: WorkshopWebAccessGatePage(
      access: result, baseUri: stable, onRetry: () async {},
    )));
    await tester.pumpAndSettle();
    expect(find.text('Servizio clienti sospeso. Accesso riservato all’amministratore.'),
        findsOneWidget);
    expect(find.text('Codice di invito'), findsNothing);
  });


  test('profiled tester only trusts server-verified menus and usable subset', () async {
    final payload = <String, Object>{
      'ok':true, 'role':'client', 'clientEnabled':true, 'canUseStudio':true,
      'storageScope':List.filled(64,'a').join(),
      'menus':['image','comic'], 'availableMenus':['image'],
    };
    final client = MockClient((_) async => http.Response(jsonEncode(payload),200));
    final access = await readWorkshopWebAccess(client:client);
    expect(access.allowed,true);
    expect(access.owner,false);
    expect(access.testerMenus,{'image','comic'});
    expect(access.availableTesterMenus,{'image'});
    payload['availableMenus']=['game'];
    expect((await readWorkshopWebAccess(client:client)).allowed,false);
    payload['menus']=['app'];
    payload['availableMenus']=['app'];
    expect((await readWorkshopWebAccess(client:client)).allowed,false);
    payload['menus']=['owner'];
    expect((await readWorkshopWebAccess(client:client)).allowed,false);
  });
}
