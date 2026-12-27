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
      expect(tester.takeException(), isNull, reason: 'project chooser $id');
    }

    await openConstructor();
    await select('photo');
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('web_cad_from_photo'))).selected, isTrue);
    await openConstructor();
    await select('web_only');
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Web')).value, isTrue);
    expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, 'Android')).value, isFalse);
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
    expect(await storage.loadAll(), isEmpty);
    expect(provider.calls, 0);
    expect(tester.takeException(), isNull);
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
