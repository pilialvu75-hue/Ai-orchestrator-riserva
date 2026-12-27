import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:ai_orchestrator/app_factory/workshop/domains/shared/aivexus_project_extension.dart';
import 'package:ai_orchestrator/app_factory/workshop/domains/shared/aivexus_resource_exchange.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_storage_lock.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_guided_project.dart';

enum WorkshopWebProjectStatus {
  draft,
  proposalReady,
  approved,
  inProgress,
  blocked,
  completed,
}

final class WorkshopWebProject {
  const WorkshopWebProject({
    required this.id,
    required this.title,
    required this.goal,
    required this.platforms,
    required this.status,
    required this.progress,
    required this.currentPhase,
    required this.currentItem,
    required this.createdAt,
    required this.updatedAt,
    this.proposal,
    this.error,
    this.extension,
    this.storageRevision = 0,
    Map<String, Object?> preservedFields = const <String, Object?>{},
  }) : _preservedFields = preservedFields;

  final String id;
  final String title;
  final String goal;
  final List<String> platforms;
  final WorkshopWebProjectStatus status;
  final double progress;
  final String currentPhase;
  final String currentItem;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? proposal;
  final String? error;
  final AivexusProjectExtension? extension;
  final int storageRevision;
  final Map<String, Object?> _preservedFields;

  AivexusProjectKind? get projectKind =>
      extension == null ? AivexusProjectKind.software : extension!.kind;
  bool get isReadOnly => extension?.isReadOnly ?? false;

  WorkshopWebProject copyWith({
    String? title,
    String? goal,
    List<String>? platforms,
    WorkshopWebProjectStatus? status,
    double? progress,
    String? currentPhase,
    String? currentItem,
    String? proposal,
    String? error,
    bool clearError = false,
    bool clearProposal = false,
    AivexusProjectExtension? extension,
    int? storageRevision,
    DateTime? updatedAt,
  }) {
    return WorkshopWebProject(
      id: id,
      title: title ?? this.title,
      goal: goal ?? this.goal,
      platforms: List<String>.unmodifiable(platforms ?? this.platforms),
      status: status ?? this.status,
      progress: (progress ?? this.progress).clamp(0.0, 1.0).toDouble(),
      currentPhase: currentPhase ?? this.currentPhase,
      currentItem: currentItem ?? this.currentItem,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now().toUtc(),
      proposal: clearProposal ? null : proposal ?? this.proposal,
      error: clearError ? null : error ?? this.error,
      extension: extension ?? this.extension,
      storageRevision: storageRevision ?? this.storageRevision,
      preservedFields: _preservedFields,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    ...Map<String, Object?>.from(
      jsonDecode(jsonEncode(_preservedFields)) as Map,
    ),
    'id': id,
    'title': title,
    'goal': goal,
    'platforms': platforms,
    'status': status.name,
    'progress': progress,
    'currentPhase': currentPhase,
    'currentItem': currentItem,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'proposal': proposal,
    'error': error,
    'storageRevision': storageRevision,
    if (extension != null) 'extension': extension!.toJson(),
  };

  static WorkshopWebProject? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = raw['id'];
    final title = raw['title'];
    final goal = raw['goal'];
    final platforms = raw['platforms'];
    final statusName = raw['status'];
    final progress = raw['progress'];
    final currentPhase = raw['currentPhase'];
    final currentItem = raw['currentItem'];
    final createdAt = DateTime.tryParse(raw['createdAt']?.toString() ?? '');
    final updatedAt = DateTime.tryParse(raw['updatedAt']?.toString() ?? '');
    if (id is! String ||
        title is! String ||
        goal is! String ||
        platforms is! List ||
        statusName is! String ||
        progress is! num ||
        currentPhase is! String ||
        currentItem is! String ||
        createdAt == null ||
        updatedAt == null) {
      return null;
    }

    WorkshopWebProjectStatus? status;
    for (final candidate in WorkshopWebProjectStatus.values) {
      if (candidate.name == statusName) {
        status = candidate;
        break;
      }
    }
    if (status == null) return null;
    final revision = raw['storageRevision'] ?? 0;
    if (revision is! int || revision < 0) return null;

    return WorkshopWebProject(
      id: id,
      title: title,
      goal: goal,
      platforms: List<String>.unmodifiable(
        platforms
            .whereType<String>()
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty),
      ),
      status: status,
      progress: progress.toDouble().clamp(0.0, 1.0).toDouble(),
      currentPhase: currentPhase,
      currentItem: currentItem,
      createdAt: createdAt,
      updatedAt: updatedAt,
      proposal: raw['proposal'] is String ? raw['proposal'] as String : null,
      error: raw['error'] is String ? raw['error'] as String : null,
      extension: raw.containsKey('extension')
          ? AivexusProjectExtension.read(raw['extension'])
          : null,
      storageRevision: revision,
      preservedFields: Map<String, Object?>.from(raw),
    );
  }
}

