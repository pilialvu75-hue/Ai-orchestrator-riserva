import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/app/app_shell.dart';
import 'package:ai_orchestrator/app/app_shell_router.dart';
import 'package:ai_orchestrator/app/desktop/desktop_app_shell.dart';
import 'package:ai_orchestrator/app/desktop/desktop_workspace_scope.dart';
import 'package:ai_orchestrator/core/runtime/app_localizations.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_diagnostics_service.dart';
import 'package:ai_orchestrator/core/system/update/release_channel.dart';
import 'package:ai_orchestrator/core/system/update/update_manager.dart';
import 'package:ai_orchestrator/core/system/update/update_manifest.dart';
import 'package:ai_orchestrator/core/system/update/update_state.dart';
import 'package:ai_orchestrator/features/chat/presentation/pages/chat_page.dart';
import 'package:ai_orchestrator/features/computer_use/computer_use_build_policy.dart';
import 'package:ai_orchestrator/features/computer_use/presentation/computer_use_lab_page.dart';
import 'package:ai_orchestrator/features/image_studio/image_studio_page.dart';
import 'package:ai_orchestrator/features/settings/presentation/pages/settings_page.dart';
import 'package:ai_orchestrator/injection_container.dart' as di;

class _UpdateStateProbe extends ValueNotifier<UpdateState> {
  _UpdateStateProbe() : super(UpdateState.initial(
    currentVersion: '1.0.0', preferredChannel: ReleaseChannel.beta));
  int subscriptions = 0;
  @override
  void addListener(VoidCallback listener) {
    subscriptions += 1;
    super.addListener(listener);
  }
  @override
  void removeListener(VoidCallback listener) {
    subscriptions -= 1;
    super.removeListener(listener);
  }
}

class _UpdateManagerProbe implements UpdateManager {
  int starts = 0;
  @override
  final _UpdateStateProbe state = _UpdateStateProbe();

  @override
  String get currentVersion => '1.0.0';

