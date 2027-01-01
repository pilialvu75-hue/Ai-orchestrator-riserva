import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:flutter/material.dart';
import 'workshop_web_cad_preview_page.dart';
import 'workshop_web_cloud_broker.dart' show retiredProposalError;
import 'workshop_web_image_page.dart';
import 'workshop_web_comic_page.dart';
import 'workshop_web_project_type_status.dart';

import 'package:ai_orchestrator/app_factory/workshop/workshop_chat_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_project_storage.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';

import 'package:ai_orchestrator/app_factory/workshop/domains/shared/aivexus_project_extension.dart';

final class WorkshopWebProjectsPage extends StatefulWidget {
  const WorkshopWebProjectsPage({
    super.key,
    required this.controller,
    required this.storage,
    this.onOpenWebStudio,
    this.newProjectRequest = 0,
    this.startWithPhoto = false,
    this.startWithWeb = false,
    this.newProjectBrief = '',
    this.newProjectKind = AivexusProjectKind.software,
    this.testerCadOnly = false,
  });

  final WorkshopChatController controller;
  final WorkshopWebProjectStorage storage;
  final void Function(String projectId, String brief)? onOpenWebStudio;
  /// Change this token to open the existing new-project chooser from navigation.
  final int newProjectRequest;
  final bool startWithPhoto;
  final bool startWithWeb;
  /// In-memory composer handoff; ordinary navigation still starts empty.
  final String newProjectBrief;
  /// Optional domain selected in Costruttore. Existing New Project defaults
  /// to software and the original editable chooser remains available.
  final AivexusProjectKind newProjectKind;
  // New tester profiles expose only the separately authorized CAD workspace.
  final bool testerCadOnly;

  @override
  State<WorkshopWebProjectsPage> createState() =>
      _WorkshopWebProjectsPageState();
}

