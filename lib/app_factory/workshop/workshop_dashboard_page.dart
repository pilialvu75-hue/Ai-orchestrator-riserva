import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_craft_audit_page.dart';
import 'package:ai_orchestrator/app/desktop/desktop_workspace_scope.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_read_aloud_button.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_assignments.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_app_emission_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_app_emissions_page.dart';
//import 'package:ai_orchestrator/app_factory/workshop/workshop_app_emission_manifest.dart';
//import 'package:ai_orchestrator/app_factory/workshop/workshop_app_emission_package.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_chat_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_project_title_deriver.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_dashboard_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_factory.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_preflight_inference_pipeline.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_pending_prompt_draft.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_progress_presentation.dart';
import 'package:ai_orchestrator/app_factory/models/workshop_model_selection_page.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';
import 'package:ai_orchestrator/features/module_library/presentation/module_library_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';

/// Interfaccia conversazionale principale del Cantiere.
///
/// Il Workshop non viene presentato come una semplice form.
///
/// Flusso:
///
///   Utente
///      ↓
///   Workshop Chat
///      ↓
///   WorkshopChatController
///      ↓
///   WorkshopInferenceGateway
///      ↓
///   RuntimeInferenceProvider
///      ↓
///   risposta del Cantiere
///
/// Quando l'utente conferma una proposta:
///
///   "Sì, procedi"
///        ↓
///   WorkshopDashboardController
///        ↓
///   WorkshopEngine
///        ↓
///   ProjectPlan / Task / Workspace
///
/// La pagina rimane una UI sottile:
///
/// - non esegue shell;
/// - non modifica direttamente il repository;
/// - non bypassa guard;
/// - non decide il provider LLM;
/// - non gestisce la Project Memory persistente.
///
/// La conversazione del Workshop è invece volutamente indipendente
/// dalla Chat Assistente.
class WorkshopDashboardPage extends StatefulWidget {
  const WorkshopDashboardPage({
    super.key,
    WorkshopAppEmissionController? emissionController,
    WorkshopDashboardController? dashboardController,
    WorkshopChatController? chatController,
    Future<bool> Function()? closeProjectForNewConversation,
    Future<void> Function()? openProjects,
    Future<void> Function(String instruction, String title)? savePendingPrompt,
    Future<void> Function(WorkshopPendingPromptDraft draft)? savePendingDraft,
    Future<WorkshopPendingPromptDraft?> Function()? loadPendingPrompt,
    Future<List<WorkshopPendingPromptDraft>> Function()? loadSavedDrafts,
    VoidCallback? startNewDraftScope,
    Future<void> Function()? clearPendingPrompt,
    Future<void> Function()? persistCurrentProject,
    List<WorkshopModelAssignment>? modelAssignments,
    this.productionBusy = false,
    this.localOnly = false,
    this.openEmittedApp,
    this.revealEmittedApp,
  }) : _emissionController = emissionController,
       _dashboardController = dashboardController,
       _chatController = chatController,
       _closeProjectForNewConversation = closeProjectForNewConversation,
       _openProjects = openProjects,
       _savePendingPrompt = savePendingPrompt,
       _savePendingDraft = savePendingDraft,
       _loadPendingPrompt = loadPendingPrompt,
       _loadSavedDrafts = loadSavedDrafts,
       _startNewDraftScope = startNewDraftScope,
       _clearPendingPrompt = clearPendingPrompt,
       _persistCurrentProject = persistCurrentProject,
       _providedModelAssignments = modelAssignments;

  final WorkshopAppEmissionController? _emissionController;
  final WorkshopDashboardController? _dashboardController;
  final WorkshopChatController? _chatController;
  final Future<bool> Function()? _closeProjectForNewConversation;
  final Future<void> Function()? _openProjects;
  final Future<void> Function(String instruction, String title)?
  _savePendingPrompt;
  final Future<void> Function(WorkshopPendingPromptDraft draft)? _savePendingDraft;
  final Future<WorkshopPendingPromptDraft?> Function()? _loadPendingPrompt;
  final Future<List<WorkshopPendingPromptDraft>> Function()? _loadSavedDrafts;
  final VoidCallback? _startNewDraftScope;
  final Future<void> Function()? _clearPendingPrompt;
  final Future<void> Function()? _persistCurrentProject;

  /// True while the production lifecycle is executing a task, build or repair.
  /// Conversation input is locked only for this interval; project controls and
  /// recovery remain owned by the production page.
  final bool productionBusy;
  final bool localOnly;
  final WorkshopEmissionAction? openEmittedApp;
  final WorkshopEmissionAction? revealEmittedApp;

  /// Configurazione esclusiva dei modelli del Cantiere.
  ///
  /// Non contiene e non modifica il modello dell'Assistente.
  final List<WorkshopModelAssignment>? _providedModelAssignments;
  List<WorkshopModelAssignment> get _modelAssignments =>
      _providedModelAssignments ??
      WorkshopModelAssignments.defaultsForPlatform(defaultTargetPlatform);

  @override
  State<WorkshopDashboardPage> createState() => _WorkshopDashboardPageState();
}

class _WorkshopDashboardPageState extends State<WorkshopDashboardPage> {
  late final WorkshopAppEmissionController _emissionController;

  late final WorkshopDashboardController? _dashboardController;

  late final WorkshopChatController _chatController;

  late final bool _ownsChatController;

  final TextEditingController _messageController = TextEditingController();
  final TextEditingController _ownerSpecController = TextEditingController();
  // Only actual accepted owner submissions in this conversation are candidates.
  final List<String> _ownerSpecCandidates = <String>[];
  String? _proposalInstruction;
  bool _ownerRevisionBusy = false;
  bool _ownerSpecRevisionRequired = false;
  static const int _maxOwnerSpecChars = 1800;

  final ScrollController _scrollController = ScrollController();

  bool _pendingConfirmation = false;