  @override
  Future<void> startBackgroundChecks({bool checkOnStartup = true,
      Duration interval = const Duration(hours: 12)}) async {
    starts += 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DiagnosticsProbe implements LocalRuntimeDiagnosticsService {
  int validations = 0;
  @override
  Future<void> validateOnStartup() async {
    validations += 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FeatureProbe extends StatefulWidget {
  const _FeatureProbe(this.destination);
  final DesktopWorkspaceDestination destination;

  @override
  State<_FeatureProbe> createState() => _FeatureProbeState();
}

class _FeatureProbeState extends State<_FeatureProbe> {
  int count = 0;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('${widget.destination.name}:$count',
          key: ValueKey('count-${widget.destination.name}')),
        Text('active:${DesktopWorkspaceScope.maybeOf(context)!.isActive}',
          key: ValueKey('active-${widget.destination.name}')),
        TextButton(
          key: ValueKey('bump-${widget.destination.name}'),
          onPressed: () => setState(() => count += 1),
          child: const Text('Increment'),
        ),
      ],
    ),
  );
}

void main() {
  late _UpdateManagerProbe updates;
  late _DiagnosticsProbe diagnostics;

  setUp(() {
    updates = _UpdateManagerProbe();
    diagnostics = _DiagnosticsProbe();
    di.sl.registerSingleton<UpdateManager>(updates);
    di.sl.registerSingleton<LocalRuntimeDiagnosticsService>(diagnostics);
  });

  tearDown(() async {
    await di.sl.reset();
    updates.state.dispose();
  });

  Widget app(Widget home) => MaterialApp(
    localizationsDelegates: const [AppLocalizations.delegate],
    home: home,
  );

  testWidgets('actual Windows entry opens one blank lightweight launcher', (tester) async {
    await tester.pumpWidget(app(const AppShellRouter()));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopAppShell), findsOneWidget);
    expect(find.byType(AppShell), findsOneWidget);
    expect(tester.widget<AppShell>(find.byType(AppShell)).desktopWindowChild, isNotNull);
    expect(find.byKey(const ValueKey('tab-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('launcher-assistant')), findsOneWidget);
    expect(find.byKey(const ValueKey('launcher-workshop')), findsOneWidget);
    expect(find.byKey(const ValueKey('launcher-computerUse')),
      ComputerUseLabBuildPolicy.enabled ? findsOneWidget : findsNothing);
    for (final type in [ChatPage, ImageStudioPage,
      ComputerUseLabPage, SettingsPage]) {
      expect(find.byType(type, skipOffstage: false), findsNothing);
    }
    expect(updates.starts, 1);
    expect(updates.state.subscriptions, 1);
    expect(diagnostics.validations, 1);
    await tester.tap(find.byTooltip('Nuova scheda'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tab-2')), findsOneWidget);
    expect(find.byType(AppShell, skipOffstage: false), findsOneWidget);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('tab-2')),
      matching: find.byTooltip('Chiudi scheda')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tab-2')), findsNothing);
    expect(updates.starts, 1);
    expect(updates.state.subscriptions, 1);
    expect(diagnostics.validations, 1);
    await tester.pumpWidget(const SizedBox());
    expect(updates.state.subscriptions, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('real Image Studio opens only after selection from actual router', (tester) async {
    await tester.pumpWidget(app(const AppShellRouter()));
    await tester.pumpAndSettle();
    expect(find.byType(ImageStudioPage, skipOffstage: false), findsNothing);
    await tester.tap(find.byKey(const ValueKey('launcher-imageStudio')));
    await tester.pumpAndSettle();
    expect(find.byType(ImageStudioPage), findsOneWidget);
    expect(find.byType(ChatPage, skipOffstage: false), findsNothing);
    await tester.tap(find.byTooltip('Nuova scheda'));
    await tester.pumpAndSettle();
    expect(find.byType(ImageStudioPage, skipOffstage: false), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tab-1')));
    await tester.pumpAndSettle();
    expect(find.byType(ImageStudioPage), findsOneWidget);
    expect(updates.starts, 1);
    expect(updates.state.subscriptions, 1);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('four independent on-demand tabs and one update host', (tester) async {
    final built = <DesktopWorkspaceDestination>[];
    await tester.pumpWidget(app(DesktopAppShell(
      computerUseAvailableForTesting: true,
      featureBuilderForTesting: (_, destination) {
        built.add(destination);
        return _FeatureProbe(destination);
      },
    )));
    await tester.pumpAndSettle();
    expect(built, isEmpty);

    Future<void> launch(String name) async {
      await tester.tap(find.byKey(ValueKey('launcher-$name')));
      await tester.pumpAndSettle();
    }

    Future<void> blank() async {
      await tester.tap(find.byTooltip('Nuova scheda'));
      await tester.pumpAndSettle();
    }

    await launch('assistant');
    await tester.tap(find.byKey(const ValueKey('bump-assistant')));
    await tester.pumpAndSettle();
    expect(find.text('assistant:1'), findsOneWidget);
    await blank();
    expect(built.toSet(), {DesktopWorkspaceDestination.assistant});
    await launch('workshop');
    await blank();
    await launch('imageStudio');
    await blank();
    await launch('computerUse');
    expect(built.toSet(), {
      DesktopWorkspaceDestination.assistant,
      DesktopWorkspaceDestination.workshop,
      DesktopWorkspaceDestination.imageStudio,
      DesktopWorkspaceDestination.computerUse,
    });
    for (final name in ['assistant', 'workshop', 'imageStudio', 'computerUse']) {
      expect(find.byKey(ValueKey('count-$name'), skipOffstage: false),
        findsOneWidget);
    }
    expect(find.text('computerUse:0'), findsOneWidget);

    await tester.tap(find.byTooltip('Menu funzioni'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Assistente').last);
    await tester.pumpAndSettle();
    expect(find.text('assistant:1'), findsOneWidget);
    expect(find.byKey(const ValueKey('count-assistant'), skipOffstage: false),
      findsOneWidget);
    final parkedLab = tester.widget<Text>(find.byKey(
      const ValueKey('active-computerUse'), skipOffstage: false));
    expect(parkedLab.data, 'active:false');

    expect(updates.state.subscriptions, 1);
    updates.state.value = updates.state.value.copyWith(
      status: UpdateStatus.updateAvailable,
      latestManifest: const UpdateManifest(version: '1.0.1',
        channel: ReleaseChannel.beta, minSupported: '1.0.0',
        apkUrl: '', changelog: 'Test release', critical: false),
    );
    // The existing update listener offers its dialog on the next frame.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Test release'), findsOneWidget);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(updates.starts, 1);
    expect(updates.state.subscriptions, 1);
    expect(diagnostics.validations, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('narrow desktop keeps menu and new tab reachable', (tester) async {
    tester.view.physicalSize = const Size(340, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(app(DesktopAppShell(
      computerUseAvailableForTesting: false,
      featureBuilderForTesting: (_, destination) => _FeatureProbe(destination),
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('launcher-computerUse')), findsNothing);
    await tester.tap(find.byTooltip('Menu funzioni'));
    await tester.pumpAndSettle();
    expect(find.text('Computer Use'), findsNothing);
    await tester.tap(find.text('Impostazioni').last);
    await tester.pumpAndSettle();
    expect(find.text('settings:0'), findsOneWidget);
    await tester.tap(find.byTooltip('Nuova scheda'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('launcher-assistant')), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(updates.starts, 1);
    expect(updates.state.subscriptions, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
