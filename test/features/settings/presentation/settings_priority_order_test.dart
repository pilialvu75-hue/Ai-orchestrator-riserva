import 'dart:async';

import 'package:ai_orchestrator/app/runtime_bootstrap.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/app_localizations.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_diagnostics_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_self_test_service.dart';
import 'package:ai_orchestrator/features/computer_use/computer_use_build_policy.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_bloc.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_state.dart';
import 'package:ai_orchestrator/features/settings/presentation/pages/settings_page.dart';
import 'package:ai_orchestrator/injection_container.dart' as di;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _Settings extends Mock implements AiRuntimeSettingsService {}

class _Diagnostics extends Mock implements LocalRuntimeDiagnosticsService {}

class _SelfTest extends Mock implements RuntimeSelfTestService {}

class _Models extends Mock implements ModelDownloadBloc {}

void main() {
  testWidgets('Settings orders Android and Windows priorities without dropping other cards',
      (tester) async {
    final settings = _Settings();
    final diagnostics = _Diagnostics();
    final models = _Models();
    when(() => settings.runtimeMode).thenReturn(AiRuntimeMode.hybrid);
    when(() => settings.developerMode).thenReturn(false);
    when(() => diagnostics.monitor).thenReturn(LocalRuntimeMonitor());
    when(() => diagnostics.refresh()).thenAnswer((_) async {});
    when(() => models.state).thenReturn(const ModelDownloadInitial());
    when(() => models.stream)
        .thenAnswer((_) => const Stream<ModelDownloadState>.empty());

    di.sl.registerSingleton<AiRuntimeSettingsService>(settings);
    di.sl.registerSingleton<LocalRuntimeDiagnosticsService>(diagnostics);
    di.sl.registerSingleton<RuntimeSelfTestService>(_SelfTest());
    try {
      // Exercise the real lazy scrolling surface at a compact viewport.
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpWidget(BlocProvider<ModelDownloadBloc>.value(
        value: models,
        child: const MaterialApp(
          locale: Locale('it'),
          supportedLocales: [Locale('it')],
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: SettingsPage(),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Runtime idle'), findsOneWidget);
      final platform = defaultTargetPlatform;
      final prioritize = platform == TargetPlatform.android ||
          platform == TargetPlatform.windows;
      final expected = [
        if (prioritize) 'Aggiornamenti',
        'Modelli',
        if (prioritize) 'Modalità AI',
        if (platform == TargetPlatform.windows &&
            RuntimeBootstrap.localTestBridgeEnabled)
          'Collegamento ChatGPT (test)',
        if (ComputerUseLabBuildPolicy.enabled &&
            (platform == TargetPlatform.android ||
                platform == TargetPlatform.windows ||
                platform == TargetPlatform.macOS))
          'Computer Use — Laboratorio',
        'Gestione e Ripristino Voice Engine',
        'Dati personali (opzionale)',
        'Lingua',
        if (!prioritize) 'Modalità AI',
        'Token Configurator',
        if (!prioritize) 'Aggiornamenti',
        'Prompt di sistema',
        'Danger Zone',
        'Revisione memoria locale',
        'Runtime Diagnostics',
        'Diagnostics remoto',
      ];

      if (prioritize) {
        for (final title in expected.take(3)) {
          expect(find.text(title).hitTestable(), findsOneWidget);
        }
      }

      final scrollable = find.byType(Scrollable);
      expect(scrollable, findsOneWidget);
      var previous = double.negativeInfinity;
      for (final title in expected) {
        final label = find.text(title);
        // Later cards are lazy: scroll forward to build them, then compare
        // their absolute position (viewport position + current scroll offset).
        await tester.scrollUntilVisible(label, 180, scrollable: scrollable);
        await tester.pumpAndSettle();
        expect(label, findsOneWidget);
        final offset = tester.state<ScrollableState>(scrollable).position.pixels;
        final y = tester.getTopLeft(label).dy + offset;
        expect(y, greaterThan(previous), reason: 'Wrong position for $title');
        previous = y;
        final card = find.ancestor(of: label, matching: find.byType(InkWell));
        expect(card, findsOneWidget);
        expect(tester.widget<InkWell>(card).onTap, isNotNull);
      }

    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await di.sl.reset();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }
  }, variant: const TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  }));
}
