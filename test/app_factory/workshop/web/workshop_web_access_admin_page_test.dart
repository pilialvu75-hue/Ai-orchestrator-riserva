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
}
