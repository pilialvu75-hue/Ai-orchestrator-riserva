import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_account_page.dart';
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

}
