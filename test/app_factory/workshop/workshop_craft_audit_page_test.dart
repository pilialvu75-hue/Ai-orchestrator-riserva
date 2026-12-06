import 'package:ai_orchestrator/app_factory/workshop/workshop_craft_audit_intake.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_craft_audit_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('explicit import displays counts without certifying a build',
      (tester) async {
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
      home: WorkshopCraftAuditPage(load: () async {
        calls++;
        return const WorkshopCraftAuditSummary(
          observed: 2,
          derived: 1,
          inferred: 1,
          incomplete: 3,
          limited: 1,
          unknowns: 2,
        );
      }),
    ));
    expect(calls, 0);
    await tester.tap(find.text('Importa audit JSON'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('Evidenze dichiarate: 4'), findsOneWidget);
    expect(find.text('Copertura incompleta: 3'), findsOneWidget);
    expect(find.textContaining('Non certificano una build'), findsOneWidget);
  });

  testWidgets('invalid or cancelled import clears previous counts',
      (tester) async {
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
      home: WorkshopCraftAuditPage(load: () async {
        calls++;
        if (calls == 1) {
          return const WorkshopCraftAuditSummary(
            observed: 1,
            derived: 0,
            inferred: 0,
            incomplete: 0,
            limited: 0,
            unknowns: 0,
          );
        }
        if (calls == 2) throw const FormatException('sensitive raw data');
        return null;
      }),
    ));
    final button = find.text('Importa audit JSON');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Evidenze dichiarate: 1'), findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Evidenze dichiarate: 1'), findsNothing);
    expect(find.textContaining('Importazione non riuscita'), findsOneWidget);
    expect(find.textContaining('sensitive raw data'), findsNothing);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('Importazione non riuscita'), findsNothing);
    expect(find.text('Evidenze dichiarate: 1'), findsNothing);
  });
}
