import 'dart:ui' as ui;

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cloud_broker.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_comic_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_models.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_checkpoint_store.dart';
import 'package:ai_orchestrator/web_main.dart';
import 'package:ai_orchestrator/app_factory/workshop/domains/shared/aivexus_project_extension.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cad_preview_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_project_storage.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_projects_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_project_type_status.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_chat_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('readiness labels are localized in every supported language', () {
    const expected = <String, String>{
      'it': 'Non funzionante',
      'fr': 'Hors service',
      'en': 'Not working',
      'es': 'No funciona',
    };
    for (final entry in expected.entries) {
      final language = WorkshopWebLanguage(initialCode: entry.key);
      expect(
        language.text(WorkshopWebProjectTypeReadiness.notWorking.label),
        entry.value,
      );
      language.dispose();
    }
  });

  testWidgets('readiness stripes paint only the frame', (tester) async {
    const width = 96;
    const height = 40;
    const readinessColors = <WorkshopWebProjectTypeReadiness, int>{
      WorkshopWebProjectTypeReadiness.inProgress: 0xFFFFCF32,
      WorkshopWebProjectTypeReadiness.notWorking: 0xFFFF5656,
    };
    for (final entry in readinessColors.entries) {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      WorkshopWebProjectTypeStatusPainter(entry.key).paint(
        canvas,
        Size(width.toDouble(), height.toDouble()),
      );
      final picture = recorder.endRecording();
      final bytes = (await tester.runAsync(() async {
        final image = await picture.toImage(width, height);
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!;
      }))!;
      picture.dispose();
      int rgbaAt(int x, int y) => bytes.getUint32((y * width + x) * 4);
      final expectedRgba = ((entry.value & 0x00FFFFFF) << 8) | 0xFF;
      final colors = <int>{
        for (var x = 16; x < width - 16; ++x) rgbaAt(x, 1),
      };
      expect(colors, contains(expectedRgba));
      expect(colors, contains(0x000000FF));
      expect(rgbaAt(width ~/ 2, height ~/ 2), 0);
    }
  });

  testWidgets('Costruttore mobile uses the real Web home and existing workflows',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final storage = await WorkshopWebProjectStorage.open();
    final provider = _CountingProvider();
    final controller = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    final language = WorkshopWebLanguage();
    final preference = WorkshopWebModelPreference();
    addTearDown(controller.dispose);
    addTearDown(language.dispose);
    addTearDown(preference.dispose);

    await tester.pumpWidget(WorkshopWebApp(
      checkpointStore: Future.value(InMemoryWorkshopCheckpointStore()),
      cloudHealth: Future.value(const WorkshopWebCloudBrokerHealth(
        capabilities: <WorkshopWebCloudCapability>{},
      )),
      chatController: controller,
      projectStorage: storage,
      language: language,
      modelPreference: preference,
    ));
    await tester.pumpAndSettle();

    Future<void> openConstructor() async {
      await tester.tap(find.byType(DrawerButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('web_drawer_constructor')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('web_constructor_menu')), findsOneWidget);
    }

    Future<void> select(String id) async {
      final card = find.byKey(Key('web_constructor_$id'));
      await tester.ensureVisible(card);
      await tester.pumpAndSettle();
      await tester.tap(card);
      await tester.pumpAndSettle();
    }

    // The conversation entry point opens the real editable chooser only.
    // Empty and over-limit text cannot navigate or start generation.
    await openConstructor();
    final composer = find.byKey(const Key('web_constructor_brief'));
    final send = find.byKey(const Key('web_constructor_open_draft'));
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    await tester.enterText(composer, '   ');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    final tooLong = List<String>.filled(8001, 'a').join();
    await tester.enterText(composer, tooLong);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(composer).controller!.text, tooLong);
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    const brief = '  Un piccolo gioco 2D\nCon una stella che cambia colore.  ';
    await tester.enterText(composer, brief);
    await tester.pumpAndSettle();
    final kindSelector = find.byKey(const Key('web_constructor_draft_kind'));
    await tester.ensureVisible(kindSelector);
    await tester.tap(kindSelector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tipo · Videogiochi').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(
      tester.widget<ChoiceChip>(find.byKey(const Key('web_project_type_game')))
          .selected,
      isTrue,
    );
    // The real narrow layout retains all five original chip entry points.
    expect(find.byType(WorkshopWebProjectTypeStatusFrame), findsNWidgets(5));
    for (final frame in find.byType(WorkshopWebProjectTypeStatusFrame).evaluate()) {
      final rect = tester.getRect(find.byWidget(frame.widget));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(390));
    }
    final goal = find.byKey(const Key('web_project_goal'));
    expect(tester.widget<TextField>(goal).controller!.text, brief);
    expect(await storage.loadAll(), isEmpty);
    expect(provider.calls, 0);

    Future<void> expectEmptyGoal() async {
      final chooserList = find.descendant(
        of: find.byType(WorkshopWebProjectsPage),
        matching: find.byType(ListView),
      );
      final chooserScroll = find.descendant(
        of: chooserList,
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(goal, 150, scrollable: chooserScroll);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(goal).controller!.text, isEmpty);
    }

    for (final (id, kind) in <(String, AivexusProjectKind)>[
      ('app', AivexusProjectKind.software),
      ('3d', AivexusProjectKind.cad),
      ('game', AivexusProjectKind.game),
    ]) {
      await openConstructor();
      await select(id);
      final chip = tester.widget<ChoiceChip>(
        find.byKey(Key('web_project_type_${kind.name}')),
      );
      expect(chip.selected, isTrue);
      expect(find.byKey(const Key('web_all_project_types')), findsOneWidget);
      await expectEmptyGoal();
      expect(tester.takeException(), isNull, reason: 'project chooser $id');
    }

    await openConstructor();
    await select('photo');
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('web_cad_from_photo'))).selected, isTrue);
    await expectEmptyGoal();
    await openConstructor();
    await select('web_only');
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Web')).value, isTrue);
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Android')).value, isFalse);
    await expectEmptyGoal();
    await openConstructor();
    await select('app');
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Web')).value, isFalse);
    await openConstructor();
    await select('3d');
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('web_cad_from_description'))).selected, isTrue);

    await openConstructor();
    await select('images');
    expect(find.byType(WorkshopWebImagePage), findsOneWidget);
    expect(tester.takeException(), isNull, reason: 'mobile Image Studio');
    // Flutter's pageBack helper searches for the English tooltip "Back".
    // Use the actual Material back control in the Italian-localized app.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await select('comics');
    expect(find.byType(WorkshopWebComicPage), findsOneWidget);
    expect(
      tester.widget<SegmentedButton<ComicInputMode>>(
        find.byKey(const Key('comic_character_mode')),
      ).direction,
      Axis.vertical,
    );
    expect(tester.takeException(), isNull, reason: 'mobile Comic Studio');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(await storage.loadAll(), isEmpty);
    expect(provider.calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Costruttore desktop rail is localized and does not start work',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final storage = await WorkshopWebProjectStorage.open();
    final provider = _CountingProvider();
    final controller = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    final language = WorkshopWebLanguage(initialCode: 'fr');
    final preference = WorkshopWebModelPreference();
    addTearDown(controller.dispose);
    addTearDown(language.dispose);
    addTearDown(preference.dispose);
    await tester.pumpWidget(WorkshopWebApp(
      checkpointStore: Future.value(InMemoryWorkshopCheckpointStore()),
      cloudHealth: Future.value(const WorkshopWebCloudBrokerHealth(
        capabilities: <WorkshopWebCloudCapability>{},
      )),
      chatController: controller,
      projectStorage: storage,
      language: language,
      modelPreference: preference,
    ));
    await tester.pumpAndSettle();

    final rail = find.byKey(const Key('web_desktop_navigation'));
    await tester.tap(find.descendant(
      of: rail,
      matching: find.text('Constructeur'),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web_constructor_menu')), findsOneWidget);
    expect(find.text('Applications'), findsOneWidget);
    expect(find.text('Applications · Web'), findsOneWidget);
    expect(find.text('Impression 3D · À partir d’une photo'), findsOneWidget);
    expect(find.text('Jeux vidéo'), findsOneWidget);
    expect(
      tester.widget<TextField>(
        find.byKey(const Key('web_constructor_brief')),
      ).decoration!.labelText,
      'Décrivez ce que vous voulez créer',
    );
    expect(find.text('Ouvrir le brouillon modifiable'), findsOneWidget);
    expect(await storage.loadAll(), isEmpty);
    expect(provider.calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Costruttore draft and chooser reset across account scopes only',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final ownerStorage = await WorkshopWebProjectStorage.open();
    final sameOwnerStorage = await WorkshopWebProjectStorage.open();
    final newScopeStorage =
        await WorkshopWebProjectStorage.open(accountScope: 'qa-scope-b');
    final provider = _CountingProvider();
    final controller = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    final language = WorkshopWebLanguage();
    final preference = WorkshopWebModelPreference();
    final checkpoint = Future<WorkshopCheckpointStore>.value(
      InMemoryWorkshopCheckpointStore(),
    );
    final health = Future.value(const WorkshopWebCloudBrokerHealth(
      capabilities: <WorkshopWebCloudCapability>{},
    ));
    final homeKey = GlobalKey();
    addTearDown(controller.dispose);
    addTearDown(language.dispose);
    addTearDown(preference.dispose);
    // Exercise the real Web home. Mount the owner first so the presence
    // service is never started by this account-switch widget fixture.
    Widget home(WorkshopWebProjectStorage storage) => MaterialApp(
          home: WorkshopWebLanguageScope(
            language: language,
            child: WorkshopWebHome(
              key: homeKey,
              checkpointStore: checkpoint,
              cloudHealth: health,
              chatController: controller,
              projectStorage: storage,
              language: language,
              modelPreference: preference,
            ),
          ),
        );
    await tester.pumpWidget(home(ownerStorage));
    await tester.pumpAndSettle();
    final homeState = tester.state(find.byType(WorkshopWebHome));

    Future<void> openConstructor() async {
      final rail = find.byKey(const Key('web_desktop_navigation'));
      await tester.tap(find.descendant(
        of: rail,
        matching: find.text('Costruttore'),
      ));
      await tester.pumpAndSettle();
    }

    await openConstructor();
    final composer = find.byKey(const Key('web_constructor_brief'));
    const privateFixture = 'Bozza sintetica del primo account';
    await tester.enterText(composer, privateFixture);
    await tester.pumpAndSettle();
    final composerController = tester.widget<TextField>(composer).controller!;
    // Replacing the storage object with the same account must keep the text.
    await tester.pumpWidget(home(sameOwnerStorage));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(WorkshopWebHome)), same(homeState));
    expect(tester.widget<TextField>(composer).controller, same(composerController));
    expect(composerController.text, privateFixture);

    final send = find.byKey(const Key('web_constructor_open_draft'));
    await tester.ensureVisible(send);
    await tester.tap(send);
    await tester.pumpAndSettle();
    final goal = find.byKey(const Key('web_project_goal'));
    final goalController = tester.widget<TextField>(goal).controller!;
    final title = find.byWidgetPredicate((widget) =>
        widget is TextField && widget.decoration?.labelText == 'Titolo');
    final titleController = tester.widget<TextField>(title).controller!;
    await tester.ensureVisible(title);
    await tester.enterText(title, 'Titolo sintetico precedente');
    await tester.pumpAndSettle();
    final webPlatform = find.widgetWithText(CheckboxListTile, 'Web');
    await tester.ensureVisible(webPlatform);
    await tester.tap(webPlatform);
    await tester.pumpAndSettle();
    expect(goalController.text, privateFixture);

    // Keep the same home/chooser state alive while changing the account scope.
    // The old hidden editor values must actually be cleared, not merely
    // covered by opening another new-project screen.
    await tester.pumpWidget(home(newScopeStorage));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(WorkshopWebHome)), same(homeState));
    expect(goalController.text, isEmpty);
    expect(titleController.text, isEmpty);
    await openConstructor();
    expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
    expect(tester.widget<TextField>(composer).controller,
        isNot(same(composerController)));
    await tester.tap(find.byKey(const Key('web_constructor_app')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(goal).controller!.text, isEmpty);
    expect(tester.widget<CheckboxListTile>(
      find.widgetWithText(CheckboxListTile, 'Web'),
    ).value, isFalse);
    expect(await ownerStorage.loadAll(), isEmpty);
    expect(await newScopeStorage.loadAll(), isEmpty);
    expect(provider.calls, 0);
    expect(tester.takeException(), isNull);
  });

  test('Costruttore conversation labels are localized in every supported language',
      () {
    final expected = <String, (String, String)>{
      'it': ('Scrivi cosa vuoi creare', 'Apri bozza modificabile'),
      'fr': ('Décrivez ce que vous voulez créer', 'Ouvrir le brouillon modifiable'),
      'en': ('Describe what you want to create', 'Open editable draft'),
      'es': ('Describe lo que quieres crear', 'Abrir borrador editable'),
    };
    for (final entry in expected.entries) {
      final language = WorkshopWebLanguage(initialCode: entry.key);
      expect(language.text('Scrivi cosa vuoi creare'), entry.value.$1);
      expect(language.text('Apri bozza modificabile'), entry.value.$2);
      language.dispose();
    }
  });

  testWidgets('one New Project chooser exposes App, 3D, Game, Images and Comics',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final storage = await WorkshopWebProjectStorage.open();
    final provider = _CountingProvider();
    final controller = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: WorkshopWebProjectsPage(
        controller: controller, storage: storage,
      )),
    ));
    await tester.pumpAndSettle();
    // Creative tools are no longer detached buttons above project history.
    expect(find.text('Fumetti • Beta privata'), findsNothing);
    expect(find.text('Image Studio'), findsNothing);

    await tester.tap(find.text('Nuovo progetto'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web_all_project_types')), findsOneWidget);
    expect(find.text('App'), findsOneWidget);
    expect(find.text('3D'), findsOneWidget);
    expect(find.text('Game'), findsOneWidget);
    expect(find.text('Immagini'), findsOneWidget);
    expect(find.text('Fumetti'), findsOneWidget);
    const expectedReadiness = <String, WorkshopWebProjectTypeReadiness>{
      'software': WorkshopWebProjectTypeReadiness.notWorking,
      'cad': WorkshopWebProjectTypeReadiness.inProgress,
      'game': WorkshopWebProjectTypeReadiness.notWorking,
      'images': WorkshopWebProjectTypeReadiness.inProgress,
      'comics': WorkshopWebProjectTypeReadiness.inProgress,
    };
    for (final entry in expectedReadiness.entries) {
      final chip = find.byKey(Key('web_project_type_${entry.key}'));
      final frame = find.ancestor(
        of: chip,
        matching: find.byType(WorkshopWebProjectTypeStatusFrame),
      );
      expect(frame, findsOneWidget);
      expect(
        tester.widget<WorkshopWebProjectTypeStatusFrame>(frame).readiness,
        entry.value,
        reason: entry.key,
      );
    }
    expect(find.byTooltip('Non funzionante'), findsNWidgets(2));
    expect(find.byTooltip('Lavori in corso'), findsNWidgets(3));
    expect(find.text('Lavori in corso'), findsOneWidget);
    expect(find.text('Non funzionante'), findsOneWidget);
    expect(
      tester.widget<ChoiceChip>(find.byKey(const Key('web_project_type_software')))
          .selected,
      isTrue,
      reason: 'readiness framing must not change the default selection',
    );
    // Creative workflows navigate to their existing editor, without
    // inserting a fake project or charging an inference quota.
    await tester.ensureVisible(find.byKey(const Key('web_project_type_comics')));
    await tester.tap(find.byKey(const Key('web_project_type_comics')));
    await tester.pumpAndSettle();
    expect(find.textContaining('AIVEXUS Fumetti'), findsOneWidget);
    expect((await storage.loadAll()), isEmpty);
    expect(provider.calls, 0);
  });

  testWidgets('one menu command opens New Project without resetting storage',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final storage = await WorkshopWebProjectStorage.open();
    final provider = _CountingProvider();
    final controller = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    addTearDown(controller.dispose);

    Widget page(int request) => MaterialApp(
      home: Scaffold(body: WorkshopWebProjectsPage(
        controller: controller, storage: storage,
        newProjectRequest: request,
      )),
    );
    await tester.pumpWidget(page(0));
    await tester.pumpAndSettle();
    expect(find.text('Tipo progetto'), findsNothing);
    await tester.pumpWidget(page(1));
    await tester.pumpAndSettle();
    expect(find.text('Tipo progetto'), findsOneWidget);
    expect(find.byKey(const Key('web_all_project_types')), findsOneWidget);
    expect(provider.calls, 0);
  });

  for (final testCase in <({
    String selector,
    String goalLabel,
    String button,
    String title,
    String detailLabel,
    AivexusProjectKind kind,
    List<String> platforms,
  })>[
    (
      selector: '3D',
      goalLabel: 'Cosa vuoi creare?',
      button: 'Continua nello Studio 3D',
      title: 'Supporto telefono',
      detailLabel: 'Apri Studio Stampa 3D',
      kind: AivexusProjectKind.cad,
      platforms: const <String>[],
    ),
    (
      selector: 'Game',
      goalLabel: 'Descrivi il gioco',
      button: 'Crea bozza Videogioco',
      title: 'Raccogli stelle',
      detailLabel: 'Apri AIVEXUS Studio',
      kind: AivexusProjectKind.game,
      platforms: const <String>['Web'],
    ),
  ]) {
    testWidgets(
      '${testCase.selector} creates and reopens a persistent domain draft without inference',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final storage = await WorkshopWebProjectStorage.open();
        final provider = _CountingProvider();
        final controller = WorkshopChatController(
          inferenceGateway: WorkshopInferenceGateway(provider: provider),
        );
        addTearDown(controller.dispose);
        String? studioBrief;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkshopWebProjectsPage(
                controller: controller,
                storage: storage,
                onOpenWebStudio: (projectId, brief) => studioBrief = brief,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Nuovo progetto'));
        await tester.pumpAndSettle();
        expect(find.text('Tipo progetto'), findsOneWidget);

        final chip = find.byKey(Key('web_project_type_${testCase.kind.name}'));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField).first, testCase.title);
        final goal = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText == testCase.goalLabel,
        );
        await tester.enterText(goal, 'Descrizione dominio persistente');
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text(testCase.button),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text(testCase.button));
        await tester.pumpAndSettle();

        if (testCase.kind == AivexusProjectKind.cad) {
          final preview = tester.widget<WorkshopWebCadPreviewPage>(find.byType(WorkshopWebCadPreviewPage));
          expect(preview.title, testCase.title);
          expect(preview.description, 'Descrizione dominio persistente');
          expect(preview.startOnOpen, isTrue);
          await tester.pageBack();
          await tester.pumpAndSettle();
        }
        expect(provider.calls, 0);
        final studioButton = find.widgetWithText(FilledButton, testCase.detailLabel);
        expect(find.text(testCase.detailLabel), findsWidgets);

        final reopened = await WorkshopWebProjectStorage.open();
        final projects = await reopened.loadAll();
        expect(projects, hasLength(1));
        expect(projects.single.title, testCase.title);
        expect(projects.single.projectKind, testCase.kind);
        expect(projects.single.extension?.kind, testCase.kind);
        expect(projects.single.platforms, testCase.platforms);

        await tester.tap(find.byIcon(Icons.arrow_back).first);
        await tester.pumpAndSettle();
        expect(find.text(testCase.title), findsOneWidget);
        expect(find.textContaining(testCase.kind == AivexusProjectKind.cad
            ? 'Stampa 3D'
            : 'Videogiochi'),
            findsWidgets);

        await tester.tap(find.text(testCase.title));
        await tester.pumpAndSettle();
        expect(find.text(testCase.detailLabel), findsWidgets);
        if (testCase.kind == AivexusProjectKind.game) {
          await tester.tap(studioButton);
          expect(studioBrief, startsWith('Crea un gioco 2D'));
          expect(studioBrief, endsWith('Descrizione dominio persistente'));
        }
        expect(provider.calls, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }


  testWidgets('3D has equal description and photo entries; photo needs no description',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final storage = await WorkshopWebProjectStorage.open();
    final provider = _CountingProvider();
    final controller = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: WorkshopWebProjectsPage(controller: controller, storage: storage),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Nuovo progetto'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('web_project_type_cad')));
    await tester.tap(find.byKey(const Key('web_project_type_cad')));
    await tester.pumpAndSettle();
    const fromPhoto = Key('web_cad_from_photo');
    const fromDescription = Key('web_cad_from_description');
    expect(find.byKey(fromDescription), findsOneWidget);
    expect(find.byKey(fromPhoto), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.byKey(fromDescription)).selected, isTrue);
    await tester.ensureVisible(find.byKey(fromPhoto));
    await tester.tap(find.byKey(fromPhoto));
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(find.byKey(fromPhoto)).selected, isTrue);
    expect(find.text('Dettagli della foto (facoltativi)'), findsOneWidget);

    await tester.ensureVisible(find.byType(TextField).first);
    await tester.enterText(find.byType(TextField).first, 'Oggetto personale');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Continua nello Studio 3D'), 200,
      scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Continua nello Studio 3D'));
    await tester.pumpAndSettle();
    final preview = tester.widget<WorkshopWebCadPreviewPage>(
      find.byType(WorkshopWebCadPreviewPage),
    );
    expect(preview.description, 'Da foto');
    expect(preview.title, 'Oggetto personale');
    expect(provider.calls, 0);

    // Saved brief preserves the chosen entrance without creating fake photo
    // input metadata, uploading a photo or claiming a completed project.
    final projects = await storage.loadAll();
    expect(projects, hasLength(1));
    expect(projects.single.goal, 'Da foto');
    expect(projects.single.status, WorkshopWebProjectStatus.draft);
    expect(projects.single.extension?.isReadOnly, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Apri Studio Stampa 3D'));
    await tester.tap(find.text('Apri Studio Stampa 3D'));
    await tester.pumpAndSettle();
    expect(tester.widget<WorkshopWebCadPreviewPage>(
      find.byType(WorkshopWebCadPreviewPage)).description, 'Da foto');
    expect(provider.calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'editing software locks project kind and preserves the existing identity',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final storage = await WorkshopWebProjectStorage.open();
      final createdAt = DateTime.utc(2026, 10, 12, 10);
      final original = await storage.saveProject(
        WorkshopWebProject(
          id: 'software-existing',
          title: 'App esistente',
          goal: 'Obiettivo iniziale',
          platforms: const <String>['Web'],
          status: WorkshopWebProjectStatus.proposalReady,
          progress: 0.10,
          currentPhase: 'Proposta pronta',
          currentItem: 'Attende approvazione del proprietario',
          createdAt: createdAt,
          updatedAt: createdAt,
          extension: AivexusProjectExtension.draft(
            AivexusProjectKind.software,
          ),
        ),
      );
      final provider = _CountingProvider();
      final controller = WorkshopChatController(
        inferenceGateway: WorkshopInferenceGateway(provider: provider),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WorkshopWebProjectsPage(
              controller: controller,
              storage: storage,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('App esistente'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Modifica progetto'));
      await tester.tap(find.text('Modifica progetto'));
      await tester.pumpAndSettle();

      final selector = tester.widget<SegmentedButton<AivexusProjectKind>>(
        find.byType(SegmentedButton<AivexusProjectKind>),
      );
      expect(selector.selected, <AivexusProjectKind>{AivexusProjectKind.software});
      expect(selector.onSelectionChanged, isNull);

      final goal = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.labelText == 'Cosa deve fare?',
      );
      await tester.scrollUntilVisible(
        goal,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(goal, 'Obiettivo aggiornato');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Prepara proposta'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Prepara proposta'));
      await tester.pumpAndSettle();

      final projects = await storage.loadAll();
      expect(projects, hasLength(1));
      expect(projects.single.id, original.id);
      expect(projects.single.createdAt, original.createdAt);
      expect(projects.single.projectKind, AivexusProjectKind.software);
      expect(projects.single.goal, 'Obiettivo aggiornato');
      expect(provider.calls, 1);
      expect(tester.takeException(), isNull);
    },
  );
}

final class _CountingProvider implements RuntimeInferenceProvider {
  int calls = 0;

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) async* {
    calls++;
    yield InferenceResponse.finalChunk(
      text: 'PROPOSAL: should not be used by domain drafts',
      tokensGenerated: 7,
      model: 'test-fixture',
    );
  }
}
