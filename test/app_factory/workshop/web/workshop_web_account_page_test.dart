import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_account_page.dart';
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
}
