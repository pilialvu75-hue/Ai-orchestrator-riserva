import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/app_factory/workshop/workshop_chat_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_dashboard_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_dashboard_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_engine.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_pending_prompt_draft.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_recovery_coordinator.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_checkpoint_store.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';

void main() {
  testWidgets('new tab stays blank and a legacy draft is explicitly copied',
      (tester) async {
    final store = InMemoryWorkshopCheckpointStore();
    final legacy = WorkshopProductionRecoveryCoordinator(checkpointStore: store);
    await legacy.savePendingPrompt(
      instruction: 'Crea una stella.',
      title: 'Stella legacy',
      workspaceProjectId: 'project:legacy',
    );
    final scopeA = WorkshopDraftScope();
    final scopeB = WorkshopDraftScope();
    addTearDown(scopeA.dispose);
    addTearDown(scopeB.dispose);
    final a = WorkshopProductionRecoveryCoordinator(
      checkpointStore: store,
      draftScope: scopeA,
    );
    final b = WorkshopProductionRecoveryCoordinator(
      checkpointStore: store,
      draftScope: scopeB,
    );
    await a.savePendingPrompt(instruction: 'Primo tab', title: 'Tab A');

    final providerA = _CapturingProvider();
    final providerB = _CapturingProvider();
    final chatA = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: providerA),
      sessionId: 'draft-tab-a',
    );
    final chatB = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: providerB),
      sessionId: 'draft-tab-b',
    );
    addTearDown(chatA.dispose);
    addTearDown(chatB.dispose);

    Widget page(
      String key,
      WorkshopChatController chat,
      WorkshopProductionRecoveryCoordinator recovery,
      WorkshopDraftScope scope,
    ) => MaterialApp(home: WorkshopDashboardPage(
      key: ValueKey(key),
      chatController: chat,
      localOnly: true,
      loadPendingPrompt: recovery.loadPendingPrompt,
      loadSavedDrafts: recovery.listSavedDrafts,
      startNewDraftScope: scope.nextConversation,
      savePendingDraft: (draft) => recovery.savePendingPrompt(
        instruction: draft.instruction,
        title: draft.title,
        workspaceProjectId: draft.workspaceProjectId,
      ),
      clearPendingPrompt: recovery.clearPendingPrompt,
    ));

    String composer() =>
        tester.widget<TextField>(find.byType(TextField)).controller!.text;

    await tester.pumpWidget(page('A', chatA, a, scopeA));
    await tester.pumpAndSettle();
    expect(composer(), 'Primo tab');
    await tester.pumpWidget(page('B', chatB, b, scopeB));
    await tester.pumpAndSettle();
    expect(composer(), isEmpty);
    expect(providerB.requests, isEmpty);

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bozze salvate'));
    await tester.pumpAndSettle();
    expect(find.text('Stella legacy'), findsOneWidget);
    expect(find.text('Tab A'), findsNothing); // Another live tab is private.
    await tester.tap(find.text('Stella legacy'));
    await tester.pumpAndSettle();
    expect(composer(), 'Crea una stella.');
    expect(providerB.requests, isEmpty);
    expect(await b.loadPendingPrompt(), isNull);

    // Edited first request cannot inherit the legacy title or modify binding.
    const edited = 'Crea un registro spese offline.';
    await tester.enterText(find.byType(TextField), edited);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    final saved = (await b.loadPendingPrompt())!;
    expect(saved.instruction, edited);
    expect(saved.title, startsWith('Crea un registro spese'));
    expect(saved.workspaceProjectId, isNull);
    expect(providerB.requests.single.prompt, edited);
    expect(providerB.requests.single.isOffline, isTrue);
    expect((await a.loadPendingPrompt())!.instruction, 'Primo tab');
    expect((await legacy.loadPendingPrompt())!.workspaceProjectId, 'project:legacy');

    // Return to the same route/tab: its own text survives, not the other tab.
    await tester.pumpWidget(page('A', chatA, a, scopeA));
    await tester.pumpAndSettle();
    expect(composer(), 'Primo tab');
    expect(providerA.requests, isEmpty);
  });

  testWidgets('failed admission restores submitted prompt without automatic retry',
      (tester) async {
    final provider = _DeferredReplyProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    addTearDown(chat.dispose);
    final drafts = <WorkshopPendingPromptDraft>[];
    var cleared = 0;
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat, localOnly: true,
      savePendingDraft: (draft) async { drafts.add(draft); },
      clearPendingPrompt: () async { cleared++; },
    )));
    await tester.pumpAndSettle();
    const prompt = 'Crea una stella offline.';
    await tester.enterText(find.byType(TextField), prompt);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(provider.requests, hasLength(1));
    expect(drafts.single.instruction, prompt);
    provider.reply.complete(InferenceResponse.error(
      'Avviso: RAM/VRAM disponibile insufficiente o non verificabile.',
    ));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, prompt);
    expect(chat.messages.where((turn) => turn.role == ChatRole.user), isEmpty);
    expect(find.text('Sì, procedi'), findsNothing);
    expect(provider.requests, hasLength(1));
    expect(drafts, hasLength(1));
    expect(cleared, 0);
  });

  testWidgets('deferred draft save never clears or replaces newer typed text',
      (tester) async {
    for (final newerText in ['Nuova bozza ancora da inviare.', '']) {
      final provider = _DeferredReplyProvider();
      final chat = WorkshopChatController(
        inferenceGateway: WorkshopInferenceGateway(provider: provider),
      );
      addTearDown(chat.dispose);
      final saveGate = Completer<void>();
      final saved = <WorkshopPendingPromptDraft>[];
      await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
        key: ValueKey(newerText), chatController: chat, localOnly: true,
        savePendingDraft: (draft) async {
          saved.add(draft);
          await saveGate.future;
        },
      )));
      await tester.pumpAndSettle();
      const original = 'Prima richiesta da collaudare.';
      await tester.enterText(find.byType(TextField), original);
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(saved.single.instruction, original);
      expect(provider.requests, isEmpty);
      await tester.enterText(find.byType(TextField), newerText);
      saveGate.complete();
      await tester.pump();
      expect(provider.requests.single.prompt, original);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          newerText);
      provider.reply.complete(InferenceResponse.error('Memoria insufficiente.'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
          newerText);
      expect(provider.requests, hasLength(1));
      expect(saved, hasLength(1));
    }
  });

  testWidgets('late admission refusal never restores an old conversation',
      (tester) async {
    final provider = _DeferredReplyProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    addTearDown(chat.dispose);
    var newScopes = 0;
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat, localOnly: true,
      startNewDraftScope: () { newScopes++; },
      savePendingDraft: (_) async {},
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Vecchia richiesta offline.');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(provider.requests, hasLength(1));
    await tester.tap(find.byTooltip('Nuova conversazione'));
    await tester.pump();
    expect(newScopes, 1);
    provider.reply.complete(InferenceResponse.error('Memoria insufficiente.'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(provider.requests, hasLength(1));
  });

  testWidgets('late refusal does not overwrite a newer composer value',
      (tester) async {
    final provider = _DeferredReplyProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    addTearDown(chat.dispose);
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat, localOnly: true,
    )));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Prima richiesta.');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(provider.requests, hasLength(1));
    // Simulates a composer update by another UI callback while the old
    // request is completing, without sending the new text.
    tester.widget<TextField>(find.byType(TextField)).controller!.text =
        'Testo piu recente.';
    provider.reply.complete(InferenceResponse.error('Memoria insufficiente.'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Testo piu recente.');
    expect(provider.requests, hasLength(1));
  });

  testWidgets('same-conversation cancellation preserves prompt but success clears it',
      (tester) async {
    for (final (cancelled, response) in [
      (true, InferenceResponse.error('Inference cancelled.',
          state: InferenceTerminalState.cancelled)),
      (false, InferenceResponse.finalChunk(
          text: 'PROPOSAL: Stella offline.', tokensGenerated: 4, model: 'fixture')),
    ]) {
      final provider = _DeferredReplyProvider();
      final chat = WorkshopChatController(
        inferenceGateway: WorkshopInferenceGateway(provider: provider),
      );
      addTearDown(chat.dispose);
      await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
        key: ValueKey(cancelled), chatController: chat, localOnly: true,
      )));
      await tester.pumpAndSettle();
      const prompt = 'Stella di collaudo.';
      await tester.enterText(find.byType(TextField), prompt);
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(provider.requests, hasLength(1));
      provider.reply.complete(response);
      await tester.pumpAndSettle();
      final composer = find.byWidgetPredicate((widget) =>
          widget is TextField &&
          widget.decoration?.hintText == 'Scrivi al Cantiere...');
      expect(composer, findsOneWidget);
      expect(tester.widget<TextField>(composer).controller!.text,
          cancelled ? prompt : '');
      expect(provider.requests, hasLength(1));
      expect(find.text('Sì, procedi'), cancelled ? findsNothing : findsOneWidget);
    }
  });

  testWidgets('slow draft read parks old metadata without overwriting typed text',
      (tester) async {
    final provider = _CapturingProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    addTearDown(chat.dispose);
    final pendingLoad = Completer<WorkshopPendingPromptDraft?>();
    var parked = 0;
    WorkshopPendingPromptDraft? saved;
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat,
      localOnly: true,
      loadPendingPrompt: () => pendingLoad.future,
      startNewDraftScope: () { parked++; },
      savePendingDraft: (draft) async { saved = draft; },
    )));
    await tester.pump();
    const typed = 'Crea un calendario.';
    await tester.enterText(find.byType(TextField), typed);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(provider.requests, isEmpty);
    pendingLoad.complete(WorkshopPendingPromptDraft(
      instruction: 'Vecchio prompt',
      title: 'Vecchio titolo',
      workspaceProjectId: 'project:old',
      updatedAt: DateTime.utc(2026, 12, 24),
    ));
    await tester.pumpAndSettle();
    expect(parked, 1);
    expect(saved!.instruction, typed);
    expect(saved!.workspaceProjectId, isNull);
    expect(saved!.title, isNot('Vecchio titolo'));
    expect(provider.requests.single.prompt, typed);
  });

  testWidgets('owner modification preserves workspace and sends offline request',
      (tester) async {
    final provider = _CapturingProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    final dashboard = WorkshopDashboardController(engine: WorkshopEngine());
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);
    final original = dashboard.startProduction(
      title: 'Stella', instruction: 'Crea una stella.',
    );
    WorkshopPendingPromptDraft? saved;
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat,
      dashboardController: dashboard,
      localOnly: true,
      savePendingDraft: (draft) async { saved = draft; },
      closeProjectForNewConversation: () async {
        dashboard.forgetProduction();
        return true;
      },
    )));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Aumenta la stella a 140 pixel.');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modifica questo progetto'));
    await tester.pumpAndSettle();
    expect(saved!.workspaceProjectId, original.effectiveWorkspaceProjectId);
    expect(provider.requests.single.isOffline, isTrue);
    await tester.tap(find.text('Sì, procedi'));
    await tester.pumpAndSettle();
    final requestId = dashboard.state.requestId!;
    expect(dashboard.engine.planOf(requestId)!.effectiveWorkspaceProjectId,
        original.effectiveWorkspaceProjectId);
    expect(dashboard.engine.requestOf(requestId)!.operation, WorkshopOperation.modify);
    expect(dashboard.state.isProjectApproved, isTrue);
  });

  testWidgets(
      'production busy state disables composer and explains why',
      (tester) async {
    final provider = _CapturingProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'production-busy-composer',
    );
    addTearDown(chat.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopDashboardPage(
          chatController: chat,
          productionBusy: true,
        ),
      ),
    );
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.enabled, isFalse);
    expect(
      field.decoration?.hintText,
      'Cantiere in esecuzione…',
    );
    expect(find.byIcon(Icons.send), findsNothing);
    expect(provider.requests, isEmpty);
  });

  testWidgets('injected Workshop chat survives route disposal', (tester) async {
    final provider = _CapturingProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'route-stable-chat',
    );
    addTearDown(chat.dispose);

    chat.addSystemMessage('turno persistente');

    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopDashboardPage(
          chatController: chat,
        ),
      ),
    );
    await tester.pump();

    expect(
      chat.messages.any((turn) => turn.content == 'turno persistente'),
      isTrue,
    );

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();

    expect(
      chat.messages.any((turn) => turn.content == 'turno persistente'),
      isTrue,
    );

    chat.addSystemMessage('dopo il detach');
    expect(
      chat.messages.any((turn) => turn.content == 'dopo il detach'),
      isTrue,
    );
  });

  testWidgets(
      'new conversation cannot inherit an active project accidentally',
      (tester) async {
    final provider = _CapturingProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'project-conversation-boundary',
    );
    final dashboard = WorkshopDashboardController(
      engine: WorkshopEngine(),
    );
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);

    dashboard.startProduction(
      title: 'Vecchio progetto Wi-Fi',
      instruction: 'Analizza la sicurezza Wi-Fi.',
    );
    chat.addSystemMessage('cronologia vecchia');

    var closeCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopDashboardPage(
          chatController: chat,
          dashboardController: dashboard,
          closeProjectForNewConversation: () async {
            closeCalls += 1;
            dashboard.forgetProduction();
            return true;
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Nuova conversazione'));
    await tester.pumpAndSettle();

    expect(find.text('Continua progetto'), findsOneWidget);
    expect(find.text('Parcheggia e nuova'), findsOneWidget);
    expect(dashboard.state.hasProject, isTrue);
    expect(
      chat.messages.any((turn) => turn.content == 'cronologia vecchia'),
      isTrue,
    );

    await tester.tap(find.text('Continua progetto'));
    await tester.pumpAndSettle();

    expect(closeCalls, 0);
    expect(dashboard.state.hasProject, isTrue);
    expect(
      chat.messages.any((turn) => turn.content == 'cronologia vecchia'),
      isTrue,
    );

    await tester.tap(find.byTooltip('Nuova conversazione'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Parcheggia e nuova'));
    await tester.pumpAndSettle();

    expect(closeCalls, 1);
    expect(dashboard.state.hasProject, isFalse);
    expect(
      chat.messages.any((turn) => turn.content == 'cronologia vecchia'),
      isFalse,
    );
    expect(
      chat.messages.any((turn) => turn.content.startsWith('Ciao. Sono il Cantiere.')),
      isTrue,
    );
  });

  testWidgets(
      'new prompt closes old project and binds approval to current request',
      (tester) async {
    final provider = _CapturingProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'clean-new-request',
    );
    final dashboard = WorkshopDashboardController(
      engine: WorkshopEngine(),
    );
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);

    dashboard.startProduction(
      title: 'Vecchio contatore',
      instruction: 'Vecchia richiesta contatore.',
    );
    chat.addSystemMessage('cronologia del vecchio progetto');

    var closeCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopDashboardPage(
          chatController: chat,
          dashboardController: dashboard,
          closeProjectForNewConversation: () async {
            closeCalls += 1;
            dashboard.forgetProduction();
            return true;
          },
        ),
      ),
    );
    await tester.pump();

    const newPrompt =
        'Crea una nuova app note con aggiunta, modifica ed eliminazione.';

    await tester.enterText(find.byType(TextField), newPrompt);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    expect(find.text('Nuova richiesta'), findsOneWidget);
    expect(find.text('Parcheggia e usa nuovo prompt'), findsOneWidget);
    expect(provider.requests, isEmpty);

    await tester.tap(find.text('Parcheggia e usa nuovo prompt'));
    await tester.pumpAndSettle();

    expect(closeCalls, 1);
    expect(provider.requests, hasLength(1));
    expect(provider.requests.single.prompt, newPrompt);
    expect(
      chat.messages.any(
        (turn) => turn.content == 'cronologia del vecchio progetto',
      ),
      isFalse,
    );
    expect(
      chat.messages.any(
        (turn) => turn.role == ChatRole.user && turn.content == newPrompt,
      ),
      isTrue,
    );
    expect(find.text('Sì, procedi'), findsOneWidget);

    await tester.tap(find.text('Sì, procedi'));
    await tester.pumpAndSettle();

    final requestId = dashboard.state.requestId;
    expect(requestId, isNotNull);
    final request = dashboard.engine.requestOf(requestId!);
    expect(request, isNotNull);
    expect(request!.instruction, newPrompt);
    expect(dashboard.state.projectTitle, startsWith('Crea una nuova app note'));
    expect(dashboard.state.isProjectApproved, isTrue);
    expect(provider.requests, hasLength(1));
  });

  testWidgets(
      'clarification stays conversational and approval keeps original request',
      (tester) async {
    final provider = _SequenceProvider(<String>[
      'CLARIFY: Qual è la funzione principale?',
      'PROPOSAL: App per camminate con tracciamento percorso e distanza.',
    ]);
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'clarification-then-proposal',
    );
    final dashboard = WorkshopDashboardController(
      engine: WorkshopEngine(),
    );
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopDashboardPage(
          chatController: chat,
          dashboardController: dashboard,
        ),
      ),
    );
    await tester.pump();

    const initialRequest =
        'Fammi una app per accompagnare e registrare una camminata.';

    await tester.enterText(find.byType(TextField), initialRequest);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    expect(find.text('Qual è la funzione principale?'), findsOneWidget);
    expect(find.text('Sì, procedi'), findsNothing);

    await tester.enterText(
      find.byType(TextField),
      'Tracciare il percorso e la distanza.',
    );
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    expect(
      find.text('App per camminate con tracciamento percorso e distanza.'),
      findsOneWidget,
    );
    expect(find.text('Sì, procedi'), findsOneWidget);

    await tester.tap(find.text('Sì, procedi'));
    await tester.pumpAndSettle();

    final requestId = dashboard.state.requestId;
    expect(requestId, isNotNull);
    final request = dashboard.engine.requestOf(requestId!);
    expect(request, isNotNull);
    expect(request!.instruction, initialRequest);
    expect(
      request.context.single,
      contains('App per camminate con tracciamento percorso e distanza.'),
    );
  });

  testWidgets('owner selects and edits a clarification, then revises before approval',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final provider = _SequenceProvider(<String>[
      'CLARIFY: Quale comportamento?',
      'PROPOSAL: Una proposta del modello con dettagli estranei.',
      'PROPOSAL: Proposta aggiornata per la nuova richiesta.',
    ]);
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'owner-current-task-spec',
    );
    final dashboard = WorkshopDashboardController(engine: WorkshopEngine());
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat, dashboardController: dashboard,
    )));
    await tester.pump();

    const original = 'Crea una app per contare i libri.';
    const clarification = 'Il conteggio aumenta con un pulsante.';
    const revised = 'Crea una app per contare i libri con un pulsante +.';
    await tester.enterText(find.byType(TextField), original);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), clarification);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    final spec = find.byKey(const Key('workshop_owner_spec'));
    expect(tester.widget<TextField>(spec).controller!.text, original);
    expect(dashboard.state.requestId, isNull);
    await tester.tap(find.byKey(const Key('workshop_owner_spec_candidates')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(clarification).last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(spec).controller!.text, clarification);
    expect(find.text('Sì, procedi'), findsNothing);
    expect(dashboard.state.requestId, isNull);

    await tester.enterText(spec, List<String>.filled(1801, 'x').join());
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.ancestor(of: find.text('Rivedi proposta'), matching: find.byWidgetPredicate((widget) => widget is FilledButton)).first).onPressed, isNull);
    await tester.enterText(spec, revised);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rivedi proposta'));
    await tester.pumpAndSettle();
    expect(dashboard.state.requestId, isNull);
    expect(provider.requests, hasLength(3));
    expect(provider.requests.last.prompt, revised);
    expect(tester.widget<TextField>(spec).controller!.text, revised);

    await tester.tap(find.text('Sì, procedi'));
    await tester.pumpAndSettle();
    final request = dashboard.engine.requestOf(dashboard.state.requestId!);
    expect(request!.instruction, revised);
    expect(request.context.single, contains('Proposta aggiornata'));
    expect(request.context.single, isNot(contains('dettagli estranei')));
    expect(provider.requests, hasLength(3));
  });

  testWidgets('owner revision reservation preserves retry and unrelated composer',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final provider = _SequenceProvider(<String>[
      'PROPOSAL: Proposta iniziale.',
      'PROPOSAL: Proposta realmente aggiornata.',
    ]);
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'owner-revision-reservation',
    );
    final dashboard = WorkshopDashboardController(engine: WorkshopEngine());
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);
    final firstRevisionSave = Completer<void>();
    final secondRevisionSave = Completer<void>();
    final saved = <WorkshopPendingPromptDraft>[];
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat, dashboardController: dashboard,
      savePendingDraft: (draft) async {
        saved.add(draft);
        if (saved.length == 2) await firstRevisionSave.future;
        if (saved.length == 3) await secondRevisionSave.future;
      },
    )));
    await tester.pump();
    const original = 'Crea una app per contare i libri.';
    const revised = 'Crea una app con un contatore e reset.';
    const newerEdited = 'Crea una app con contatore e pulsante di reset.';
    const unsent = 'Questo testo del compositore non va cambiato.';
    await tester.enterText(find.byType(TextField), original);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final spec = find.byKey(const Key('workshop_owner_spec'));
    final composer = find.byWidgetPredicate((widget) => widget is TextField && widget.decoration?.hintText == 'Scrivi al Cantiere...');
    await tester.enterText(composer, unsent);
    await tester.enterText(spec, revised);
    await tester.pump();
    await tester.tap(find.text('Rivedi proposta'));
    await tester.pump();
    expect(saved, hasLength(2));
    expect(saved.last.instruction, revised);
    expect(provider.requests, hasLength(1));
    expect(dashboard.state.requestId, isNull);
    expect(tester.widget<TextField>(spec).enabled, isFalse);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'No')).onPressed, isNull);
    expect(tester.widget<FilledButton>(find.ancestor(of: find.text('Rivedi proposta'), matching: find.byWidgetPredicate((widget) => widget is FilledButton)).first).onPressed, isNull);
    firstRevisionSave.completeError(StateError('fixture save refusal'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(spec).controller!.text, revised);
    expect(tester.widget<TextField>(composer).controller!.text, unsent);
    expect(find.text('Sì, procedi'), findsNothing);
    expect(provider.requests, hasLength(1));

    // The independent composer remains editable, but neither pressing Send
    // nor keyboard submission may discard the required owner-spec retry.
    final sendButton = find.ancestor(
      of: find.byIcon(Icons.send),
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    ).first;
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);
    expect(tester.widget<TextField>(composer).enabled, isTrue);
    // The disabled button cannot invoke Send. Wait for the real transient
    // error to expire before exercising the editable composer/keyboard.
    final error = find.byType(SnackBar);
    expect(error, findsOneWidget);
    expect(find.textContaining('fixture save refusal'), findsOneWidget);
    await tester.pump(tester.widget<SnackBar>(error).duration);
    await tester.pumpAndSettle();
    expect(error, findsNothing);
    expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);
    expect(composer.hitTestable(), findsOneWidget);
    await tester.tap(composer.hitTestable());
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(saved, hasLength(2));
    expect(provider.requests, hasLength(1));
    expect(tester.widget<TextField>(spec).controller!.text, revised);
    expect(tester.widget<TextField>(composer).controller!.text, unsent);

    await tester.tap(find.text('Rivedi proposta'));
    await tester.pump();
    expect(saved, hasLength(3));
    // Simulate a queued editor change while the deferred persistence is
    // pending. The snapshot no longer agrees, so dispatch must not happen.
    tester.widget<TextField>(spec).controller!.text = newerEdited;
    secondRevisionSave.complete();
    await tester.pumpAndSettle();
    expect(provider.requests, hasLength(1));
    expect(dashboard.state.requestId, isNull);
    expect(tester.widget<TextField>(spec).controller!.text, newerEdited);
    expect(tester.widget<TextField>(composer).controller!.text, unsent);
    expect(find.text('Sì, procedi'), findsNothing);

    await tester.tap(find.text('Rivedi proposta'));
    await tester.pumpAndSettle();
    expect(saved.last.instruction, newerEdited);
    expect(provider.requests, hasLength(2));
    expect(provider.requests.last.prompt, newerEdited);
    expect(tester.widget<TextField>(composer).controller!.text, unsent);
    expect(tester.takeException(), isNull);
    expect(dashboard.state.requestId, isNull);
    await tester.tap(find.text('Sì, procedi'));
    await tester.pumpAndSettle();
    expect(dashboard.engine.requestOf(dashboard.state.requestId!)!.instruction, newerEdited);
    expect(provider.requests, hasLength(2));
  });

  testWidgets('explicit rejection abandons a failed owner revision without losing composer',
      (tester) async {
    final provider = _SequenceProvider(<String>[
      'PROPOSAL: Proposta iniziale.',
      'PROPOSAL: Proposta dopo una nuova discussione.',
    ]);
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    final dashboard = WorkshopDashboardController(engine: WorkshopEngine());
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);
    var saves = 0;
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat, dashboardController: dashboard,
      savePendingDraft: (_) async {
        if (++saves == 2) throw StateError('fixture save refusal');
      },
    )));
    await tester.pump();
    const original = 'Crea una app per contare i libri.';
    const unsent = 'Vorrei discuterne ancora.';
    await tester.enterText(find.byType(TextField), original);
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    final composer = find.byWidgetPredicate((widget) => widget is TextField &&
        widget.decoration?.hintText == 'Scrivi al Cantiere...');
    final spec = find.byKey(const Key('workshop_owner_spec'));
    await tester.enterText(composer, unsent);
    await tester.enterText(spec, 'Una richiesta modificata.');
    await tester.pump();
    await tester.tap(find.text('Rivedi proposta'));
    await tester.pumpAndSettle();
    expect(provider.requests, hasLength(1));
    expect(saves, 2);
    final error = find.byType(SnackBar);
    expect(error, findsOneWidget);
    expect(find.textContaining('fixture save refusal'), findsOneWidget);
    expect(find.text('No').hitTestable(), findsOneWidget);
    await tester.tap(find.text('No').hitTestable());
    await tester.pumpAndSettle();
    expect(spec, findsNothing);
    expect(tester.widget<TextField>(composer).controller!.text, unsent);
    // A floating SnackBar may still cover Send after rejecting. Let the
    // actual notification expire instead of tapping through its barrier.
    if (error.evaluate().isNotEmpty) {
      await tester.pump(tester.widget<SnackBar>(error).duration);
      await tester.pumpAndSettle();
    }
    expect(error, findsNothing);
    expect(find.byIcon(Icons.send).hitTestable(), findsOneWidget);
    await tester.tap(find.byIcon(Icons.send).hitTestable());
    await tester.pumpAndSettle();
    expect(saves, 3);
    expect(provider.requests, hasLength(2));
    expect(provider.requests.last.prompt, unsent);
    expect(tester.widget<TextField>(spec).controller!.text, original);
    expect(dashboard.state.requestId, isNull);
  });

  testWidgets('genuine revised clarification reopens composer with revised authority',
      (tester) async {
    final provider = _SequenceProvider(<String>[
      'PROPOSAL: Proposta iniziale.',
      'CLARIFY: Quale colore?',
      'PROPOSAL: Proposta con la precisazione.',
    ]);
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
    );
    final dashboard = WorkshopDashboardController(engine: WorkshopEngine());
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);
    await tester.pumpWidget(MaterialApp(home: WorkshopDashboardPage(
      chatController: chat, dashboardController: dashboard,
    )));
    await tester.pump();
    const revised = 'Crea una app per contare i libri con un pulsante.';
    await tester.enterText(find.byType(TextField), 'Crea una app contatore.');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    final spec = find.byKey(const Key('workshop_owner_spec'));
    await tester.enterText(spec, revised);
    await tester.pump();
    await tester.tap(find.text('Rivedi proposta'));
    await tester.pumpAndSettle();
    expect(spec, findsNothing);
    expect(find.text('Quale colore?'), findsOneWidget);
    expect(provider.requests, hasLength(2));
    await tester.enterText(find.byType(TextField), 'Blu.');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();
    expect(provider.requests, hasLength(3));
    expect(tester.widget<TextField>(spec).controller!.text, revised);
    await tester.tap(find.text('Sì, procedi'));
    await tester.pumpAndSettle();
    expect(dashboard.engine.requestOf(dashboard.state.requestId!)!.instruction, revised);
  });

  testWidgets('projects drawer delegates explicit project recovery', (tester) async {
    var openProjectsCalls = 0;
    final provider = _CapturingProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'projects-drawer-explicit-recovery',
    );
    addTearDown(chat.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopDashboardPage(
          chatController: chat,
          openProjects: () async {
            openProjectsCalls += 1;
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Icons.menu));
    await tester.pumpAndSettle();

    expect(find.text('Progetti'), findsOneWidget);
    expect(find.text('Riprendi un progetto salvato'), findsOneWidget);

    await tester.tap(find.text('Progetti'));
    await tester.pumpAndSettle();

    expect(openProjectsCalls, 1);
  });

  testWidgets('approving a proposal does not trigger a second chat inference',
      (tester) async {
    final provider = _CapturingProvider();
    final chat = WorkshopChatController(
      inferenceGateway: WorkshopInferenceGateway(provider: provider),
      sessionId: 'approval-single-inference',
    );
    final dashboard = WorkshopDashboardController(
      engine: WorkshopEngine(),
    );
    addTearDown(chat.dispose);
    addTearDown(dashboard.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: WorkshopDashboardPage(
          chatController: chat,
          dashboardController: dashboard,
        ),
      ),
    );
    await tester.pump();

    await tester.enterText(
      find.byType(TextField),
      'Crea una semplice app contatore con +, - e reset.',
    );
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    expect(provider.requests, hasLength(1));
    expect(find.text('Sì, procedi'), findsOneWidget);

    await tester.tap(find.text('Sì, procedi'));
    await tester.pumpAndSettle();

    expect(provider.requests, hasLength(1));
    expect(dashboard.state.isProjectApproved, isTrue);
    expect(dashboard.state.projectApproval?.projectId, dashboard.state.projectId);
    expect(
      chat.messages.where((turn) => turn.role == ChatRole.user),
      hasLength(1),
    );
    expect(
      chat.messages.any(
        (turn) =>
            turn.role == ChatRole.system &&
            turn.content.contains('Proposta approvata'),
      ),
      isTrue,
    );
  });
}

final class _DeferredReplyProvider implements RuntimeInferenceProvider {
  final requests = <InferenceRequest>[];
  final reply = Completer<InferenceResponse>();

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) async* {
    requests.add(request);
    yield await reply.future;
  }
}

final class _SequenceProvider implements RuntimeInferenceProvider {
  _SequenceProvider(this.replies);

  final List<String> replies;
  final List<InferenceRequest> requests = <InferenceRequest>[];
  int _index = 0;

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) async* {
    requests.add(request);
    if (_index >= replies.length) {
      throw StateError('Unexpected extra Workshop chat request.');
    }

    final reply = replies[_index++];

    yield InferenceResponse.finalChunk(
      text: reply,
      tokensGenerated: 8,
      model: 'fake-workshop',
    );
  }
}

final class _CapturingProvider implements RuntimeInferenceProvider {
  final List<InferenceRequest> requests = <InferenceRequest>[];

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) async* {
    requests.add(request);

    yield InferenceResponse.finalChunk(
      text: 'PROPOSAL: Proposta pronta per approvazione.',
      tokensGenerated: 4,
      model: 'fake-workshop',
    );
  }
}