final class WorkshopWebProjectStorage {
  WorkshopWebProjectStorage._(this._preferences, this.accountScope);

  static const String _legacyStorageKey = 'workshop.web.projects.v1';
  static const String backupKey =
      'workshop.web.projects.v1.backup.before-extension-v1';

  final SharedPreferences _preferences;
  final String? accountScope;
  String get _storageKey => accountScope == null
      ? _legacyStorageKey : '$_legacyStorageKey.$accountScope';
  String get _backupKey => accountScope == null
      ? backupKey : '$backupKey.$accountScope';

  static Future<WorkshopWebProjectStorage> open({String? accountScope}) async {
    final preferences = await SharedPreferences.getInstance();
    return WorkshopWebProjectStorage._(preferences, accountScope);
  }

  Future<List<WorkshopWebProject>> loadAll() async =>
      (await loadProjectLists()).active;

  /// Both lists come from the same account-scoped storage snapshot.
  Future<({List<WorkshopWebProject> active, List<WorkshopWebProject> trash})>
      loadProjectLists() async {
    await _preferences.reload();
    final envelope = _readEnvelope();
    List<WorkshopWebProject> sorted(String key) =>
        List<WorkshopWebProject>.unmodifiable(
          _projects(envelope, key: key)
            ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt)),
        );
    return (active: sorted('projects'), trash: sorted('trashedProjects'));
  }

  /// Move a saved project out of the list without deleting its files or history.
  Future<void> trashProject(WorkshopWebProject project) => _mutate((envelope) {
    _moveProject(envelope, project, from: 'projects', to: 'trashedProjects');
  });

  Future<void> restoreProject(WorkshopWebProject project) => _mutate((envelope) {
    _moveProject(envelope, project, from: 'trashedProjects', to: 'projects');
  });

  void _moveProject(
    Map<String, dynamic> envelope,
    WorkshopWebProject snapshot, {
    required String from,
    required String to,
  }) {
    final source = _projects(envelope, key: from);
    final target = _projects(envelope, key: to);
    final index = source.indexWhere((project) => project.id == snapshot.id);
    if (index < 0 ||
        source[index].storageRevision != snapshot.storageRevision ||
        target.any((project) => project.id == snapshot.id)) {
      throw const WorkshopWebProjectConflict();
    }
    final project = source[index];
    if (project.isReadOnly ||
        (from == 'projects' &&
          project.status == WorkshopWebProjectStatus.inProgress)) {
      throw StateError('Il progetto non può essere spostato.');
    }
    // Preserve the original JSON, including future fields and artefact refs.
    final row = (envelope[from] as List).removeAt(index) as Map<String, dynamic>;
    (envelope.putIfAbsent(to, () => <Object?>[]) as List).add({
      ...row,
      'storageRevision': project.storageRevision + 1,
    });
  }

  Map<String, dynamic> _readEnvelope() {
    final raw = _preferences.getString(_storageKey);
    if (raw == null) {
      return <String, dynamic>{'version': 1, 'projects': <Object?>[]};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['version'] != 1 ||
          decoded['projects'] is! List ||
          (decoded.containsKey('trashedProjects') &&
            decoded['trashedProjects'] is! List)) {
        throw const FormatException('Unsupported project envelope');
      }
      return decoded;
    } catch (_) {
      throw const FormatException(
        'Archivio progetti non leggibile. I dati originali sono conservati.',
      );
    }
  }

  List<WorkshopWebProject> _projects(
    Map<String, dynamic> envelope, {
    String key = 'projects',
  }) {
    final projects = <WorkshopWebProject>[];
    final ids = <String>{};
    for (final raw in (envelope[key] as List? ?? const <Object?>[])) {
      final project = WorkshopWebProject.fromJson(raw);
      if (project == null || !ids.add(project.id)) {
        throw const FormatException(
          'Archivio con progetti non riconosciuti. Nessun dato è stato modificato.',
        );
      }
      projects.add(project);
    }
    return projects;
  }

  // Guided physical/general projects use the same account-scoped archive,
  // revision lock and recoverable backup, but never enter software generation.
  static const _guidedKey = 'guidedProjects';
  List<WorkshopWebGuidedProject> _guidedProjects(Map<String, dynamic> envelope) {
    final raw = envelope.containsKey(_guidedKey) ? envelope[_guidedKey] : const [];
    if (raw is! List) throw const FormatException('Unsupported guided archive');
    final projects = raw.map(WorkshopWebGuidedProject.fromJson).toList();
    if (projects.map((p) => p.id).toSet().length != projects.length) {
      throw const FormatException('Duplicate guided project identity');
    }
    return projects;
  }

  Future<List<WorkshopWebGuidedProject>> loadGuidedProjects() async {
    await _preferences.reload();
    return List.unmodifiable(_guidedProjects(_readEnvelope()).reversed);
  }

  Future<WorkshopWebGuidedProject> createGuidedProject(
    WorkshopWebGuidedProject project,
  ) => _mutate((envelope) {
    final projects = _guidedProjects(envelope);
    if (project.revision != 1 || projects.any((p) => p.id == project.id)) {
      throw const WorkshopWebProjectConflict();
    }
    (envelope.putIfAbsent(_guidedKey, () => <Object?>[]) as List).add(project.toJson());
    return project;
  });

  Future<WorkshopWebGuidedProject> recordGuidedStep(
    WorkshopWebGuidedProject snapshot, String evidence,
  ) => _mutateGuided(snapshot, (current) => current.recordStep(evidence));

  Future<WorkshopWebGuidedProject> recordGuidedTrial(
    WorkshopWebGuidedProject snapshot, bool passed, String evidence,
  ) => _mutateGuided(snapshot, (current) => current.recordTrial(passed, evidence));

  Future<WorkshopWebGuidedProject> requestGuidedTool(
    WorkshopWebGuidedProject snapshot, GuidedToolCapability capability, String brief,
  ) => _mutateGuided(snapshot, (current) => current.requestTool(capability, brief));

  Future<WorkshopWebGuidedProject> recordGuidedToolEvidence(
    WorkshopWebGuidedProject snapshot, int index, String evidence,
  ) => _mutateGuided(snapshot, (current) => current.recordToolEvidence(index, evidence));

  Future<WorkshopWebGuidedProject> addGuidedTutorial(
    WorkshopWebGuidedProject snapshot, String title, String url, int? seconds,
  ) => _mutateGuided(snapshot, (current) => current.addTutorial(title, url, seconds));

  Future<WorkshopWebGuidedProject> _mutateGuided(
    WorkshopWebGuidedProject snapshot,
    WorkshopWebGuidedProject Function(WorkshopWebGuidedProject) update,
  ) => _mutate((envelope) {
    final projects = _guidedProjects(envelope);
    final index = projects.indexWhere((p) => p.id == snapshot.id);
    if (index < 0 || projects[index].revision != snapshot.revision ||
        aivexusCanonicalJson(projects[index].toJson()) !=
            aivexusCanonicalJson(snapshot.toJson())) {
      throw const WorkshopWebProjectConflict();
    }
    final saved = update(projects[index]);
    (envelope[_guidedKey] as List)[index] = saved.toJson();
    return saved;
  });

  /// Upserts only supplied projects. Missing rows never mean deletion.
  /// Retained for existing callers; new code should consume saveProject's result.
  Future<void> save(Iterable<WorkshopWebProject> projects) async {
    final updates = projects.toList(growable: false);
    await _mutate((envelope) {
      for (final project in updates) {
        _upsert(envelope, project);
      }
    });
  }

  /// Revision compare-and-swap runs inside an origin-wide browser lock.
  Future<WorkshopWebProject> saveProject(WorkshopWebProject project) =>
      _mutate((envelope) => _upsert(envelope, project));

  WorkshopWebProject _upsert(
    Map<String, dynamic> envelope,
    WorkshopWebProject project,
  ) {
    if (_projects(envelope, key: 'trashedProjects')
        .any((item) => item.id == project.id)) {
      throw const WorkshopWebProjectConflict();
    }
    final projects = _projects(envelope);
    final index = projects.indexWhere((item) => item.id == project.id);
    final previous = index < 0 ? null : projects[index];
    if (previous != null) {
      final before = previous.toJson()
        ..remove('updatedAt')
        ..remove('storageRevision');
      final after = project.toJson()
        ..remove('updatedAt')
        ..remove('storageRevision');
      if (aivexusCanonicalJson(before) == aivexusCanonicalJson(after))
        return previous;
    }
    if (project.isReadOnly || (previous?.isReadOnly ?? false)) {
      throw StateError(
        'Progetto aperto in sola lettura: estensione non supportata.',
      );
    }
    if (project.storageRevision != (previous?.storageRevision ?? 0)) {
      throw const WorkshopWebProjectConflict();
    }
    if (previous != null && previous.projectKind != project.projectKind) {
      throw StateError(
        'Il tipo di un progetto esistente non può essere cambiato.',
      );
    }
    if (previous?.extension != null) {
      final oldExtension = previous!.extension!;
      if (project.extension == null) {
        throw StateError('L’estensione esistente deve essere conservata.');
      }
      final nextExtension = project.extension!;
      final before = Map<String, Object?>.from(oldExtension.toJson()! as Map)
        ..remove('artifacts')
        ..remove('validationRefs')
        ..remove('specRevision');
      final after = Map<String, Object?>.from(nextExtension.toJson()! as Map)
        ..remove('artifacts')
        ..remove('validationRefs')
        ..remove('specRevision');
      final changed =
          aivexusCanonicalJson(before) != aivexusCanonicalJson(after) ||
          previous.goal != project.goal ||
          aivexusCanonicalJson(previous.platforms) !=
              aivexusCanonicalJson(project.platforms);
      if (nextExtension.specRevision! < oldExtension.specRevision! ||
          (changed &&
              nextExtension.specRevision! <= oldExtension.specRevision!)) {
        throw StateError(
          'La specifica modificata richiede una nuova revisione.',
        );
      }
      final oldArtifacts = (oldExtension.toJson()! as Map)['artifacts'] as List;
      final nextArtifacts =
          (nextExtension.toJson()! as Map)['artifacts'] as List;
      if (!oldArtifacts.every(
        (artifact) => nextArtifacts.any(
          (next) =>
              aivexusCanonicalJson(artifact) == aivexusCanonicalJson(next),
        ),
      )) {
        throw StateError(
          'Gli artefatti già prodotti devono restare nella cronologia.',
        );
      }
    }
    final saved = WorkshopWebProject.fromJson(<String, dynamic>{
      if (previous != null) ...previous.toJson(),
      ...project.toJson(),
      'storageRevision': (previous?.storageRevision ?? 0) + 1,
      if (previous != null) 'createdAt': previous.createdAt.toIso8601String(),
    })!;
    final rows = envelope['projects'] as List;
    if (index < 0) {
      rows.add(saved.toJson());
    } else {
      rows[index] = saved.toJson();
    }
    return saved;
  }

  Future<List<AivexusResourceExchange>> loadResourceExchanges() async {
    await _preferences.reload();
    final raw = _readEnvelope()['resourceExchanges'];
    if (raw == null) return const <AivexusResourceExchange>[];
    if (raw is! Map) throw const FormatException('Invalid exchange archive');
    return raw.values.map(AivexusResourceExchange.read).toList(growable: false);
  }

  Future<AivexusResourceExchange> saveResourceExchange(
    AivexusResourceExchange exchange,
  ) => _mutate((envelope) {
    final projects = _projects(envelope);
    final requester = projects.where(
      (p) => p.id == exchange.requesterProjectId,
    );
    if (requester.isEmpty)
      throw StateError('Progetto richiedente inesistente.');
    if (requester.single.isReadOnly)
      throw StateError('Progetto richiedente in sola lettura.');
    final records = envelope.putIfAbsent(
      'resourceExchanges',
      () => <String, dynamic>{},
    );
    if (records is! Map)
      throw const FormatException('Invalid exchange archive');
    final raw = records[exchange.requestId];
    final previous = raw == null ? null : AivexusResourceExchange.read(raw);
    if (previous != null) {
      if (previous.semanticIdentity != exchange.semanticIdentity) {
        throw StateError('requestId già usato per una richiesta differente.');
      }
      // Retrying the same initial request never resets produced/accepted work.
      if (exchange.recordRevision == 0 && exchange.status == 'requested')
        return previous;
      if (aivexusCanonicalJson(previous.toJson()) ==
          aivexusCanonicalJson(exchange.toJson())) {
        return previous;
      }
    } else if (exchange.status != 'requested' ||
        (requester.single.extension?.specRevision ?? 1) !=
            exchange.requesterSpecRevision) {
      throw StateError(
        'Richiesta iniziale non riferita alla revisione corrente.',
      );
    }
    if (exchange.recordRevision != (previous?.recordRevision ?? 0)) {
      throw const WorkshopWebProjectConflict();
    }
    if (previous != null && !previous.canTransitionTo(exchange.status)) {
      throw StateError('Transizione richiesta non consentita.');
    }
    final produced = exchange.result;
    if (produced != null) {
      final producer = projects.where(
        (p) => p.id == produced['producerProjectId'],
      );
      if (producer.isEmpty ||
          producer.single.isReadOnly ||
          producer.single.extension == null) {
        throw StateError('Progetto produttore non disponibile.');
      }
      final artifacts =
          (producer.single.extension!.toJson()! as Map)['artifacts'] as List;
      if (!artifacts.any(
        (artifact) =>
            (artifact as Map)['ref'] == produced['artifactRef'] &&
            artifact['sha256'] == produced['sha256'] &&
            artifact['sizeBytes'] == produced['sizeBytes'] &&
            artifact['sourceSpecRevision'] ==
                produced['producerSpecRevision'] &&
            artifact['role'] == produced['role'] &&
            artifact['format'] == produced['format'] &&
            artifact['mimeType'] == produced['mimeType'] &&
            aivexusCanonicalJson(artifact['generator']) ==
                aivexusCanonicalJson(produced['generator']),
      )) {
        throw StateError(
          'Il risultato non corrisponde a un artefatto persistito.',
        );
      }
    }
    final saved = exchange.withRecordRevision(
      (previous?.recordRevision ?? 0) + 1,
    );
    records[exchange.requestId] = saved.toJson();
    return saved;
  });

  Future<T> _mutate<T>(
    T Function(Map<String, dynamic>) action,
  ) => withWorkshopStorageLock(_storageKey, () async {
    await _preferences.reload();
    final original = _preferences.getString(_storageKey);
    final envelope = _readEnvelope();
    final result = action(envelope);
    final encoded = jsonEncode(envelope);
    if (encoded == original) return result;
    if (original != null && _preferences.getString(_backupKey) == null) {
      if (!await _preferences.setString(_backupKey, original)) {
        throw StateError(
          'Impossibile salvare la copia recuperabile dei progetti.',
        );
      }
    }
    // No 100-row truncation. Quota errors reach the UI; old data stays intact.
    if (!await _preferences.setString(_storageKey, encoded)) {
      throw StateError(
        'Salvataggio non riuscito. Controlla lo spazio disponibile.',
      );
    }
    return result;
  });
}

final class WorkshopWebProjectConflict implements Exception {
  const WorkshopWebProjectConflict();
  @override
  String toString() =>
      'Il progetto è stato modificato in un’altra scheda. Ricaricalo prima di riprovare.';
}
