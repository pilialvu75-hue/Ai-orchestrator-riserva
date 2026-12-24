import 'dart:async';
import 'dart:io';

import 'package:ai_orchestrator/app/splash_screen.dart';
import 'package:ai_orchestrator/app/startup_transition_controller.dart';
import 'package:ai_orchestrator/app/startup_surface_transition.dart';
import 'package:ai_orchestrator/core/app_legal/app_legal_initializer.dart';
import 'package:ai_orchestrator/core/app_legal/models/legal_state.dart';
import 'package:ai_orchestrator/core/app_legal/services/eula_service.dart';
import 'package:ai_orchestrator/core/app_legal/services/legal_storage_service.dart';
import 'package:ai_orchestrator/core/app_legal/ui/eula_page.dart';
import 'package:ai_orchestrator/core/app_legal/ui/legal_blocked_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Android waits for stored consent, not a second intro timer', (
    tester,
  ) async {
    final service = _DeferredEulaService(const LegalState(
      eulaAccepted: true,
      eulaVersion: EulaService.currentEulaVersion,
      acceptedAt: null,
    ));
    await tester.pumpWidget(_legalApp(service));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(SplashScreen), findsOneWidget);
    expect(find.text('Fixture chat'), findsNothing);

    service.release();
    await tester.pump();
    expect(find.byType(SplashScreen), findsNothing);
    expect(find.text('Fixture chat'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('Android first launch still blocks until consent', (tester) async {
    final service = _DeferredEulaService(const LegalState.initial());
    await tester.pumpWidget(_legalApp(service));
    service.release();
    await tester.pump();

    expect(find.byType(EulaPage), findsOneWidget);
    expect(find.text('Fixture chat'), findsNothing);
    final page = tester.widget<EulaPage>(find.byType(EulaPage));
    page.onDeclined();
    await tester.pump();
    expect(find.byType(LegalBlockedPage), findsOneWidget);
    expect(find.text('Fixture chat'), findsNothing);
    expect(service.eulaRequired, isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('Windows continues the intro and opens chat as soon as consent resolves', (
    tester,
  ) async {
    final service = _DeferredEulaService(const LegalState(
      eulaAccepted: true,
      eulaVersion: EulaService.currentEulaVersion,
      acceptedAt: null,
    ));
    await tester.pumpWidget(_legalApp(service));
    final splash = find.byType(SplashScreen);
    expect(splash, findsOneWidget);
    expect(tester.widget<SplashScreen>(splash).resumePresentation, isTrue);
    final fades = tester.widgetList<FadeTransition>(
      find.descendant(of: splash, matching: find.byType(FadeTransition)),
    );
    expect(fades, isNotEmpty);
    for (final fade in fades) {
      expect(fade.opacity.value, 1.0);
    }
    expect(
      tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value,
      closeTo(0.65, 0.0001),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Fixture chat'), findsNothing);

    service.release();
    await tester.pump();
    expect(splash, findsNothing);
    expect(find.text('Fixture chat'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('Windows first launch blocks, permits review, and saves explicit consent', (
    tester,
  ) async {
    final service = _DeferredEulaService(const LegalState.initial());
    await tester.pumpWidget(_legalApp(service));
    expect(find.text('Fixture chat'), findsNothing);
    service.release();
    await tester.pump();

    expect(find.byType(EulaPage), findsOneWidget);
    expect(find.text('Fixture chat'), findsNothing);
    expect(
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Accept & Continue')).onPressed,
      isNull,
    );
    await tester.tap(find.text('Decline'));
    await tester.pump();
    expect(find.byType(LegalBlockedPage), findsOneWidget);
    expect(find.text('Fixture chat'), findsNothing);
    expect(service.eulaRequired, isTrue);

    await tester.tap(find.text('Review Agreement'));
    await tester.pump();
    expect(find.byType(EulaPage), findsOneWidget);
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.tap(find.text('Accept & Continue'));
    await tester.pump();
    expect(service.eulaRequired, isFalse);
    expect(service.savedState.eulaAccepted, isTrue);
    expect(service.savedState.eulaVersion, EulaService.currentEulaVersion);
    expect(find.text('Fixture chat'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('Linux and macOS retain the existing intro hold after legal resolution', (
    tester,
  ) async {
    final service = _DeferredEulaService(const LegalState(
      eulaAccepted: true,
      eulaVersion: EulaService.currentEulaVersion,
      acceptedAt: null,
    ));
    await tester.pumpWidget(_legalApp(service));
    service.release();
    await tester.pump();
    expect(find.byType(SplashScreen), findsOneWidget);
    expect(find.text('Fixture chat'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1700));
    expect(find.text('Fixture chat'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: const TargetPlatformVariant({
    TargetPlatform.linux,
    TargetPlatform.macOS,
  }));

  testWidgets('Android removes the startup surface on the first ready frame', (
    tester,
  ) async {
    final transition = StartupTransitionController();
    addTearDown(transition.dispose);
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AnimatedBuilder(
          animation: transition,
          builder: (_, __) => StartupSurfaceTransition(
            child: transition.isReady
                ? Scaffold(
                    key: const ValueKey('ready'),
                    body: TextButton(
                      onPressed: () => taps++,
                      child: const Text('Ready chat'),
                    ),
                  )
                : const SplashScreen(key: ValueKey('startup')),
          ),
        ),
      ),
    );
    expect(find.byType(SplashScreen), findsOneWidget);
    expect(find.text('Ready chat'), findsNothing);

    transition.markReady();
    await tester.pump();
    expect(find.byType(SplashScreen), findsNothing);
    expect(find.text('Ready chat'), findsOneWidget);
    await tester.tap(find.text('Ready chat'));
    expect(taps, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('Desktop retains the 420 ms readiness transition', (tester) async {
    Future<void> show(String label) => tester.pumpWidget(
          MaterialApp(
            home: StartupSurfaceTransition(
              child: Text(label, key: ValueKey(label)),
            ),
          ),
        );

    await show('Starting');
    await show('Ready');
    expect(find.text('Starting'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 421));
    expect(find.text('Starting'), findsNothing);
    expect(find.text('Ready'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

  testWidgets('Android shows the static logo immediately without replaying the intro', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: const SplashScreen(),
      ),
    );
    expect(find.text('AI Orchestrator'), findsNothing);
    final logo = find.byIcon(Icons.auto_awesome);
    expect(logo, findsOneWidget);
    expect(tester.getSize(logo), const Size.square(38));
    expect(tester.widget<Icon>(logo).semanticLabel, 'AI Orchestrator');
    final firstPosition = tester.getCenter(logo);
    expect(
      find.descendant(
        of: find.byType(SplashScreen),
        matching: find.byType(FadeTransition),
      ),
      findsNothing,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getCenter(logo), firstPosition);
    expect(find.text('Initializing local intelligence...'), findsOneWidget);
    final progress = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(progress.value, isNull);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      SplashScreen.surfaceColor,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Desktop retains the existing decorated startup', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: const SplashScreen(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.text('AI Orchestrator'), findsOneWidget);
    expect(find.byIcon(Icons.auto_awesome), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('native themes and first Flutter frame use the same background', () {
    final colorHex = SplashScreen.surfaceColor
        .toARGB32()
        .toRadixString(16)
        .substring(2)
        .toUpperCase();
    const res = 'android/app/src/main/res';
    expect(
      File('$res/values/startup_colors.xml').readAsStringSync(),
      contains('<color name="startup_surface">#$colorHex</color>'),
    );
    expect(
      File('$res/drawable/launch_background.xml').readAsStringSync(),
      contains('@color/startup_surface'),
    );
    expect(
      File('$res/values/styles.xml').readAsStringSync(),
      contains('name="android:windowBackground">@color/startup_surface'),
    );
    expect(
      File('$res/values-v31/styles.xml').readAsStringSync(),
      contains('name="android:windowSplashScreenBackground">@color/startup_surface'),
    );
  });

  test('startup transition latches readiness and does not replay', () {
    final transition = StartupTransitionController();
    addTearDown(transition.dispose);
    var notifications = 0;
    transition.addListener(() => notifications++);
    expect(transition.isReady, isFalse);
    transition.markReady();
    transition.markReady();
    expect(transition.isReady, isTrue);
    expect(notifications, 1);
  });
}

Widget _legalApp(EulaService service) => MaterialApp(
      home: AppLegalInitializer(
        eulaService: service,
        child: const Scaffold(body: Text('Fixture chat')),
      ),
    );

class _DeferredEulaService extends EulaService {
  _DeferredEulaService(LegalState state)
      : this._(_FixtureLegalStorage(state));

  _DeferredEulaService._(this._fixture) : super(storageService: _fixture);

  final _FixtureLegalStorage _fixture;

  LegalState get savedState => _fixture.state;

  final _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Future<void> initialize() async {
    await _gate.future;
    await super.initialize();
  }
}

class _FixtureLegalStorage implements LegalStorageService {
  _FixtureLegalStorage(this.state);

  LegalState state;

  @override
  LegalState loadState() => state;

  @override
  Future<void> saveState(LegalState state) async {
    this.state = state;
  }

  @override
  Future<void> clearState() async {
    throw UnsupportedError('The fixture must not clear consent');
  }
}
