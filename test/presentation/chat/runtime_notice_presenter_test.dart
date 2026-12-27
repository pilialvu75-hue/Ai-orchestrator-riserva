import 'package:ai_orchestrator/presentation/chat/controllers/runtime_notice_presenter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('desktop chat error floats above composer, leaving input tappable',
      (tester) async {
    final presenter = RuntimeNoticePresenter();
    addTearDown(presenter.dispose);
    late BuildContext chatContext;
    const composerKey = Key('chat-composer');

    // Desktop shell has a parent Scaffold. A chat-local messenger must own
    // the notice, otherwise the parent snackbar overlaps the inner composer.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ScaffoldMessenger(
            child: Scaffold(
              body: Builder(builder: (context) {
                chatContext = context;
                return const Center(child: Text('Chat'));
              }),
              bottomNavigationBar: const SizedBox(
                height: 76,
                child: TextField(key: composerKey),
              ),
            ),
          ),
        ),
      ),
    );

    presenter.update(chatContext, 'Errore di inferenza');
    await tester.pumpAndSettle();

    final snackBar = find.byType(SnackBar);
    expect(snackBar, findsOneWidget);
    expect(tester.widget<SnackBar>(snackBar).behavior,
        SnackBarBehavior.floating);
    expect(
      tester.getBottomLeft(snackBar).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byKey(composerKey)).dy),
    );
    await tester.enterText(find.byKey(composerKey), 'Posso ancora scrivere');
    expect(find.text('Posso ancora scrivere'), findsOneWidget);
    // The fake async test must release the six-second notice timer before
    // teardown, just like a new chat request clears the runtime notice.
    presenter.update(chatContext, null);
    await tester.pumpAndSettle();
  });

  testWidgets('repeated notices expire once and leave the composer usable', (
    tester,
  ) async {
    final presenter = RuntimeNoticePresenter();
    addTearDown(presenter.dispose);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (value) {
              context = value;
              return const TextField();
            },
          ),
        ),
      ),
    );
    const error = 'Generazione fermata per pressione sulla memoria.';
    presenter.update(context, error);
    await tester.pumpAndSettle();
    for (var i = 0; i < 20; i++) {
      presenter.update(context, error);
    }
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(find.text(error), findsNothing);
    await tester.enterText(find.byType(TextField), 'Nuova domanda');
    expect(find.text('Nuova domanda'), findsOneWidget);
    // A new request clears notice state; the same later error is shown again.
    presenter.update(context, null);
    presenter.update(context, error);
    await tester.pumpAndSettle();
    expect(find.text(error), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text(error), findsNothing);
  });

  testWidgets('settings action cannot keep a runtime error permanently open', (
    tester,
  ) async {
    final presenter = RuntimeNoticePresenter();
    addTearDown(presenter.dispose);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(accessibleNavigation: true),
          child: Scaffold(
            body: Builder(
              builder: (value) {
                context = value;
                return const TextField();
              },
            ),
          ),
        ),
      ),
    );
    presenter.update(
      context,
      'Memory error',
      action: SnackBarAction(label: 'Settings', onPressed: () {}),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(find.text('Memory error'), findsNothing);
  });

  testWidgets('new request removes the previous notice', (tester) async {
    final presenter = RuntimeNoticePresenter();
    addTearDown(presenter.dispose);
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (value) {
              context = value;
              return const TextField();
            },
          ),
        ),
      ),
    );
    presenter.update(context, 'Previous error');
    await tester.pumpAndSettle();
    presenter.update(context, null);
    await tester.pumpAndSettle();
    expect(find.text('Previous error'), findsNothing);
  });

  testWidgets('confirmed LOCAL transition uses existing inline notice and expires',
      (tester) async {
    const composer = Key('hybrid-composer');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: const Column(children: [
          InlineRuntimeNotice(message: 'hybrid_fallback:provider_unavailable'),
          Expanded(child: SizedBox.expand()),
        ]),
        bottomNavigationBar: const TextField(key: composer),
      ),
    ));
    final notice = find.byKey(const Key('inline-runtime-notice'));
    expect(find.text('Provider unavailable · LOCAL active'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.getBottomLeft(notice).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byKey(composer)).dy));
    await tester.enterText(find.byKey(composer), 'New question');
    expect(find.text('New question'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(notice, findsNothing);
  });

  testWidgets('Android cold Vulkan refusal remains actionable on 360dp chat',
      (tester) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const composer = Key('composer');
    const notice = Key('inline-runtime-notice');
    const details = ValueKey('android-cold-vulkan-details');
    const refusal = 'Memoria insufficiente per avviare Vulkan: '
        '1414 MiB disponibili, stima prudenziale minima 3284 MiB. '
        'Libera memoria o scegli un modello più leggero.';
    String? message = refusal;
    late StateSetter refresh;
    var settingsOpens = 0;
    await tester.pumpWidget(MaterialApp(
      home: StatefulBuilder(builder: (context, setState) {
        refresh = setState;
        return Scaffold(
          body: Column(children: [
            InlineRuntimeNotice(
              message: message,
              settingsLabel: 'Impostazioni',
              onSettings: () => settingsOpens++,
            ),
            const Expanded(child: SizedBox.expand()),
          ]),
          bottomNavigationBar: const TextField(key: composer),
        );
      }),
    ));
    final composerPosition = tester.getRect(find.byKey(composer));
    await tester.pump(const Duration(seconds: 7));
    expect(find.byKey(notice), findsOneWidget);
    expect(find.byKey(details), findsOneWidget);
    expect(tester.getRect(find.byKey(composer)), composerPosition);
    await tester.enterText(find.byKey(composer), 'Nuova domanda');
    expect(find.text('Nuova domanda'), findsOneWidget);
    await tester.tap(find.byKey(details));
    await tester.pumpAndSettle();
    expect(find.text('Memoria del modello locale'), findsOneWidget);
    expect(tester.widget<SelectableText>(find.byType(SelectableText)).data, refusal);
    expect(settingsOpens, 0);
    await tester.tap(find.text('Chiudi'));
    await tester.pumpAndSettle();
    expect(find.byKey(notice), findsOneWidget);
    await tester.tap(find.byIcon(Icons.settings));
    await tester.pump();
    expect(settingsOpens, 1);
    expect(find.byKey(notice), findsNothing);
    refresh(() {});
    await tester.pump();
    expect(find.byKey(notice), findsNothing);
    refresh(() => message = null);
    await tester.pump();
    refresh(() => message = refusal);
    await tester.pump();
    expect(find.byKey(details), findsOneWidget);
    refresh(() => message = 'Errore ordinario');
    await tester.pump();
    expect(find.byKey(details), findsNothing);
    await tester.pump(const Duration(seconds: 7));
    expect(find.byKey(notice), findsNothing);
    expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = previousPlatform;
    }
  });

  testWidgets('same cold Vulkan text on Windows keeps ordinary notice lifetime',
      (tester) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: InlineRuntimeNotice(
        message: 'Memoria insufficiente per avviare Vulkan: test',
      )),
    ));
    expect(find.byKey(const ValueKey('android-cold-vulkan-details')), findsNothing);
    await tester.pump(const Duration(seconds: 7));
    expect(find.byKey(const Key('inline-runtime-notice')), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = previousPlatform;
    }
  });

  testWidgets('inline runtime error never covers desktop composer and expires',
      (tester) async {
    const composer = Key('composer');
    String? message = 'Errore di inferenza';
    late StateSetter refresh;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          refresh = setState;
          return Scaffold(
            appBar: AppBar(title: const Text('HYBRID')),
            body: Column(
              children: [
                InlineRuntimeNotice(message: message),
                const Expanded(child: SizedBox.expand()),
              ],
            ),
            bottomNavigationBar: const TextField(key: composer),
          );
        }),
      ),
    ));
    final notice = find.byKey(const Key('inline-runtime-notice'));
    expect(notice, findsOneWidget);
    expect(tester.getTopLeft(notice).dy, tester.getBottomLeft(find.byType(AppBar)).dy);
    final composerPosition = tester.getRect(find.byKey(composer));
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.getBottomLeft(notice).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byKey(composer)).dy));
    await tester.tap(find.byKey(composer));
    await tester.enterText(find.byKey(composer), 'Testo ancora accessibile');
    expect(find.text('Testo ancora accessibile'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(notice, findsNothing);
    expect(tester.getRect(find.byKey(composer)), composerPosition);
    refresh(() {});
    await tester.pump();
    expect(notice, findsNothing);
    refresh(() => message = null);
    await tester.pump();
    refresh(() => message = 'Errore di inferenza');
    await tester.pump();
    expect(notice, findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
    expect(notice, findsNothing);
  });
}
