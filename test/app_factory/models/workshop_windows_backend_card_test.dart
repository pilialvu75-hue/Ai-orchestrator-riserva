import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_selection_page.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';

void main() {
  testWidgets('Workshop hardware selection requires an explicit UI action',
      (tester) async {
    var value = WorkshopWindowsBackendPreference.inherit;
    final changes = <WorkshopWindowsBackendPreference>[];
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (_, setState) => WorkshopWindowsBackendCard(
            value: value,
            onChanged: (next) => setState(() {
              changes.add(next);
              value = next;
            }),
          ),
        ),
      ),
    ));
    const control = Key('workshop-windows-backend');
    expect(changes, isEmpty);
    expect(find.text('Inherit Assistant'), findsOneWidget);
    for (final (label, preference) in [
      ('Allow local GPU', WorkshopWindowsBackendPreference.allowGpu),
      ('CPU only', WorkshopWindowsBackendPreference.cpuOnly),
      ('Inherit Assistant', WorkshopWindowsBackendPreference.inherit),
    ]) {
      await tester.tap(find.byKey(control));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      expect(value, preference);
    }
    expect(changes, [
      WorkshopWindowsBackendPreference.allowGpu,
      WorkshopWindowsBackendPreference.cpuOnly,
      WorkshopWindowsBackendPreference.inherit,
    ]);
  });
}
