import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_access_admin_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets('owner sees presence and can confirm revocation', (tester) async {
    const invitationId = 'c067da98-4a56-45a9-a155-984b3c05fc45';
    var revoked = false;
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        expect(request.url.path, '/api/cantiere/access/revoke');
        expect(jsonDecode(request.body), {'invitationId': invitationId});
        revoked = true;
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/cantiere/access/studio-pilot') {
        return http.Response('{"ok":true,"enabled":false,"invitationIds":[]}', 200);
      }
      expect(request.url.path, '/api/cantiere/access/invitations');
      return http.Response(jsonEncode({
        'ok': true,
        'invitations': [{
          'invitationId': invitationId,
          'recipientEmail': 'guest@example.test',
          'status': revoked ? 'revoked' : 'accepted',
          'online': !revoked,
          'lastSeenAt': '2026-11-28T15:00:00Z',
        }],
      }), 200);
    });
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebAccessAdminPage(client: client),
    ));
    await tester.pumpAndSettle();
    expect(find.text('1 utenti abilitati · 1 attivi negli ultimi 150 secondi'),
        findsOneWidget);
    final revoke = find.byTooltip('Revoca accesso');
    await tester.ensureVisible(revoke);
    await tester.tap(revoke);
    await tester.pumpAndSettle();
    expect(revoked, false);
    await tester.tap(find.text('Revoca'));
    await tester.pumpAndSettle();
    expect(revoked, true);
    expect(find.text('Accesso al Cantiere revocato.'), findsOneWidget);
    expect(find.byTooltip('Revoca accesso'), findsNothing);
  });

  testWidgets('owner assigns and revokes just the studio pilot', (tester) async {
    const invitationId = 'c067da98-4a56-45a9-a155-984b3c05fc45';
    final selected = <String>{};
    final client = MockClient((request) async {
      if (request.url.path == '/api/cantiere/access/studio-pilot') {
        if (request.method == 'POST') {
          final data = jsonDecode(request.body) as Map<String, dynamic>;
          expect(data.keys, ['invitationId', 'granted']);
          final id = data['invitationId'] as String;
          if (data['granted'] as bool) {
            selected.add(id);
          } else {
            selected.remove(id);
          }
        }
        return http.Response(jsonEncode({
          'ok': true, 'enabled': true, 'invitationIds': selected.toList(),
        }), 200);
      }
      expect(request.method, 'GET');
      expect(request.url.path, '/api/cantiere/access/invitations');
      return http.Response(jsonEncode({
        'ok': true,
        'invitations': [{
          'invitationId': invitationId, 'recipientEmail': 'guest@example.test',
          'status': 'accepted', 'online': true,
        }],
      }), 200);
    });
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebAccessAdminPage(client: client),
    ));
    await tester.pumpAndSettle();
    final enable = find.byTooltip('Abilita collaudo IA 10+10');
    await tester.ensureVisible(enable);
    await tester.tap(enable);
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    await tester.tap(find.text('Conferma'));
    await tester.pumpAndSettle();
    expect(selected, {invitationId});
    final disable = find.byTooltip('Revoca collaudo IA 10+10');
    await tester.ensureVisible(disable);
    await tester.tap(disable);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Conferma'));
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(find.byTooltip('Revoca accesso'), findsOneWidget);
  });

  testWidgets('new tester menu defaults and explicit invitation selection',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Map<String, dynamic>? submitted;
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        expect(request.url.path, '/api/cantiere/access/invitations');
        submitted = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('{"ok":true}', 200);
      }
      if (request.url.path == '/api/cantiere/access/studio-pilot') {
        return http.Response('{"ok":true,"enabled":true,"invitationIds":[],"comicEnabled":false,"comicInvitationIds":[]}', 200);
      }
      return http.Response('{"ok":true,"menuProfilesEnabled":true,"menuProfileSchema":true,"invitations":[]}', 200);
    });
    await tester.pumpWidget(MaterialApp(
      home: WorkshopWebAccessAdminPage(client: client),
    ));
    await tester.pumpAndSettle();
    Finder chip(String key) => find.byKey(ValueKey('tester_menu_$key'));
    for (final key in ['app','cad','game','image','comic']) {
      await tester.ensureVisible(chip(key));
      expect(tester.widget<CheckboxListTile>(chip(key)).value,
        ['cad','image','comic'].contains(key));
    }
    await tester.ensureVisible(chip('cad'));
    await tester.tap(chip('cad'));
    await tester.pumpAndSettle();
    final email = find.byType(TextField);
    await tester.ensureVisible(email);
    await tester.enterText(email, 'tester@example.test');
    final create = find.text('Crea invito');
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(submitted, {
      'email':'tester@example.test', 'expiresDays':7, 'menus':['image','comic'],
    });
  });
}
