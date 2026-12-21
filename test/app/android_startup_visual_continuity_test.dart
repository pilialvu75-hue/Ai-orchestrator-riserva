import 'dart:io';

import 'package:ai_orchestrator/app/splash_screen.dart';
import 'package:ai_orchestrator/app/startup_transition_controller.dart';
import 'package:ai_orchestrator/app/startup_surface_transition.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
