import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_composer_primary_action.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host({
    required bool hasDraft,
    bool loading = false,
    bool liveEnabled = true,
    VoidCallback? live,
    VoidCallback? stop,
    bool stopRequested = false,
    required VoidCallback send,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: ChatComposerPrimaryAction(
            hasDraft: hasDraft,
            isLoading: loading,
            liveEnabled: liveEnabled,
            onLive: live,
            onStop: stop,
            stopRequested: stopRequested,
            stopTooltip: 'Interrompi risposta',
            onSend: send,
            sendTooltip: 'Invia',
            emptyTooltip: 'Scrivi un messaggio',
          ),
        ),
      ),
    );
  }

  testWidgets('empty composer shows Live without opening the + menu',
      (tester) async {
    var liveTaps = 0;
    var sends = 0;
    await tester.pumpWidget(host(
      hasDraft: false,
      live: () => liveTaps++,
      send: () => sends++,
    ));
    expect(find.byTooltip('Avvia Live'), findsOneWidget);
    expect(find.byIcon(Icons.graphic_eq_rounded), findsOneWidget);
    await tester.tap(find.byTooltip('Avvia Live'));
    expect(liveTaps, 1);
    expect(sends, 0);
  });

  testWidgets('draft replaces Live with Send in the same slot', (tester) async {
    var sends = 0;
    await tester.pumpWidget(host(
      hasDraft: true,
      live: () => fail('Must not launch Live on a draft'),
      send: () => sends++,
    ));
    expect(find.byTooltip('Avvia Live'), findsNothing);
    expect(find.byTooltip('Invia'), findsOneWidget);
    await tester.tap(find.byTooltip('Invia'));
    expect(sends, 1);
  });

  testWidgets('disabled Live and loading preserve safe old behavior',
      (tester) async {
    await tester.pumpWidget(host(
      hasDraft: false,
      liveEnabled: false,
      live: () => fail('Live unavailable'),
      send: () {},
    ));
    expect(find.byTooltip('Avvia Live'), findsNothing);
    expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
    await tester.pumpWidget(host(
      hasDraft: false,
      loading: true,
      live: () => fail('No Live while busy'),
      send: () {},
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byTooltip('Avvia Live'), findsNothing);
  });

  testWidgets('busy inference offers Stop rather than another Send or Live',
      (tester) async {
    var stops = 0;
    await tester.pumpWidget(host(
      hasDraft: false,
      loading: true,
      stop: () => stops++,
      live: () => fail('No Live while busy'),
      send: () => fail('No repeated send while busy'),
    ));
    final stop = find.byTooltip('Interrompi risposta');
    expect(stop, findsOneWidget);
    expect(find.byIcon(Icons.stop), findsOneWidget);
    expect(find.byTooltip('Avvia Live'), findsNothing);
    expect(find.byTooltip('Invia'), findsNothing);
    await tester.tap(stop);
    expect(stops, 1);
    // The repository has accepted the request but has not finished cleanup.
    await tester.pumpWidget(host(
      hasDraft: false,
      loading: true,
      stopRequested: true,
      stop: () => fail('Duplicate stop while cleanup is active'),
      live: () => fail('No Live while cleaning up'),
      send: () => fail('No send while cleaning up'),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(stop, findsNothing);
    expect(find.byTooltip('Avvia Live'), findsNothing);
  });
}