  String? _pendingInstruction;
  String? _pendingTitle;
  String? _pendingApprovedProposal;
  String? _pendingWorkspaceProjectId;
  String? _recoveredDraftInstruction;
  Future<void>? _initialDraftRecovery;
  // A late refusal cannot put a previous conversation's text into a new one.
  int _submissionEpoch = 0;
  int _composerTextRevision = 0;
  String _observedComposerText = '';

  void _onComposerTextChanged() {
    final text = _messageController.text;
    if (text == _observedComposerText) return;
    _observedComposerText = text;
    _composerTextRevision++;
  }

  @override
  void initState() {
    super.initState();
    _messageController.addListener(_onComposerTextChanged);

    _emissionController =
        widget._emissionController ?? WorkshopAppEmissionController();

    _dashboardController = widget._dashboardController;

    /*
     * Il gateway viene creato attraverso il WorkshopFactory.
     *
     * IMPORTANTE:
     *
     * il modello viene risolto dagli assignment del Cantiere,
     * non dalla configurazione della Chat Assistente.
     *
     * L'InferenceService può essere condiviso come infrastruttura
     * di basso livello, ma la selezione del modello rimane isolata.
     */
    _ownsChatController = widget._chatController == null;

    _chatController =
        widget._chatController ??
        WorkshopChatController(
          inferenceGateway: WorkshopFactory.createInferenceGateway(
            assignments: widget._modelAssignments,
          ),
          sessionId: 'workshop-chat:${DateTime.now().microsecondsSinceEpoch}',
        );

    _chatController.addListener(_onChatChanged);

    _dashboardController?.addListener(_onDashboardChanged);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _addWelcomeMessage();
        _initialDraftRecovery = _restorePendingPromptDraft();
      }
    });
  }

  @override
  void dispose() {
    _chatController.removeListener(_onChatChanged);

    _dashboardController?.removeListener(_onDashboardChanged);

    _messageController.removeListener(_onComposerTextChanged);
    _messageController.dispose();
    _ownerSpecController.dispose();
    _scrollController.dispose();

    if (_ownsChatController) {
      _chatController.clearConversation();
      _chatController.dispose();
    }

    // Injected production and chat state are owned above this route.
    // Route disposal must not terminate or erase the project lifecycle.

    super.dispose();
  }

  void _onChatChanged() {
    if (!mounted) {
      return;
    }

    setState(() {});

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollChatToBottom();
    });
  }

  void _onDashboardChanged() {
    if (!mounted) {
      return;
    }

    setState(() {});
  }

  void _addWelcomeMessage() {
    if (_chatController.hasMessages) {
      return;
    }

    _chatController.addSystemMessage(
      'Ciao. Sono il Cantiere. '
      'Dimmi cosa vuoi costruire e ne discuteremo insieme. '
      'Prima di iniziare la produzione ti mostrerò la proposta '
      'e aspetterò la tua conferma.',
      excludeFromContext: true,
    );
  }

  bool get _canRestoreDraft =>
      mounted &&
      !widget.productionBusy &&
      !_chatController.isBusy &&
      _dashboardController?.state.hasProject != true &&
      _pendingInstruction == null &&
      _messageController.text.trim().isEmpty;

  bool get _canChooseSavedDraft =>
      _canRestoreDraft &&
      !_chatController.messages.any((turn) => turn.role == ChatRole.user);

  Future<void> _restorePendingPromptDraft() async {
    final load = widget._loadPendingPrompt;
    if (load == null || !mounted || widget.productionBusy ||
        _dashboardController?.state.hasProject == true) return;

    try {
      final draft = await load();
      if (!mounted || draft == null) return;
      // A late storage response must never replace text the user already typed
      // or attach an earlier project's title/workspace to it. Park the old
      // saved draft before a fresh prompt can be saved over it.
      if (!_canRestoreDraft) {
        if (_pendingInstruction == null &&
            _dashboardController?.state.hasProject != true &&
            _messageController.text.trim().isNotEmpty) {
          widget._startNewDraftScope?.call();
        }
        return;
      }
      _applyRecoveredDraft(draft);
    } catch (error) {
      if (mounted) {
        _showError('Recupero della bozza non riuscito: $error');
      }
    }
  }

  void _applyRecoveredDraft(WorkshopPendingPromptDraft draft) {
    final instruction = draft.instruction.trim();
    final title = draft.title.trim();
    if (!_canRestoreDraft || instruction.isEmpty || title.isEmpty) return;

    setState(() {
      _pendingConfirmation = false;
      _pendingInstruction = instruction;
      _ownerSpecCandidates.clear();
      _ownerSpecController.clear();
      _ownerSpecRevisionRequired = false;
      _proposalInstruction = null;
      _pendingWorkspaceProjectId = draft.workspaceProjectId;
      _pendingTitle = title;
      _pendingApprovedProposal = null;
      _recoveredDraftInstruction = instruction;
      _messageController.text = instruction;
      _messageController.selection = TextSelection.collapsed(
        offset: _messageController.text.length,
      );
    });
    _chatController.addSystemMessage(
      'Bozza recuperata. Controllala e premi invia per riprovare.',
      excludeFromContext: true,
    );
  }

  Future<void> _chooseSavedDraft() async {
    await _initialDraftRecovery;
    if (!mounted) return;
    final load = widget._loadSavedDrafts;
    if (load == null) return;
    if (!_canChooseSavedDraft) {
      _showMessage('Apri una conversazione vuota per recuperare una bozza.');
      return;
    }
    try {
      final drafts = await load();
      if (!_canChooseSavedDraft) return;
      if (drafts.isEmpty) {
        _showMessage('Nessuna bozza da recuperare.');
        return;
      }
      final selected = await showDialog<WorkshopPendingPromptDraft>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: const Text('Bozze salvate'),
          children: <Widget>[
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Text('Apri una copia. La bozza originale resta salvata.'),
            ),
            for (final draft in drafts)
              SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext).pop(draft),
                child: ListTile(
                  title: Text(draft.title),
                  subtitle: Text(
                    '${draft.updatedAt.toLocal()}'
                    '${draft.workspaceProjectId == null ? '' : ' · modifica progetto'}',
                  ),
                ),
              ),
          ],
        ),
      );
      // Selection is read-only. Only sending the reviewed text saves it under
      // this conversation's own ID; the original draft is never removed.
      if (selected == null || !_canChooseSavedDraft) return;
      _applyRecoveredDraft(selected);
    } catch (error) {
      if (mounted) _showError('Recupero delle bozze non riuscito: $error');
    }
  }

  bool get _ownerRetryPending => _pendingConfirmation && _ownerSpecRevisionRequired;

  Future<void> _sendMessage() async {
    if (_ownerRevisionBusy || _ownerRetryPending) return;
    await _initialDraftRecovery;
    if (!mounted || _ownerRevisionBusy || _ownerRetryPending) return;
    final originalText = _messageController.text;
    final message = originalText.trim();
    final composerRevisionAtSubmit = _composerTextRevision;
    final startingSubmissionEpoch = _submissionEpoch;

    if (message.isEmpty || _chatController.isBusy) {
      return;
    }

    if (!await _prepareForNewRequest()) {
      return;
    }
    if (!mounted || _ownerRevisionBusy || _ownerRetryPending ||
        startingSubmissionEpoch != _submissionEpoch) return;

    _pendingConfirmation = false;
    final recoveredInstruction = _recoveredDraftInstruction;
    if (recoveredInstruction != null && message != recoveredInstruction) {
      // An edited recovered first prompt is a fresh request, not authority to
      // modify the previous project's workspace. Keep its saved source intact.
      widget._startNewDraftScope?.call();
      _pendingInstruction = null;
      _ownerSpecCandidates.clear();
      _ownerSpecController.clear();
      _ownerSpecRevisionRequired = false;
      _proposalInstruction = null;
      _pendingTitle = null;
      _pendingWorkspaceProjectId = null;
      _chatController.clearConversation();
      _addWelcomeMessage();
    }
    _recoveredDraftInstruction = null;
    if (!_chatController.messages.any((turn) => turn.role == ChatRole.user)) {
      _pendingInstruction = message;
      _ownerSpecCandidates.clear();
      _ownerSpecController.clear();
      _ownerSpecRevisionRequired = false;
    }
    _pendingInstruction ??= message;
    _pendingTitle ??= _deriveProjectTitle(_pendingInstruction);
    _pendingApprovedProposal = null;
    _proposalInstruction = null;

    final submissionEpoch = ++_submissionEpoch;
    final submittedInstruction = _pendingInstruction;
    final submittedTitle = _pendingTitle;
    final submittedWorkspace = _pendingWorkspaceProjectId;
    final submittedProject = _dashboardController?.state.requestId;
    final savePendingPrompt = widget._savePendingPrompt;
    final savePendingDraft = widget._savePendingDraft;
    if (savePendingPrompt != null || savePendingDraft != null) {
      try {
        if (savePendingDraft != null) {
          await savePendingDraft(WorkshopPendingPromptDraft(
            instruction: _pendingInstruction!,
            title: _pendingTitle!,
            updatedAt: DateTime.now().toUtc(),
            workspaceProjectId: _pendingWorkspaceProjectId,
          ));
        } else {
          if (_pendingWorkspaceProjectId != null) {
            throw StateError('Project modification draft persistence is unavailable.');
          }
          await savePendingPrompt!(_pendingInstruction!, _pendingTitle!);
        }
      } catch (error) {
        if (mounted) {
          _showError(
            'Il prompt non è stato inviato perché la bozza non può essere salvata: $error',
          );
        }
        return;
      }
    }

    if (!mounted || _ownerRevisionBusy || _ownerRetryPending ||
        submissionEpoch != _submissionEpoch) return;
    // The composer remains editable while preparation/persistence is
    // pending. Send the reviewed input once, but never clear newer text.
    final clearedBySubmission = _composerTextRevision == composerRevisionAtSubmit &&
        _messageController.text == originalText;
    if (clearedBySubmission) _messageController.clear();
    final composerRevisionAfterClear = _composerTextRevision;

    final result = await _chatController.send(message, isOffline: widget.localOnly);

    if (!mounted || _ownerRevisionBusy || _ownerRetryPending ||
        submissionEpoch != _submissionEpoch) {
      return;
    }

    if (result == null) {
      // The chat controller removes the unaccepted user turn. The persisted
      // draft is already saved above, but also leave the exact submitted
      // prompt visible for a deliberate retry. Never overwrite new typing or
      // restore an earlier project's/conversation's request.
      if (clearedBySubmission &&
          _composerTextRevision == composerRevisionAfterClear &&
          _messageController.text.isEmpty &&
          _pendingInstruction == submittedInstruction &&
          _pendingTitle == submittedTitle &&
          _pendingWorkspaceProjectId == submittedWorkspace &&
          _dashboardController?.state.requestId == submittedProject) {
        _messageController.value = TextEditingValue(
          text: message,
          selection: TextSelection.collapsed(offset: message.length),
        );
      }
      return;
    }

    // Only successful, actual user-authored submissions become selectable.
    // Never use the response text as an owner instruction or append candidates.
    if (message != _pendingInstruction && message.length <= _maxOwnerSpecChars &&
        !_ownerSpecCandidates.contains(message)) {
      if (_ownerSpecCandidates.length >= 8) _ownerSpecCandidates.removeAt(0);
      _ownerSpecCandidates.add(message);
    }
    if (_chatController.lastResponseReadyForApproval) {
      _pendingApprovedProposal = result.content.trim();
      _proposalInstruction = _pendingInstruction;
      _ownerSpecController.text = _pendingInstruction ?? '';
      _ownerSpecRevisionRequired = false;
      _pendingConfirmation = true;
    } else {
      _pendingApprovedProposal = null;
      _proposalInstruction = null;
      _pendingConfirmation = false;
    }

    setState(() {});
  }

  /// A free-form composer submission starts a new proposal. It must therefore
  /// never be allowed to inherit an already active Project/Task/Execution.
  ///
  /// The previous implementation let a second prompt run in the same chat
  /// while the old production controller still held a failed execution. The
  /// proposal looked new, but confirmation reused the first prompt/title and
  /// the old terminal execution exposed only "Riprova task".
  Future<bool> _prepareForNewRequest() async {
    final dashboardState = _dashboardController?.state;
    if (dashboardState?.hasProject != true) {
      return true;
    }

    final title = dashboardState?.projectTitle?.trim();
    final currentPlan = _dashboardController!.engine.planOf(dashboardState!.requestId!);
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Nuova richiesta'),
        content: Text(
          'Il progetto corrente'
          '${title == null || title.isEmpty ? '' : ' “$title”'} '
          'è ancora attivo. Puoi modificarlo mantenendo i suoi file, oppure '
          'parcheggiarlo e iniziare un progetto diverso.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Continua progetto'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop('modify'),
            child: const Text('Modifica questo progetto'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('new'),
            child: const Text('Parcheggia e usa nuovo prompt'),
          ),
        ],
      ),
    );

    if (choice == null || !mounted) {
      return false;
    }
    if (choice == 'modify' && currentPlan == null) {
      _showError('Il progetto da modificare non è disponibile. Riaprilo da Progetti.');
      return false;
    }

    final closeProject = widget._closeProjectForNewConversation;
    if (closeProject == null) {
      _showError(
        'Il progetto corrente non può essere parcheggiato da questa schermata.',
      );
      return false;
    }

    final closed = await closeProject();
    if (!closed || !mounted) {
      _showError(
        'Il progetto corrente non è stato parcheggiato. '
        'Il nuovo prompt non è stato inviato.',
      );
      return false;
    }

    setState(() {
      _pendingConfirmation = false;
      _pendingInstruction = null;
      _ownerSpecCandidates.clear();
      _ownerSpecController.clear();
      _ownerSpecRevisionRequired = false;
      _proposalInstruction = null;
      _pendingTitle = null;
      _pendingApprovedProposal = null;
      _recoveredDraftInstruction = null;
      _pendingWorkspaceProjectId = choice == 'modify'
          ? currentPlan?.effectiveWorkspaceProjectId
          : null;
      if (choice == 'modify') _pendingTitle = title;
    });

    _chatController.clearConversation();
    _addWelcomeMessage();

    return true;
  }

  // This is a revision of the pending proposal, never a request to park or
  // close a production project. Reserve the existing confirmation immediately
  // and do not call _prepareForNewRequest (which may close a project).
  Future<void> _reviseOwnerSpec(String spec) async {
    final dashboard = _dashboardController;
    if (_ownerRevisionBusy || !mounted || !_pendingConfirmation ||
        widget.productionBusy || _chatController.isBusy ||
        dashboard == null || dashboard.state.isBusy || dashboard.state.hasProject ||
        spec.isEmpty || spec.length > _maxOwnerSpecChars ||
        spec != _ownerSpecController.text.trim() ||
        (!_ownerSpecRevisionRequired && _pendingApprovedProposal == null)) return;
    final originalInstruction = _pendingInstruction;
    final title = _pendingTitle;
    final workspace = _pendingWorkspaceProjectId;
    final requestId = dashboard.state.requestId;
    if (title == null || title.trim().isEmpty || originalInstruction == null) {
      _showError('La richiesta o il nome del progetto non sono disponibili.');
      return;
    }
    final epoch = ++_submissionEpoch;
    // Keep the editor visible even after invalidating the old proposal. The
    // old proposal can never be approved after a revision attempt.
    setState(() {
      _ownerRevisionBusy = true;
      _ownerSpecRevisionRequired = true;
      _pendingApprovedProposal = null;
      _proposalInstruction = null;
    });
    String? expectedInstruction = originalInstruction;
    bool sameScope() =>
        mounted && _submissionEpoch == epoch && _ownerRevisionBusy &&
        _pendingConfirmation && _pendingInstruction == expectedInstruction &&
        _pendingTitle == title && _pendingWorkspaceProjectId == workspace &&
        dashboard.state.requestId == requestId && !dashboard.state.hasProject &&
        !dashboard.state.isBusy && !widget.productionBusy;
    bool currentEditor() => sameScope() && _ownerSpecController.text.trim() == spec;
    try {
      if (!currentEditor() || _chatController.isBusy) return;
      final saveDraft = widget._savePendingDraft;
      final savePrompt = widget._savePendingPrompt;
      if (saveDraft != null) {
        await saveDraft(WorkshopPendingPromptDraft(
          instruction: spec,
          title: title,
          updatedAt: DateTime.now().toUtc(),
          workspaceProjectId: workspace,
        ));
      } else if (savePrompt != null) {
        if (workspace != null) {
          throw StateError('Project modification draft persistence is unavailable.');
        }
        await savePrompt(spec, title);
      }
      // Never dispatch stale text or attach it to a changed project, even if a
      // save callback finished after the editor or conversation changed.
      if (!currentEditor() || _chatController.isBusy) return;
      _pendingInstruction = spec;
      expectedInstruction = spec;
      final result = await _chatController.send(spec, isOffline: widget.localOnly);
      if (!currentEditor()) return;
      if (result == null) {
        _showError('La proposta non è stata aggiornata. Riprova dalla richiesta visibile.');
        return;
      }
      if (_chatController.lastResponseReadyForApproval) {
        final proposal = result.content.trim();
        if (proposal.isEmpty) return;
        _pendingApprovedProposal = proposal;
        _proposalInstruction = spec;
        _ownerSpecRevisionRequired = false;
      } else {
        // A genuine clarification can continue in the ordinary composer;
        // the explicitly chosen owner specification remains authoritative.
        _pendingConfirmation = false;
      }
    } catch (error) {
      if (currentEditor()) {
        // Never restore into or overwrite the unrelated chat composer. The
        // edited owner specification stays in this card for deliberate retry.
        _showError('Impossibile aggiornare la proposta: $error');
      }
    } finally {
      if (mounted && _ownerRevisionBusy) {
        setState(() => _ownerRevisionBusy = false);
      }
    }
  }

  Future<void> _confirmProposal() async {
    final controller = _dashboardController;

    if (controller == null) {
      _showError('Il controller del Cantiere non è collegato.');
      return;
    }

    final instruction = _pendingInstruction?.trim();
    final ownerSpec = _ownerSpecController.text.trim();
    if (_ownerRevisionBusy || !_pendingConfirmation || _chatController.isBusy ||
        widget.productionBusy || controller.state.isBusy || controller.state.hasProject ||
        ownerSpec.isEmpty || ownerSpec.length > _maxOwnerSpecChars) return;
    if (_ownerSpecRevisionRequired || ownerSpec != instruction) {
      await _reviseOwnerSpec(ownerSpec);
      return;
    }
    if (_pendingApprovedProposal == null ||
        _proposalInstruction?.trim() != instruction) return;

    if (instruction == null || instruction.isEmpty) {
      _showError('Non è disponibile una richiesta da avviare.');
      return;
    }

    final title = _pendingTitle?.trim();
    if (title == null || title.isEmpty) {
      _showError('Inserisci un nome per l\'app o il progetto.');
      return;
    }

    setState(() {
      _pendingConfirmation = false;
    });

    try {
      final approvedProposal = _pendingApprovedProposal?.trim();

      await controller.startPlannedProduction(
        title: title,
        instruction: instruction,
        workspaceProjectId: _pendingWorkspaceProjectId,
        isOffline: widget.localOnly,
        context: approvedProposal == null || approvedProposal.isEmpty
            ? const <String>[]
            : <String>[
                WorkshopPreflightInferencePipeline.approvedProposalContextEntry(
                  approvedProposal,
                ),
              ],
      );
      controller.approveCurrentProject();

      final persistCurrentProject = widget._persistCurrentProject;
      if (persistCurrentProject != null) {
        await persistCurrentProject();
        await widget._clearPendingPrompt?.call();
      }

      _chatController.addSystemMessage(
        'Proposta approvata. '
        'Preparazione della produzione avviata.',
        excludeFromContext: true,
      );

      try {
        await controller.prepareNextTask();
      } catch (error) {
        _chatController.addSystemMessage(
          'Il progetto è stato pianificato, ma il primo task '
          'non può ancora essere aperto nello spazio di lavoro: '
          '$error',
          excludeFromContext: true,
        );
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _pendingInstruction = null;
        _ownerSpecCandidates.clear();
        _ownerSpecController.clear();
        _ownerSpecRevisionRequired = false;
        _proposalInstruction = null;
        _pendingTitle = null;
        _pendingApprovedProposal = null;
        _pendingWorkspaceProjectId = null;
        _recoveredDraftInstruction = null;
      });

      _showMessage('Produzione approvata e preparazione avviata.');
    } catch (error) {
      if (!mounted) {
        return;
      }

      _pendingConfirmation = true;

      _showError('Impossibile avviare la produzione: $error');
    }
  }

  void _rejectProposal() {
    if (!mounted || _ownerRevisionBusy) {
      return;
    }

    setState(() {
      _submissionEpoch++;
      _pendingConfirmation = false;
      _pendingApprovedProposal = null;
      _proposalInstruction = null;
      _ownerSpecRevisionRequired = false;
      _ownerSpecController.clear();
      _ownerSpecCandidates.clear();
    });

    // Explicit abandonment permits normal conversation again without erasing
    // text the owner already typed in the independent composer.
    if (_messageController.text.trim().isEmpty) {
      _messageController.text = 'No. Voglio modificare la proposta: ';
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        FocusScope.of(context).requestFocus(_messageFocusNode);

        _messageController.selection = TextSelection.fromPosition(
          TextPosition(offset: _messageController.text.length),
        );
      }
    });
  }

  Future<void> _openModelSelection() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const WorkshopModelSelectionPage(),
      ),
    );

    if (!mounted) {
      return;
    }

    /*
     * La configurazione viene salvata persistentemente dalla
     * schermata di selezione.
     *
     * Il gateway della conversazione corrente è intenzionalmente
     * immutabile per evitare di cambiare modello mentre un runtime
     * può essere ancora in uso.
     *
     * La nuova configurazione verrà applicata alla prossima apertura
     * del Cantiere.
     */
    _showMessage(
      'Configurazione modelli salvata. '
      'Riapri il Cantiere per applicarla alla nuova conversazione.',
    );
  }

  Future<void> _startNewConversation() async {
    if (_ownerRevisionBusy) return;
    await _initialDraftRecovery;
    if (!mounted || _ownerRevisionBusy) {
      return;
    }

    final desktopWorkspace = DesktopWorkspaceScope.maybeOf(context);
    if (desktopWorkspace != null) {
      desktopWorkspace.openNewCantiereTab();
      return;
    }

    final dashboardState = _dashboardController?.state;
    if (dashboardState?.hasProject == true) {
      final title = dashboardState?.projectTitle?.trim();
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Nuova conversazione'),
          content: Text(
            'Il progetto corrente'
            '${title == null || title.isEmpty ? '' : ' “$title”'} '
            'è ancora collegato al Cantiere. Per evitare di mescolare '
            'conversazioni, task ed esecuzioni, deve essere parcheggiato '
            'esplicitamente prima di iniziarne uno nuovo.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Continua progetto'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Parcheggia e nuova'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) {
        return;
      }

      final closeProject = widget._closeProjectForNewConversation;
      if (closeProject == null) {
        _showError(
          'Il progetto corrente non può essere parcheggiato da questa schermata.',
        );
        return;
      }

      final closed = await closeProject();
      if (!closed || !mounted) {
        _showError(
          'Il progetto corrente non è stato parcheggiato. '
          'La conversazione resta invariata.',
        );
        return;
      }
    }

    setState(() {
      _submissionEpoch++;
      _pendingConfirmation = false;
      _pendingInstruction = null;
      _ownerSpecCandidates.clear();
      _ownerSpecController.clear();
      _ownerSpecRevisionRequired = false;
      _proposalInstruction = null;
      _pendingTitle = null;
      _pendingApprovedProposal = null;
      _pendingWorkspaceProjectId = null;
      _recoveredDraftInstruction = null;
    });

    final nextDraftScope = widget._startNewDraftScope;
    if (nextDraftScope != null) {
      nextDraftScope();
    } else {
      await widget._clearPendingPrompt?.call();
    }

    _chatController.clearConversation();
    _addWelcomeMessage();

    _messageController.clear();

    _showMessage('Nuova conversazione del Cantiere.');
  }

  String _deriveProjectTitle(String? instruction) =>
      WorkshopProjectTitleDeriver.derive(instruction);

  final FocusNode _messageFocusNode = FocusNode();

  void _showMessage(String message) {
    if (!mounted) {
      return;
    }

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _showError(String message) {
    if (!mounted) {
      return;
    }

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  void _scrollChatToBottom() {
    if (!_scrollController.hasClients) {
      return;
    }

    final position = _scrollController.position;

    _scrollController.animateTo(
      position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _refresh() {
    if (!mounted) {
      return;
    }

    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final emissionState = _emissionController.state;

    final dashboardState = _dashboardController?.state;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Cantiere'),
        actions: <Widget>[
          IconButton(
            tooltip: 'Modelli AI del Cantiere',
            onPressed: _openModelSelection,
            icon: const Icon(Icons.psychology_outlined),
          ),
          IconButton(
            tooltip: 'Nuova conversazione',
            onPressed: _startNewConversation,
            icon: const Icon(Icons.add_comment_outlined),
          ),
          IconButton(
            tooltip: 'Aggiorna',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: <Widget>[
          _WorkshopProjectBar(
            dashboardState: dashboardState,
            chatController: _chatController,
          ),
          Expanded(
            child: _WorkshopConversationView(
              controller: _chatController,
              scrollController: _scrollController,
            ),
          ),
          if (_pendingConfirmation)
            _WorkshopProposalActions(
              busy: _ownerRevisionBusy || widget.productionBusy ||
                  _chatController.isBusy || dashboardState?.isBusy == true,
              initialTitle: _pendingTitle ?? '',
              ownerSpecController: _ownerSpecController,
              maxOwnerSpecChars: _maxOwnerSpecChars,
              ownerSpecCandidates: List<String>.unmodifiable(_ownerSpecCandidates),
              ownerSpecChanged: _ownerSpecRevisionRequired ||
                  _ownerSpecController.text.trim() != _pendingInstruction?.trim(),
              onOwnerSpecChanged: () => setState(() {}),
              onOwnerSpecSelected: (value) {
                if (_ownerRevisionBusy) return;
                _ownerSpecController.text = value;
                setState(() {});
              },
              onTitleChanged: (value) {
                _pendingTitle = value;
              },
              onConfirm: _confirmProposal,
              onReject: _rejectProposal,
            ),
          _WorkshopComposer(
            controller: _messageController,
            focusNode: _messageFocusNode,
            busy:
                _ownerRevisionBusy ||
                _chatController.isBusy ||
                dashboardState?.isBusy == true ||
                widget.productionBusy,
            busyHint: widget.productionBusy ? 'Cantiere in esecuzione…' : null,
            sendBlocked: _ownerRetryPending,
            onSend: _sendMessage,
          ),
          _WorkshopBottomStatus(
            chatController: _chatController,
            dashboardState: dashboardState,
          ),
        ],
      ),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(top: 12),
            children: <Widget>[
              const DrawerHeader(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    Icon(Icons.construction, size: 42),
                    SizedBox(height: 6),
                    Text(
                      'Cantiere',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text('Factory / Code Studio'),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.chat_outlined),
                title: const Text('Conversazione'),
                onTap: () {
                  Navigator.of(context).pop();
                },
              ),
              ListTile(
                leading: const Icon(Icons.folder_copy_outlined),
                title: const Text('Progetti'),
                subtitle: const Text('Riprendi un progetto salvato'),
                onTap: () {
                  Navigator.of(context).pop();

                  widget._openProjects?.call();
                },
              ),
              if (widget._loadSavedDrafts != null)
                ListTile(
                  leading: const Icon(Icons.restore_outlined),
                  title: const Text('Bozze salvate'),
                  subtitle: const Text('Recupera una copia in una nuova conversazione'),
                  onTap: () {
                    Navigator.of(context).pop();
                    _chooseSavedDraft();
                  },
                ),
              ListTile(
                leading: const Icon(Icons.psychology_outlined),
                title: const Text('Modelli AI'),
                onTap: () {
                  Navigator.of(context).pop();

                  _openModelSelection();
                },
              ),
              ListTile(
                leading: const Icon(Icons.extension_outlined),
                title: const Text('Moduli'),
                onTap: () {
                  Navigator.of(context).pop();

                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const ModuleLibraryPage(),
                    ),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text(
                  'App emesse '
                  '(${emissionState.totalPackages})',
                ),
                onTap: () {
                  Navigator.of(context).pop();

                  Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => WorkshopAppEmissionsPage(
                      packages: _emissionController.recent(limit: emissionState.totalPackages),
                      openApp: widget.openEmittedApp,
                      revealFiles: widget.revealEmittedApp,
                    ),
                  ));
                },
              ),
              ListTile(
                leading: const Icon(Icons.fact_check_outlined),
                title: const Text('Audit Craft Anything'),
                subtitle: const Text('Importa evidenze locali'),
                enabled: !widget.productionBusy,
                onTap: widget.productionBusy
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const WorkshopCraftAuditPage(),
                          ),
                        );
                      },
              ),
              ListTile(
                leading: const Icon(Icons.bug_report_outlined),
                title: const Text('Diagnostica'),
                onTap: () {
                  Navigator.of(context).pop();

                  _showDiagnostics(emissionState);
                },
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.home_outlined),
                title: const Text('Menu principale'),
                subtitle: const Text('Torna alla home di AI Orchestrator'),
                onTap: () {
                  Navigator.of(context).pop();

                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) {
                      Navigator.of(context).maybePop();
                    }
                  });
                },
              ),
              ListTile(
                leading: const Icon(Icons.refresh),
                title: const Text('Nuova conversazione'),
                onTap: () {
                  Navigator.of(context).pop();

                  _startNewConversation();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showDiagnostics(WorkshopAppEmissionState state) {
    final diagnostics = _emissionController.diagnostics();

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Diagnostica Cantiere',
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  ...diagnostics.entries.map(
                    (entry) => _WorkshopInfoRow(
                      label: entry.key,
                      value: _formatDiagnosticValue(entry.value),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String _formatDiagnosticValue(Object? value) {
    if (value == null) {
      return '—';
    }

    return value.toString();
  }
}

class _WorkshopProjectBar extends StatelessWidget {
  const _WorkshopProjectBar({
    required this.dashboardState,
    required this.chatController,
  });

  final WorkshopDashboardControllerState? dashboardState;

  final WorkshopChatController chatController;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final stage = dashboardState?.stage;

    final presentationStage =
        dashboardState?.progressPresentationStage ?? stage;

    final model = chatController.lastModel;

    final progress = WorkshopProgressPresentation.displayValue(
      authoritativeProgress: dashboardState?.progress ?? 0,
      completedTasks: dashboardState?.completedTasks ?? 0,
      totalTasks: dashboardState?.totalTasks ?? 0,
      stage: presentationStage,
      actualStage: stage,
    );

    final progressPercent = (progress * 100).round();

    return Material(
      elevation: 1,
      color: theme.colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: dashboardState?.isBusy == true
                        ? theme.colorScheme.tertiary
                        : theme.colorScheme.primary,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    dashboardState?.projectTitle ?? 'Nuova produzione',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (model != null && model.trim().isNotEmpty)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        model,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 7),
            _WorkshopStageStrip(currentStage: presentationStage),
            if (dashboardState?.hasProject == true) ...<Widget>[
              const SizedBox(height: 7),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Semantics(
                      label: 'Avanzamento Cantiere',
                      value: '$progressPercent%',
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: SizedBox(
                          height: 8,
                          child: Stack(
                            fit: StackFit.expand,
                            children: <Widget>[
                              ColoredBox(
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.16,
                                ),
                              ),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: FractionallySizedBox(
                                  widthFactor: progress,
                                  heightFactor: 1,
                                  child: ColoredBox(
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text('$progressPercent%', style: theme.textTheme.labelSmall),
                  const SizedBox(width: 8),
                  Text(
                    '${dashboardState!.completedTasks}/${dashboardState!.totalTasks} task',
                    style: theme.textTheme.labelSmall,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _WorkshopStageStrip extends StatelessWidget {
  const _WorkshopStageStrip({required this.currentStage});

  final WorkshopStage? currentStage;

  @override
  Widget build(BuildContext context) {
    final labels = <String>[
      'Idea',
      'Analisi',
      'Piano',
      'Costruzione',
      'Test',
      'Build',
    ];

    final activeIndex = _stageIndex(currentStage);

    return SizedBox(
      height: 6,
      child: Row(
        children: List<Widget>.generate(labels.length, (index) {
          final active = activeIndex >= index;

          return Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                right: index == labels.length - 1 ? 0 : 3,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: active
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(20),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  int _stageIndex(WorkshopStage? stage) {
    if (stage == null) {
      return 0;
    }

    switch (stage) {
      case WorkshopStage.requested:
        return 0;
      case WorkshopStage.analysis:
        return 1;
      case WorkshopStage.planning:
        return 2;
      case WorkshopStage.implementation:
        return 3;
      case WorkshopStage.review:
        return 4;
      case WorkshopStage.validation:
        return 4;
      case WorkshopStage.completed:
        return 5;
      case WorkshopStage.blocked:
        return 2;
      case WorkshopStage.cancelled:
        return 0;
    }
  }
}

class _WorkshopConversationView extends StatelessWidget {
  const _WorkshopConversationView({
    required this.controller,
    required this.scrollController,
  });

  final WorkshopChatController controller;

  final ScrollController scrollController;

  @override
  Widget build(BuildContext context) {
    final messages = controller.messages;

    if (messages.isEmpty) {
      return const Center(child: Text('Scrivi cosa vuoi costruire.'));
    }

    return ListView.builder(
      controller: scrollController,
      padding: const EdgeInsets.fromLTRB(12, 18, 12, 16),
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: messages.length,
      itemBuilder: (context, index) {
        final turn = messages[index];

        return _WorkshopChatBubble(turn: turn);
      },
    );
  }
}

class _WorkshopChatBubble extends StatelessWidget {
  const _WorkshopChatBubble({required this.turn});

  final ChatTurn turn;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final isUser = turn.role == ChatRole.user;

    final isSystem = turn.role == ChatRole.system;

    if (isSystem) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.6,
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.construction_outlined,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(turn.content, style: theme.textTheme.bodyMedium),
              ),
            ],
          ),
        ),
      );
    }

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 640),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(15, 11, 15, 11),
        decoration: BoxDecoration(
          color: isUser
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(18),
            topRight: const Radius.circular(18),
            bottomLeft: Radius.circular(isUser ? 18 : 4),
            bottomRight: Radius.circular(isUser ? 4 : 18),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(turn.content, style: theme.textTheme.bodyLarge),
            if (turn.role == ChatRole.assistant &&
                turn.content.trim().isNotEmpty)
              Align(
                alignment: Alignment.centerRight,
                child: WorkshopReadAloudButton(text: turn.content),
              ),
          ],
        ),
      ),
    );
  }
}

class _WorkshopProposalActions extends StatelessWidget {
  const _WorkshopProposalActions({
    required this.busy,
    required this.initialTitle,
    required this.ownerSpecController,
    required this.maxOwnerSpecChars,
    required this.ownerSpecCandidates,
    required this.ownerSpecChanged,
    required this.onOwnerSpecChanged,
    required this.onOwnerSpecSelected,
    required this.onTitleChanged,
    required this.onConfirm,
    required this.onReject,
  });

  final bool busy;
  final String initialTitle;
  final TextEditingController ownerSpecController;
  final int maxOwnerSpecChars;
  final List<String> ownerSpecCandidates;
  final bool ownerSpecChanged;
  final VoidCallback onOwnerSpecChanged;
  final ValueChanged<String> onOwnerSpecSelected;
  final ValueChanged<String> onTitleChanged;
  final VoidCallback onConfirm;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final spec = ownerSpecController.text.trim();
    final validSpec = spec.isNotEmpty && spec.length <= maxOwnerSpecChars;

    return Material(
      color: theme.colorScheme.surface,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextFormField(
              initialValue: initialTitle,
              enabled: !busy,
              maxLength: 48,
              onChanged: onTitleChanged,
              decoration: const InputDecoration(
                labelText: 'Nome app / progetto',
                helperText:
                    'Puoi modificare il nome prima di avviare la produzione.',
                isDense: true,
              ),
            ),
            TextField(
              key: const Key('workshop_owner_spec'),
              controller: ownerSpecController,
              enabled: !busy,
              minLines: 1,
              maxLines: 3,
              onChanged: (_) => onOwnerSpecChanged(),
              decoration: InputDecoration(
                labelText: 'Richiesta da realizzare (solo testo tuo)',
                isDense: true,
                errorText: !validSpec ? 'Richiesta vuota o oltre $maxOwnerSpecChars caratteri.' : null,
                suffixIcon: ownerSpecCandidates.isEmpty ? null : PopupMenuButton<String>(
                  key: const Key('workshop_owner_spec_candidates'),
                  enabled: !busy,
                  tooltip: 'Scegli un tuo messaggio come nuova richiesta',
                  onSelected: onOwnerSpecSelected,
                  itemBuilder: (_) => <PopupMenuEntry<String>>[
                    for (final value in ownerSpecCandidates)
                      PopupMenuItem<String>(value: value, child: Text(value, maxLines: 3, overflow: TextOverflow.ellipsis)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(ownerSpecChanged
                ? 'La richiesta modificata richiede una nuova proposta.'
                : 'Vuoi che proceda con questa proposta?'),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 4,
              children: <Widget>[
                OutlinedButton(
                  onPressed: busy ? null : onReject,
                  child: const Text('No'),
                ),
                FilledButton.icon(
                  onPressed: busy || !validSpec ? null : onConfirm,
                  icon: const Icon(Icons.build_outlined),
                  label: Text(ownerSpecChanged ? 'Rivedi proposta' : 'Sì, procedi'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkshopComposer extends StatelessWidget {
  const _WorkshopComposer({
    required this.controller,
    required this.focusNode,
    required this.busy,
    required this.onSend,
    this.busyHint,
    this.sendBlocked = false,
  });

  final TextEditingController controller;

  final FocusNode focusNode;

  final bool busy;

  final String? busyHint;
  final bool sendBlocked;

  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                minLines: 1,
                maxLines: 6,
                textInputAction: TextInputAction.newline,
                enabled: !busy,
                onSubmitted: (_) {
                  if (!busy && !sendBlocked) {
                    onSend();
                  }
                },
                decoration: InputDecoration(
                  hintText: busy && busyHint != null
                      ? busyHint
                      : 'Scrivi al Cantiere...',
                  filled: true,
                  fillColor: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.65),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 48,
              height: 48,
              child: FilledButton(
                onPressed: busy || sendBlocked ? null : onSend,
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  padding: EdgeInsets.zero,
                ),
                child: busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkshopBottomStatus extends StatelessWidget {
  const _WorkshopBottomStatus({
    required this.chatController,
    required this.dashboardState,
  });

  final WorkshopChatController chatController;

  final WorkshopDashboardControllerState? dashboardState;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (chatController.hasError) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 7, 14, 8),
        color: theme.colorScheme.errorContainer,
        child: Text(
          chatController.lastError!,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onErrorContainer,
          ),
        ),
      );
    }

    if (dashboardState?.lastError != null) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 7, 14, 8),
        color: theme.colorScheme.errorContainer,
        child: Text(
          dashboardState!.lastError!,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onErrorContainer,
          ),
        ),
      );
    }

    if (chatController.lastRuntimeNotice != null) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 7, 14, 8),
        color: theme.colorScheme.secondaryContainer,
        child: Text(
          chatController.lastRuntimeNotice!,
          style: theme.textTheme.bodySmall,
        ),
      );
    }

    return const SizedBox.shrink();
  }
}

class _WorkshopInfoRow extends StatelessWidget {
  const _WorkshopInfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(child: SelectableText(value.isEmpty ? '—' : value)),
        ],
      ),
    );
  }
}