final class _WorkshopWebProjectsPageState
    extends State<WorkshopWebProjectsPage> {
  static const List<String> _platformOptions = <String>[
    'Android',
    'Web',
    'Windows',
    'macOS',
    'Linux',
    'iOS',
  ];

  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _goalController = TextEditingController();

  List<WorkshopWebProject> _projects = const <WorkshopWebProject>[];
  List<WorkshopWebProject> _trash = const <WorkshopWebProject>[];
  WorkshopWebProject? _selectedProject;
  WorkshopWebProject? _editingProject;
  String? _loadError;
  final Set<String> _selectedPlatforms = <String>{};
  AivexusProjectKind _newProjectKind = AivexusProjectKind.software;
  bool _loading = true;
  bool _showNewProject = false;
  bool _busy = false;
  bool _cadFromPhoto = false;

  String _tr(String source) => WorkshopWebLanguageScope.tr(context, source);

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _reload();
  }

  @override
  void didUpdateWidget(covariant WorkshopWebProjectsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.storage, oldWidget.storage)) {
      if (widget.storage.accountScope != oldWidget.storage.accountScope) {
        // A handed-off brief is only for the current account, even while the
        // chooser is hidden. Reset its editor and transient selection state.
        _titleController.clear();
        _goalController.clear();
        _selectedPlatforms.clear();
        _newProjectKind = AivexusProjectKind.software;
        _cadFromPhoto = false;
      }
      _projects = const <WorkshopWebProject>[];
      _trash = const <WorkshopWebProject>[];
      _selectedProject = null;
      _editingProject = null;
      _showNewProject = false;
      _loading = true;
      _busy = false;
      _reload();
    }
    if (widget.newProjectRequest != oldWidget.newProjectRequest) {
      if (!_busy) {
        _startNewProject(
          kind: widget.newProjectKind,
          fromPhoto: widget.startWithPhoto,
          webOnly: widget.startWithWeb,
          initialBrief: widget.newProjectBrief,
        );
      }
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _titleController.dispose();
    _goalController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  WorkshopWebProject? _projectById(
    Iterable<WorkshopWebProject> projects,
    String id,
  ) {
    for (final project in projects) {
      if (project.id == id) return project;
    }
    return null;
  }

  Future<void> _reload() async {
    final storage = widget.storage;
    late final (
      {List<WorkshopWebProject> active, List<WorkshopWebProject> trash}
    ) lists;
    try {
      lists = await storage.loadProjectLists();
    } catch (error) {
      if (mounted && identical(widget.storage, storage))
        setState(() {
          _loading = false;
          _loadError = error.toString();
        });
      return;
    }
    if (!mounted || !identical(widget.storage, storage)) return;
    setState(() {
      _projects = widget.testerCadOnly ? lists.active.where((p) => p.projectKind == AivexusProjectKind.cad).toList() : lists.active;
      _trash = widget.testerCadOnly ? lists.trash.where((p) => p.projectKind == AivexusProjectKind.cad).toList() : lists.trash;
      _loading = false;
      _loadError = null;
      final selectedId = _selectedProject?.id;
      if (selectedId != null) {
        _selectedProject = _projectById(lists.active, selectedId);
      }
    });
  }

  Future<WorkshopWebProject> _persist(WorkshopWebProject project) async {
    final saved = await widget.storage.saveProject(project);
    final next = await widget.storage.loadAll();
    if (mounted)
      setState(() {
        _projects = next;
        _selectedProject = saved;
      });
    return saved;
  }

  Future<void> _openCadProject(WorkshopWebProject project, {bool startOnOpen = false}) async {
    final storage = widget.storage;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => WorkshopWebCadPreviewPage(
        projectId: project.id,
        description: project.goal,
        title: project.title,
        startOnOpen: startOnOpen,
      ),
    ));
    if (!kIsWeb || !mounted || !identical(widget.storage, storage)) return;
    try {
      final uri = Uri.base.resolve('/api/cantiere/cad/revision').replace(queryParameters: {
        'projectId': project.id, 'file': 'history',
      });
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200 || !mounted || !identical(widget.storage, storage)) return;
      final data = jsonDecode(response.body);
      if (data is! Map || data['revisions'] is! List || (data['revisions'] as List).isEmpty) return;
      final current = _projectById(await storage.loadAll(), project.id);
      if (current == null || current.status == WorkshopWebProjectStatus.completed ||
          !mounted || !identical(widget.storage, storage)) return;
      await _persist(current.copyWith(status: WorkshopWebProjectStatus.completed, progress: 1,
        currentItem: 'Revisione CAD verificata.', clearError: true));
    } catch (error) {
      if (mounted && identical(widget.storage, storage)) _storageError(error);
    }
  }

  Future<void> _moveProject(WorkshopWebProject project, {bool restore = false}) async {
    if (_busy || project.isReadOnly ||
        (!restore && project.status == WorkshopWebProjectStatus.inProgress)) {
      return;
    }
    final storage = widget.storage;
    if (!restore) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_tr('Spostare nel cestino?')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(project.title),
              const SizedBox(height: 8),
              Text(_tr('Puoi ripristinarlo dal cestino. I file non vengono cancellati.')),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_tr('Annulla')),
            ),
            FilledButton(
              key: const ValueKey('confirm-project-trash'),
              onPressed: () => Navigator.pop(context, true),
              child: Text(_tr('Sposta nel cestino')),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    if (!mounted || _busy || !identical(widget.storage, storage)) return;
    setState(() => _busy = true);
    try {
      if (restore) {
        await storage.restoreProject(project);
      } else {
        await storage.trashProject(project);
      }
      await _reload();
      if (!mounted || !identical(widget.storage, storage)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr(restore ? 'Progetto ripristinato.' : 'Spostato nel cestino.')),
      ));
    } catch (error) {
      if (!mounted || !identical(widget.storage, storage)) return;
      final message = _tr(error is WorkshopWebProjectConflict
          ? 'Il progetto è cambiato. Controlla la versione aggiornata e riprova.'
          : 'Operazione non riuscita. Il progetto non è stato spostato.');
      await _reload();
      if (!mounted || !identical(widget.storage, storage)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted && identical(widget.storage, storage)) {
        setState(() => _busy = false);
      }
    }
  }

  void _storageError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Salvataggio non completato: $error')),
    );
  }

  void _startNewProject({
    AivexusProjectKind kind = AivexusProjectKind.software,
    bool fromPhoto = false,
    bool webOnly = false,
    String initialBrief = '',
  }) {
    widget.controller.clearConversation();
    _titleController.clear();
    _goalController.text = initialBrief;
    _selectedPlatforms.clear();
    if (widget.testerCadOnly) kind = AivexusProjectKind.cad;
    _newProjectKind = kind;
    if (kind == AivexusProjectKind.software && webOnly) _selectedPlatforms.add('Web');
    _cadFromPhoto = kind == AivexusProjectKind.cad && fromPhoto;
    _editingProject = null;
    setState(() {
      _selectedProject = null;
      _showNewProject = true;
    });
  }

  void _openCreativeStudio({required bool comic}) {
    if (_busy || _editingProject != null || widget.testerCadOnly) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => comic
          ? const WorkshopWebComicPage()
          : const WorkshopWebImagePage(),
    ));
  }

  Future<void> _submitNewProject() async {
    if (widget.testerCadOnly && _newProjectKind != AivexusProjectKind.cad) return;
    if (_newProjectKind == AivexusProjectKind.software) {
      await _prepareProposal();
      return;
    }
    await _createDomainDraft();
  }

  Future<void> _prepareProposal() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _prepareAndPersistProposal();
    } catch (error) {
      _storageError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createDomainDraft() async {
    if (_busy) return;
    final title = _titleController.text.trim();
    final details = _goalController.text.trim();
    final kind = _newProjectKind;
    // A photo draft has no saved photo attachment until the local Studio file
    // is selected. Keep the existing validated CAD extension; mark the chosen
    // entry in the ordinary human-readable brief, not fake input metadata.
    final fromPhoto = kind == AivexusProjectKind.cad && _cadFromPhoto;
    final goal = fromPhoto
        ? (details.isEmpty ? 'Da foto' : 'Da foto: $details')
        : details;
    if (title.isEmpty || goal.isEmpty || kind == AivexusProjectKind.software) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_tr('Inserisci titolo e descrizione del progetto.')),
        ),
      );
      return;
    }

    setState(() => _busy = true);
    try {
      final now = DateTime.now().toUtc();
      final project = WorkshopWebProject(
        id: 'web-project:${now.microsecondsSinceEpoch}',
        title: title,
        goal: goal,
        platforms: kind == AivexusProjectKind.game
            ? const <String>['Web']
            : const <String>[],
        status: WorkshopWebProjectStatus.draft,
        progress: 0,
        currentPhase: _projectKindLabel(kind),
        currentItem: kind == AivexusProjectKind.cad
            ? 'Apri Studio Stampa 3D per generare il modello'
            : 'Apri AIVEXUS Studio',
        createdAt: now,
        updatedAt: now,
        extension: AivexusProjectExtension.draft(kind),
      );
      final saved = await _persist(project);
      widget.controller.clearConversation();
      if (mounted) {
        setState(() {
          _showNewProject = false;
        });
        if (kind == AivexusProjectKind.cad) {
          await _openCadProject(saved, startOnOpen: true);
        }
      }
    } catch (error) {
      _storageError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prepareAndPersistProposal() async {
    final title = _titleController.text.trim();
    final goal = _goalController.text.trim();
    final platforms = _selectedPlatforms.toList()..sort();

    if (title.isEmpty || goal.isEmpty || platforms.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Inserisci titolo, almeno una piattaforma e cosa deve fare il progetto.',
          ),
        ),
      );
      return;
    }

    final now = DateTime.now().toUtc();
    final editing = _editingProject;
    final requirementsChanged =
        editing != null &&
        (editing.goal != goal ||
            aivexusCanonicalJson(editing.platforms.toList()..sort()) !=
                aivexusCanonicalJson(platforms));
    var project =
        editing?.copyWith(
          title: title,
          goal: goal,
          platforms: platforms,
          extension: editing.extension?.revise(
            externalRequirementsChanged: requirementsChanged,
          ),
          status: WorkshopWebProjectStatus.draft,
          progress: 0.05,
          currentPhase: 'Analisi richiesta',
          currentItem: 'Preparazione proposta',
          clearError: true,
          clearProposal: true,
        ) ??
        WorkshopWebProject(
          id: 'web-project:${now.microsecondsSinceEpoch}',
          title: title,
          goal: goal,
          platforms: List<String>.unmodifiable(platforms),
          status: WorkshopWebProjectStatus.draft,
          progress: 0.05,
          currentPhase: 'Analisi richiesta',
          currentItem: 'Preparazione proposta',
          createdAt: now,
          updatedAt: now,
          extension: AivexusProjectExtension.draft(
            AivexusProjectKind.software,
          ),
        );
    project = await _persist(project);
    _editingProject = project;
    if (!mounted) return;

    setState(() {
      _showNewProject = false;
    });

    widget.controller.clearConversation();
    final replyLanguage =
        WorkshopWebLanguageScope.maybeOf(context)?.replyLanguageName ?? 'italiano';
    final prompt =
        '''
Titolo progetto: $title
Piattaforme richieste: ${platforms.join(', ')}
Cosa deve fare: $goal
Lingua della risposta: $replyLanguage

Prepara esclusivamente la proposta del progetto. Non iniziare la creazione,
non dichiarare file creati e non avviare build. Se manca un dato indispensabile
chiedilo con CLARIFY:. Se i dati sono sufficienti rispondi con PROPOSAL: e una
proposta breve, concreta e approvabile.
''';

    final response = await widget.controller.send(prompt);
    if (!mounted) return;

    if (response == null) {
      project = project.copyWith(
        status: WorkshopWebProjectStatus.blocked,
        currentPhase: 'Analisi non completata',
        currentItem: 'Inferenza Cloud / AUTO',
        error:
            widget.controller.lastError ??
            'Il Cantiere non ha restituito una proposta.',
      );
    } else if (widget.controller.lastResponseReadyForApproval) {
      project = project.copyWith(
        status: WorkshopWebProjectStatus.proposalReady,
        progress: 0.10,
        currentPhase: 'Proposta pronta',
        currentItem: 'Attende approvazione del proprietario',
        proposal: response.content,
        clearError: true,
      );
    } else {
      project = project.copyWith(
        status: WorkshopWebProjectStatus.draft,
        progress: 0.05,
        currentPhase: 'Chiarimento richiesto',
        currentItem: 'Aggiorna “Cosa deve fare?” e riprepara la proposta',
        proposal: response.content,
        clearError: true,
      );
    }

    _editingProject = await _persist(project);
  }

  // A retired inference endpoint can leave a persisted Web brief at 5%.
  // Only restore the proposal step. Approval and generation stay separate.
  bool _canReviewBrief(WorkshopWebProject project) =>
      !project.isReadOnly &&
      project.projectKind == AivexusProjectKind.software &&
      project.status == WorkshopWebProjectStatus.blocked &&
      project.platforms.length == 1 &&
      project.platforms.single.toLowerCase() == 'web' &&
      project.goal.trim().isNotEmpty &&
      (project.proposal?.trim().isEmpty ?? true) &&
      project.error?.trim() == retiredProposalError;

  Future<void> _reviewBrief(WorkshopWebProject project) async {
    if (_busy || !_canReviewBrief(project) || _selectedProject != project) return;
    setState(() => _busy = true);
    try {
      await _persist(project.copyWith(
        status: WorkshopWebProjectStatus.proposalReady,
        progress: 0.10,
        currentPhase: 'Proposta pronta',
        currentItem: 'Attende approvazione del proprietario',
        proposal: _tr('Proposta manuale basata sulla richiesta originale.'),
        clearError: true,
      ));
    } catch (error) {
      _storageError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approveProject() async {
    final project = _selectedProject;
    if (project == null ||
        _busy ||
        project.isReadOnly ||
        project.projectKind != AivexusProjectKind.software ||
        project.status != WorkshopWebProjectStatus.proposalReady) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_tr('Approva progetto')),
        content: Text(
          'Approvi la proposta di “${project.title}”? '
          'Nessuna creazione parte prima di questa conferma.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(_tr('Annulla')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_tr('Approva')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await _persist(
        project.copyWith(
          status: WorkshopWebProjectStatus.approved,
          progress: 0.15,
          currentPhase: 'Progetto approvato',
          currentItem: 'Pronto per avvio creazione',
          clearError: true,
        ),
      );
    } catch (error) {
      _storageError(error);
    }
  }

  void _editProject() {
    final project = _selectedProject;
    if (project == null ||
        _busy ||
        project.isReadOnly ||
        project.projectKind != AivexusProjectKind.software)
      return;
    _editingProject = project;
    _newProjectKind = AivexusProjectKind.software;
    _titleController.text = project.title;
    _goalController.text = project.goal;
    _selectedPlatforms
      ..clear()
      ..addAll(project.platforms);
    widget.controller.clearConversation();
    setState(() {
      _selectedProject = null;
      _showNewProject = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_loadError!),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _reload,
                child: Text(_tr('Riprova lettura')),
              ),
            ],
          ),
        ),
      );
    }
    if (_showNewProject) return _buildNewProject();
    if (_selectedProject != null) return _buildProjectDetail(_selectedProject!);
    return _buildProjectList();
  }

  Widget _buildProjectList() {
    final active = _projects
        .where(
          (project) => project.status != WorkshopWebProjectStatus.completed,
        )
        .toList(growable: false);
    final completed = _projects
        .where(
          (project) => project.status == WorkshopWebProjectStatus.completed,
        )
        .toList(growable: false);

    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1050),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        const Text(
                          'Aivexus',
                          style: TextStyle(
                            color: Colors.white54,
                            letterSpacing: 1.1,
                          ),
                        ),
                        SizedBox(height: 6),
                        Text(
                          _tr('Cantiere'),
                          style: const TextStyle(
                            fontSize: 34,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : _startNewProject,
                    icon: const Icon(Icons.add),
                    label: Text(_tr('Nuovo progetto')),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _tr('Ogni progetto ha il proprio stato. La vecchia cronologia chat '
                'globale non viene mescolata con i nuovi progetti.'),
                style: const TextStyle(color: Colors.white60, height: 1.4),
              ),
              const SizedBox(height: 24),
              _sectionTitle('In corso', active.length),
              if (active.isEmpty)
                const _EmptyProjectCard(text: 'Nessun progetto in corso.')
              else
                ...active.map(_projectCard),
              const SizedBox(height: 18),
              _sectionTitle('Completati', completed.length),
              if (completed.isEmpty)
                const _EmptyProjectCard(text: 'Nessun progetto completato.')
              else
                ...completed.map(_projectCard),
              const SizedBox(height: 18),
              if (_trash.isNotEmpty)
                ExpansionTile(
                  key: const ValueKey('project-trash-list'),
                  leading: const Icon(Icons.delete_outline),
                  title: Text(_tr('Cestino progetti')),
                  children: [
                    for (final project in _trash)
                      ListTile(
                        title: Text(project.title),
                        trailing: TextButton(
                          onPressed: _busy || project.isReadOnly
                              ? null
                              : () => _moveProject(project, restore: true),
                          child: Text(_tr('Ripristina progetto')),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String title, int count) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        '${_tr(title)} ($count)',
        style: Theme.of(context).textTheme.titleMedium,
      ),
    );
  }

  Widget _projectCard(WorkshopWebProject project) {
    final percent = (project.progress * 100).round();
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.all(16),
        leading: Icon(_projectKindIcon(project.projectKind)),
        title: Text(
          project.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '${_projectKindLabel(project.projectKind)}'
                '${project.platforms.isEmpty ? '' : ' · ${project.platforms.join(' · ')}'}'
                ' · ${_tr(_statusLabel(project.status))}',
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: project.progress),
              const SizedBox(height: 5),
              Text('$percent% · ${_tr(project.currentPhase)}'),
            ],
          ),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => setState(() => _selectedProject = project),
      ),
    );
  }

  Widget _buildNewProject() {
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: <Widget>[
              Row(
                children: <Widget>[
                  IconButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _showNewProject = false),
                    icon: const Icon(Icons.arrow_back),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _tr('Nuovo progetto'),
                      style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _titleController,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: _tr('Titolo'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 16,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    _tr('Tipo progetto'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (_editingProject == null)
                    const WorkshopWebProjectTypeStatusLegend(),
                ],
              ),
              const SizedBox(height: 8),
              if (widget.testerCadOnly)
                WorkshopWebProjectTypeStatusFrame(
                  readiness: WorkshopWebProjectTypeReadiness.inProgress,
                  child: Chip(label: Text(_tr('Stampa 3D'))),
                )
              else if (_editingProject != null)
                // Project kinds on existing drafts are immutable.
                SegmentedButton<AivexusProjectKind>(
                  segments: const <ButtonSegment<AivexusProjectKind>>[
                    ButtonSegment<AivexusProjectKind>(
                      value: AivexusProjectKind.software,
                      icon: Icon(Icons.apps_outlined),
                      label: Text('App'),
                    ),
                    ButtonSegment<AivexusProjectKind>(
                      value: AivexusProjectKind.cad,
                      icon: Icon(Icons.view_in_ar_outlined),
                      label: Text('3D'),
                    ),
                    ButtonSegment<AivexusProjectKind>(
                      value: AivexusProjectKind.game,
                      icon: Icon(Icons.sports_esports_outlined),
                      label: Text('Game'),
                    ),
                  ],
                  selected: <AivexusProjectKind>{_newProjectKind},
                  onSelectionChanged: null,
                )
              else
                // One responsive entry point for every currently accessible
                // workflow. Image and Comics still open their existing Studios;
                // neither creates a fake persisted project.
                Wrap(
                  key: const Key('web_all_project_types'),
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final option in <({AivexusProjectKind kind, String title, IconData icon})>[
                      (kind: AivexusProjectKind.software, title: 'App', icon: Icons.apps_outlined),
                      (kind: AivexusProjectKind.cad, title: '3D', icon: Icons.view_in_ar_outlined),
                      (kind: AivexusProjectKind.game, title: 'Game', icon: Icons.sports_esports_outlined),
                    ])
                      WorkshopWebProjectTypeStatusFrame(
                        readiness: option.kind == AivexusProjectKind.cad
                            ? WorkshopWebProjectTypeReadiness.inProgress
                            : WorkshopWebProjectTypeReadiness.notWorking,
                        child: ChoiceChip(
                          key: Key('web_project_type_${option.kind.name}'),
                          avatar: Icon(option.icon, size: 19),
                          label: Text(option.title),
                          selected: _newProjectKind == option.kind,
                          onSelected: _busy
                              ? null
                              : (_) => setState(() {
                                  _newProjectKind = option.kind;
                                  _cadFromPhoto = false;
                                  _selectedPlatforms.clear();
                                }),
                        ),
                      ),
                    WorkshopWebProjectTypeStatusFrame(
                      readiness: WorkshopWebProjectTypeReadiness.inProgress,
                      child: ActionChip(
                        key: const Key('web_project_type_images'),
                        avatar: const Icon(Icons.image_outlined, size: 19),
                        label: Text(_tr('Immagini')),
                        onPressed: _busy
                            ? null
                            : () => _openCreativeStudio(comic: false),
                      ),
                    ),
                    WorkshopWebProjectTypeStatusFrame(
                      readiness: WorkshopWebProjectTypeReadiness.inProgress,
                      child: ActionChip(
                        key: const Key('web_project_type_comics'),
                        avatar: const Icon(Icons.auto_stories_outlined, size: 19),
                        label: Text(_tr('Fumetti')),
                        onPressed: _busy
                            ? null
                            : () => _openCreativeStudio(comic: true),
                      ),
                    ),
                  ],
                ),
              if (_editingProject == null && !widget.testerCadOnly)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _tr('Immagini e Fumetti aprono i rispettivi Studio. '
                        'Non vengono ancora salvati nella lista dei progetti.'),
                    style: const TextStyle(color: Colors.white60, height: 1.35),
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                _tr(_projectKindDescription(_newProjectKind)),
                style: const TextStyle(color: Colors.white60, height: 1.35),
              ),
              if (_newProjectKind == AivexusProjectKind.software) ...<Widget>[
                const SizedBox(height: 18),
                Text(
                  _tr('Piattaforme'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Card(
                  child: Column(
                    children: _platformOptions
                        .map(
                          (platform) => CheckboxListTile(
                            value: _selectedPlatforms.contains(platform),
                            title: Text(platform),
                            controlAffinity: ListTileControlAffinity.leading,
                            onChanged: _busy
                                ? null
                                : (selected) {
                                    setState(() {
                                      if (selected == true) {
                                        _selectedPlatforms.add(platform);
                                      } else {
                                        _selectedPlatforms.remove(platform);
                                      }
                                    });
                                  },
                          ),
                        )
                        .toList(growable: false),
                  ),
                ),
              ],
              if (_newProjectKind == AivexusProjectKind.cad &&
                  _editingProject == null) ...<Widget>[
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      key: const Key('web_cad_from_description'),
                      avatar: const Icon(Icons.edit_note),
                      label: Text(_tr('Da descrizione')),
                      selected: !_cadFromPhoto,
                      onSelected: _busy ? null : (_) => setState(() => _cadFromPhoto = false),
                    ),
                    ChoiceChip(
                      key: const Key('web_cad_from_photo'),
                      avatar: const Icon(Icons.photo_camera_outlined),
                      label: Text(_tr('Da foto')),
                      selected: _cadFromPhoto,
                      onSelected: _busy ? null : (_) => setState(() => _cadFromPhoto = true),
                    ),
                  ],
                ),
                if (_cadFromPhoto)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_tr('Aggiungi le foto nello Studio. Restano nel browser.')),
                  ),
              ],
              const SizedBox(height: 18),
              TextField(
                key: const Key('web_project_goal'),
                controller: _goalController,
                enabled: !_busy,
                minLines: 5,
                maxLines: 10,
                decoration: InputDecoration(
                  labelText: _newProjectKind == AivexusProjectKind.software
                      ? _tr('Cosa deve fare?')
                      : _newProjectKind == AivexusProjectKind.cad
                          ? _tr(_cadFromPhoto && _editingProject == null
                              ? 'Dettagli della foto (facoltativi)'
                              : 'Cosa vuoi creare?')
                          : _tr('Descrivi il gioco'),
                  hintText: _newProjectKind == AivexusProjectKind.software
                      ? _tr('Descrivi il comportamento e il risultato desiderato.')
                      : _newProjectKind == AivexusProjectKind.cad
                          ? _tr(_cadFromPhoto && _editingProject == null
                              ? 'Indica eventuali misure o un titolo pubblico.'
                              : 'Descrivi a parole l’oggetto che vuoi creare.')
                          : _tr('Descrivi regole, obiettivo e controlli desiderati.'),
                  alignLabelWithHint: true,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: _busy ? null : _submitNewProject,
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(_projectKindIcon(_newProjectKind)),
                label: Text(
                  _busy
                      ? _tr('Salvataggio in corso…')
                      : _newProjectKind == AivexusProjectKind.software
                          ? _tr('Prepara proposta')
                          : _newProjectKind == AivexusProjectKind.cad
                              ? _tr('Continua nello Studio 3D')
                              : _tr('Crea bozza Videogioco'),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _tr(_newProjectKind == AivexusProjectKind.software
                    ? 'La creazione non parte da questo pulsante. Prima vedrai '
                        'la proposta e dovrai approvarla esplicitamente.'
                    : _newProjectKind == AivexusProjectKind.cad
                        ? 'La richiesta si apre nello Studio 3D senza riscriverla.'
                        : 'Apri AIVEXUS Studio dopo aver salvato il progetto.'),
                style: const TextStyle(color: Colors.white54, height: 1.4),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProjectDetail(WorkshopWebProject project) {
    final percent = (project.progress * 100).round();
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: <Widget>[
              Row(
                children: <Widget>[
                  IconButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() => _selectedProject = null),
                    icon: const Icon(Icons.arrow_back),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      project.title,
                      style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (!project.isReadOnly &&
                      project.status != WorkshopWebProjectStatus.inProgress)
                    IconButton(
                      key: const ValueKey('project-delete'),
                      onPressed: _busy ? null : () => _moveProject(project),
                      icon: const Icon(Icons.delete_outline),
                      tooltip: _tr(project.status == WorkshopWebProjectStatus.draft
                          ? 'Elimina bozza'
                          : 'Elimina progetto'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                _tr(_projectKindLabel(project.projectKind)) +
                    (project.platforms.isEmpty
                        ? ''
                        : ' · ${project.platforms.join(' · ')}'),
                style: const TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 22),
              Row(
                children: <Widget>[
                  Expanded(
                    child: LinearProgressIndicator(value: project.progress),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '$percent%',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _infoRow('Tipo', _tr(_projectKindLabel(project.projectKind))),
              _infoRow('Fase', _tr(project.currentPhase)),
              _infoRow(
                'Elemento',
                _tr(_currentItem(project)),
              ),
              _infoRow('Stato progetto', _tr(_statusLabel(project.status))),
              const SizedBox(height: 16),
              Text(
                _tr('Cosa deve fare'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(project.goal),
                ),
              ),
              if (project.proposal != null &&
                  project.proposal!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 14),
                Text(
                  _tr(project.status == WorkshopWebProjectStatus.draft
                      ? 'Domanda / chiarimento del Cantiere'
                      : 'Proposta del Cantiere'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(project.proposal!),
                  ),
                ),
              ],
              if (project.error != null &&
                  project.error!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.error_outline),
                    title: Text(_tr('Errore')),
                    subtitle: Text(_canReviewBrief(project)
                        ? _tr('Servizio di analisi non disponibile (HTTP 410).')
                        : project.error!),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              if (_canReviewBrief(project) && widget.onOpenWebStudio != null) ...[
                Text(_tr('Il modello non è disponibile. Puoi usare la descrizione come proposta e approvarla prima della generazione.')),
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _reviewBrief(project),
                  icon: const Icon(Icons.description_outlined),
                  label: Text(_tr('Usa la richiesta come proposta')),
                ),
              ],
              if (project.isReadOnly)
                Card(
                  child: ListTile(
                    leading: Icon(Icons.lock_outline),
                    title: Text(_tr('Progetto in sola lettura')),
                    subtitle: Text(
                      'I dati sono conservati, ma questa versione non riconosce '
                      'l’estensione del progetto.',
                    ),
                  ),
                ),
              if (project.projectKind == AivexusProjectKind.cad)
                OutlinedButton.icon(
                  onPressed: () => _openCadProject(project),
                  icon: const Icon(Icons.view_in_ar_outlined),
                  label: Text(_tr('Apri Studio Stampa 3D')),
                ),
              if (!project.isReadOnly &&
                  project.projectKind == AivexusProjectKind.game &&
                  widget.onOpenWebStudio != null)
                FilledButton.icon(
                  onPressed: () => widget.onOpenWebStudio!(
                    project.id,
                    'Crea un gioco 2D autonomo per il browser. '
                    'Usa risorse originali e locali, controlli per computer '
                    'e touch e un layout adattabile.\n\n${project.goal}',
                  ),
                  icon: Icon(_projectKindIcon(project.projectKind)),
                  label: Text(_tr('Apri AIVEXUS Studio')),
                ),
              if (!project.isReadOnly &&
                  project.projectKind == AivexusProjectKind.software &&
                  project.status == WorkshopWebProjectStatus.proposalReady)
                FilledButton.icon(
                  onPressed: _busy ? null : _approveProject,
                  icon: const Icon(Icons.check_circle_outline),
                  label: Text(_tr('Approva progetto')),
                ),
              if (!project.isReadOnly &&
                  project.projectKind == AivexusProjectKind.software &&
                  (project.status == WorkshopWebProjectStatus.proposalReady ||
                      project.status == WorkshopWebProjectStatus.draft ||
                      project.status ==
                          WorkshopWebProjectStatus.blocked)) ...<Widget>[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _editProject,
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(_tr('Modifica progetto')),
                ),
              ],
              if (!project.isReadOnly &&
                  project.status == WorkshopWebProjectStatus.approved) ...[
                const SizedBox(height: 8),
                if (project.projectKind == AivexusProjectKind.software &&
                    project.platforms.length == 1 &&
                    project.platforms.single.toLowerCase() == 'web' &&
                    widget.onOpenWebStudio != null)
                  FilledButton.icon(
                    onPressed: () => widget.onOpenWebStudio!(
                      project.id,
                      [project.goal, project.proposal?.trim()]
                          .whereType<String>()
                          .where((value) => value.isNotEmpty)
                          .join('\n\n'),
                    ),
                    icon: const Icon(Icons.construction_outlined),
                    label: Text(_tr('Inizia creazione')),
                  )
                else
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.desktop_windows_outlined),
                      title: Text(_tr('Inizia creazione')),
                      subtitle: Text(_tr('Studio genera app Web. Per un eseguibile nativo serve un runner dedicato.')),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _currentItem(WorkshopWebProject project) {
    if (project.currentItem != 'Bozza salvata · runner non ancora collegato') {
      return project.currentItem;
    }
    return switch (project.projectKind) {
      AivexusProjectKind.cad => 'Apri Studio Stampa 3D per generare il modello',
      AivexusProjectKind.game when !project.isReadOnly &&
          widget.onOpenWebStudio != null => 'Apri AIVEXUS Studio',
      _ => project.currentItem,
    };
  }

  static String _projectKindLabel(AivexusProjectKind? kind) => switch (kind) {
    AivexusProjectKind.software => 'App / Software',
    AivexusProjectKind.cad => 'Stampa 3D',
    AivexusProjectKind.game => 'Videogiochi',
    null => 'Tipo non supportato',
  };

  static String _projectKindDescription(AivexusProjectKind kind) => switch (kind) {
    AivexusProjectKind.software =>
      'App e software seguono il flusso proposta → approvazione del Cantiere.',
    AivexusProjectKind.cad =>
      'Salva il progetto per aprire Studio Stampa 3D e generare il modello.',
    AivexusProjectKind.game =>
      'Crea un gioco 2D per il browser con AIVEXUS Studio.',
  };

  static IconData _projectKindIcon(AivexusProjectKind? kind) => switch (kind) {
    AivexusProjectKind.software => Icons.apps_outlined,
    AivexusProjectKind.cad => Icons.view_in_ar_outlined,
    AivexusProjectKind.game => Icons.sports_esports_outlined,
    null => Icons.help_outline,
  };

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 82,
            child: Text(_tr(label), style: const TextStyle(color: Colors.white54)),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  static String _statusLabel(WorkshopWebProjectStatus status) {
    return switch (status) {
      WorkshopWebProjectStatus.draft => 'Bozza',
      WorkshopWebProjectStatus.proposalReady => 'Da approvare',
      WorkshopWebProjectStatus.approved => 'Approvato',
      WorkshopWebProjectStatus.inProgress => 'In corso',
      WorkshopWebProjectStatus.blocked => 'Bloccato',
      WorkshopWebProjectStatus.completed => 'Completato',
    };
  }
}

final class _EmptyProjectCard extends StatelessWidget {
  const _EmptyProjectCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Text(WorkshopWebLanguageScope.tr(context, text), style: const TextStyle(color: Colors.white54)),
      ),
    );
  }
}
