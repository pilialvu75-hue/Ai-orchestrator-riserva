import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_status_ribbon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('ribbons explain their state without intercepting interaction', (tester) async {
    var taps = 0;
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: WorkshopWebLanguageScope(
            language: WorkshopWebLanguage(initialCode: 'fr'),
            child: SizedBox(
              width: 220,
              child: Column(children: [
                GestureDetector(
                  key: const Key('studio-action'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                  child: const WorkshopWebStatusRibbon(status: WorkshopWebRibbonStatus.inTrial),
                ),
                const WorkshopWebStatusRibbon(status: WorkshopWebRibbonStatus.unavailable),
              ]),
            ),
          ),
        ),
      ));
      expect(find.text('Travaux en cours'), findsOneWidget);
      expect(find.text('Indisponible'), findsOneWidget);
      expect(find.bySemanticsLabel('Travaux en cours'), findsOneWidget);
      await tester.tap(find.byKey(const Key('studio-action')));
      expect(taps, 1);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
