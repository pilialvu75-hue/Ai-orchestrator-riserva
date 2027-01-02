import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_disclosure_consent.dart';

/// Executed checkpoint stage. This does NOT authorize Cloud access.
enum HybridCheckpointExecutor { none, local, cloud }

/// Persisted states deliberately exclude "running": reopening the app never
/// resumes a task, sends a Cloud request, or restores an approval implicitly.
enum HybridCheckpointStatus { paused, completed }

/// Metadata-only progress for a multi-step HYBRID job. User prompts, replies,
/// history, secrets, account identities and model text are never persisted.
final class HybridProgressCheckpoint {
  const HybridProgressCheckpoint({
    required this.ownerId,
    required this.sessionId,
    required this.taskId,
    required this.totalSteps,
    required this.completedSteps,
    required this.revision,
    required this.lastExecutor,
    required this.status,
    required this.updatedAt,
    this.localAttemptId,
  });

  final String ownerId;
  final String sessionId;
  final String taskId;
  final int totalSteps;
  final int completedSteps;
  final int revision;
  final HybridCheckpointExecutor lastExecutor;
  final HybridCheckpointStatus status;
  final DateTime updatedAt;

  /// Unresolved durable LOCAL dispatch intent, not an assertion of running.
  /// Null on legacy records and after a confirmed commit or reviewed retry.
  final String? localAttemptId;

  bool get canContinue =>
      status == HybridCheckpointStatus.paused &&
      completedSteps < totalSteps;
}

/// Durable registration/cleanup metadata, never prompt or result content.
enum HybridManagedTaskState { creating, ready, deleting }

final class HybridManagedCheckpointTask {
  const HybridManagedCheckpointTask({
    required this.taskId, required this.totalSteps, required this.state,
  });
  final String taskId;
  final int totalSteps;
  final HybridManagedTaskState state;
}

/// OS-protected and authenticated, progress-only HYBRID checkpoint journal.
///
/// Reads require a trusted owner/session authorization callback. All changes
/// are serialized in this Dart isolate and require the expected revision.
/// No method here calls inference, web tools, or any Cloud provider. A prior
/// Cloud approval never grants permission for the next checkpoint.
final class HybridProgressCheckpointJournal {
  HybridProgressCheckpointJournal({
    required HybridCloudConsentStorage storage,
    required Future<bool> Function(String ownerId, String sessionId)
        authorizeOwnerSession,
    DateTime Function()? now,
  })  : _storage = storage,
        _authorizeOwnerSession = authorizeOwnerSession,
        _now = now ?? DateTime.now;

  static const String _version = 'AIVEXUS_HYBRID_PROGRESS_V1';
  static const String _keyPrefix = 'aivexus.hybrid.progress.v1.';
  static const String _secretKey = 'aivexus.hybrid.progress.hmac.v1';
  static const String _catalogPrefix = 'aivexus.hybrid.catalog.h59.';
  static const int maxManagedTasksPerChat = 32;
  static final RegExp _identifier = RegExp(r'^[A-Za-z0-9_:.-]{1,128}$');
  static final _attemptFormat = RegExp(r'^[A-Za-z0-9_-]{22}$');
  static Future<void> _mutationTail = Future<void>.value();

  final HybridCloudConsentStorage _storage;
  final Future<bool> Function(String ownerId, String sessionId)
      _authorizeOwnerSession;
  final DateTime Function() _now;

  /// Only metadata for explicitly registered tasks. Legacy raw journal
  /// records are not silently adopted. Invalid catalog data fails closed.
  Future<List<HybridManagedCheckpointTask>> listManagedTasks({
    required String ownerId,
    required String sessionId,
    bool requireExisting = false,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, 'catalog');
    return List<HybridManagedCheckpointTask>.unmodifiable(
      await _readCatalog(ownerId, sessionId, requireExisting: requireExisting));
  });

  /// Establish an authenticated empty catalog before the chat deletion
  /// guard is set. Never replace an existing damaged catalog.
  Future<void> ensureManagedCatalog({
    required String ownerId,
    required String sessionId,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, 'catalog');
    final tasks = await _readCatalog(ownerId, sessionId);
    if (await _storage.read(_catalogKey(ownerId, sessionId)) == null) {
      await _writeCatalog(ownerId, sessionId, tasks);
    }
  });

  /// Remove only the authenticated empty catalog after payloads are purged.
  /// The caller first releases the chat guard; no task data remains.
  Future<void> removeEmptyManagedCatalog({
    required String ownerId,
    required String sessionId,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, 'catalog');
    final tasks = await _readCatalog(ownerId, sessionId);
    if (tasks.isNotEmpty) throw StateError('Managed catalog is not empty');
    final key = _catalogKey(ownerId, sessionId);
    await _storage.delete(key);
    if (await _storage.read(key) != null) {
      throw StateError('Protected checkpoint catalog deletion failed');
    }
  });

  /// Persist catalog membership BEFORE creating plan/progress payloads.
  Future<void> registerManagedTask({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required int totalSteps,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, taskId);
    final tasks = await _readCatalog(ownerId, sessionId);
    if (totalSteps < 1 || totalSteps > 1000 ||
        tasks.length >= maxManagedTasksPerChat ||
        tasks.any((task) => task.taskId == taskId) ||
        await _storage.read(_recordKey(ownerId, sessionId, taskId)) != null) {
      throw StateError('Invalid, duplicate or excessive managed checkpoint');
    }
    await _writeCatalog(ownerId, sessionId, [
      ...tasks,
      HybridManagedCheckpointTask(taskId: taskId, totalSteps: totalSteps,
        state: HybridManagedTaskState.creating),
    ]);
  });

  /// Caller first verifies the immutable plan. No inference is invoked.
  Future<void> markManagedTaskReady({
    required String ownerId,
    required String sessionId,
    required String taskId,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, taskId);
    final tasks = await _readCatalog(ownerId, sessionId);
    final index = tasks.indexWhere((task) => task.taskId == taskId);
    if (index < 0 || tasks[index].state != HybridManagedTaskState.creating) {
      throw StateError('Managed checkpoint registration is not pending');
    }
    final progress = await _read(ownerId, sessionId, taskId);
    if (progress == null || progress.totalSteps != tasks[index].totalSteps ||
        progress.revision != 0 || progress.localAttemptId != null) {
      throw StateError('Managed checkpoint registration is incomplete');
    }
    tasks[index] = HybridManagedCheckpointTask(
      taskId: taskId, totalSteps: tasks[index].totalSteps,
      state: HybridManagedTaskState.ready);
    await _writeCatalog(ownerId, sessionId, tasks);
  });

  /// Persist deletion intent before removing any payload. Idempotent after
  /// interruption. Caller must quiesce the actual inference runtime.
  Future<HybridManagedCheckpointTask> markManagedTaskDeleting({
    required String ownerId,
    required String sessionId,
    required String taskId,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, taskId);
    final tasks = await _readCatalog(ownerId, sessionId);
    final index = tasks.indexWhere((task) => task.taskId == taskId);
    if (index < 0) throw StateError('Unknown managed checkpoint');
    final task = tasks[index];
    if (task.state == HybridManagedTaskState.deleting) return task;
    final deleting = HybridManagedCheckpointTask(taskId: taskId,
      totalSteps: task.totalSteps, state: HybridManagedTaskState.deleting);
    tasks[index] = deleting;
    await _writeCatalog(ownerId, sessionId, tasks);
    return deleting;
  });

  /// Cleanup-only storage fence. Receipts and plan are removed by their
  /// owning stores; the catalog survives until both confirm deletion.
  Future<HybridManagedCheckpointTask> requireManagedDeletion({
    required String ownerId,
    required String sessionId,
    required String taskId,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, taskId);
    final tasks = await _readCatalog(ownerId, sessionId);
    final task = tasks.where((task) => task.taskId == taskId).firstOrNull;
    if (task == null || task.state != HybridManagedTaskState.deleting ||
        await _storage.read(_recordKey(ownerId, sessionId, taskId)) != null) {
      throw StateError('Managed checkpoint deletion is not fenced');
    }
    return task;
  });

  /// Caller must have confirmed plan and all possible receipt removals.
  Future<void> finishManagedDeletion({
    required String ownerId,
    required String sessionId,
    required String taskId,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, taskId);
    final tasks = await _readCatalog(ownerId, sessionId);
    final index = tasks.indexWhere((task) => task.taskId == taskId);
    if (index < 0 || tasks[index].state != HybridManagedTaskState.deleting ||
        await _storage.read(_recordKey(ownerId, sessionId, taskId)) != null) {
      throw StateError('Managed checkpoint deletion is incomplete');
    }
    tasks.removeAt(index);
    await _writeCatalog(ownerId, sessionId, tasks);
  });

  String _catalogKey(String owner, String session) =>
      _catalogPrefix + sha256.convert(utf8.encode(
        jsonEncode(<String>[owner, session]))).toString();

  Future<List<HybridManagedCheckpointTask>> _readCatalog(
      String owner, String session, {bool requireExisting = false}) async {
    final scope = _catalogKey(owner, session);
    final raw = await _storage.read(scope);
    if (raw == null) {
      if (requireExisting) {
        throw StateError('Expected protected checkpoint catalog is missing');
      }
      return <HybridManagedCheckpointTask>[];
    }
    try {
      final envelope = jsonDecode(raw);
      if (envelope is! Map<String, dynamic>) throw const FormatException();
      final payload = envelope['payload'];
      final signature = envelope['mac'];
      final key = await _macKey(create: false);
      if (payload is! String || payload.length > 32768 || signature is! String ||
          key == null || !_sameMac(_mac(key, payload), signature)) {
        throw const FormatException();
      }
      final data = jsonDecode(payload);
      if (data is! Map<String, dynamic> || data['version'] != 1 ||
          data['scope'] != scope || data['tasks'] is! List) {
        throw const FormatException();
      }
      final items = data['tasks'] as List;
      if (items.length > maxManagedTasksPerChat) throw const FormatException();
      final tasks = <HybridManagedCheckpointTask>[];
      final ids = <String>{};
      for (final item in items) {
        if (item is! Map<String, dynamic>) throw const FormatException();
        final id = item['id'];
        final total = item['total'];
        final state = HybridManagedTaskState.values
            .where((value) => value.name == item['state']).firstOrNull;
        if (id is! String || !_identifier.hasMatch(id) || !ids.add(id) ||
            total is! int || total < 1 || total > 1000 || state == null) {
          throw const FormatException();
        }
        tasks.add(HybridManagedCheckpointTask(
          taskId: id, totalSteps: total, state: state));
      }
      return tasks;
    } catch (_) {
      throw StateError('Protected checkpoint catalog missing integrity');
    }
  }

  Future<void> _writeCatalog(String owner, String session,
      List<HybridManagedCheckpointTask> tasks) async {
    final scope = _catalogKey(owner, session);
    // Keep an authenticated empty record until the chat guard is released.
    // Missing storage must not masquerade as completed protected deletion.
    final key = await _macKey(create: true);
    if (key == null) throw StateError('Protected catalog integrity unavailable');
    final payload = jsonEncode(<String, Object>{
      'version': 1, 'scope': scope,
      'tasks': tasks.map((task) => <String, Object>{
        'id': task.taskId, 'total': task.totalSteps, 'state': task.state.name,
      }).toList(growable: false),
    });
    final envelope = jsonEncode(<String, String>{
      'payload': payload, 'mac': _mac(key, payload),
    });
    await _storage.write(scope, envelope);
    if (await _storage.read(scope) != envelope) {
      throw StateError('Protected checkpoint catalog readback failed');
    }
  }

  /// Starts with zero completed steps and PAUSED status, never running.
  Future<HybridProgressCheckpoint> begin({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required int totalSteps,
  }) => _serialize(() async {
        await _requireAuthorized(ownerId, sessionId, taskId);
        if (totalSteps < 1 || totalSteps > 1000) {
          throw ArgumentError.value(totalSteps, 'totalSteps');
        }
        final key = _recordKey(ownerId, sessionId, taskId);
        // An existing corrupt record also blocks replacement: fail closed.
        if (await _storage.read(key) != null) {
          throw StateError('Checkpoint already exists; explicit deletion required');
        }
        final entry = HybridProgressCheckpoint(
          ownerId: ownerId,
          sessionId: sessionId,
          taskId: taskId,
          totalSteps: totalSteps,
          completedSteps: 0,
          revision: 0,
          lastExecutor: HybridCheckpointExecutor.none,
          status: HybridCheckpointStatus.paused,
          updatedAt: _now().toUtc(),
        );
        await _write(entry);
        return entry;
      });

  /// Metadata is safe to inspect after restart; never auto-resume.
  Future<HybridProgressCheckpoint?> load({
    required String ownerId,
    required String sessionId,
    required String taskId,
  }) => _serialize(() async {
        await _requireAuthorized(ownerId, sessionId, taskId);
        return _read(ownerId, sessionId, taskId);
      });

  /// Persist the intent before entering LOCAL inference. Never dispatches.
  /// A restart retains this marker until a verified commit or explicit retry.
  Future<HybridProgressCheckpoint> reserveLocalAttempt({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required int expectedRevision,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, taskId);
    final current = await _read(ownerId, sessionId, taskId);
    if (current == null || !current.canContinue ||
        current.revision != expectedRevision || current.localAttemptId != null) {
      throw StateError('Missing, stale or unresolved LOCAL checkpoint attempt');
    }
    final random = Random.secure();
    final attemptId = base64UrlEncode(
      List<int>.generate(16, (_) => random.nextInt(256)),
    ).replaceAll('=', '');
    final updated = _withAttempt(current, attemptId);
    await _write(updated);
    return updated;
  });

  /// Storage primitive for a known-ended, uncommitted attempt or an explicit
  /// reviewed retry. The evidence coordinator must first rule out a receipt
  /// and active runtime. Exact attempt ID fences stale acknowledgements.
  Future<HybridProgressCheckpoint> clearLocalAttempt({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required int expectedRevision,
    required String expectedAttemptId,
  }) => _serialize(() async {
    await _requireAuthorized(ownerId, sessionId, taskId);
    final current = await _read(ownerId, sessionId, taskId);
    if (current == null || !current.canContinue ||
        current.revision != expectedRevision ||
        current.localAttemptId != expectedAttemptId ||
        !_attemptFormat.hasMatch(expectedAttemptId)) {
      throw StateError('Missing or stale LOCAL checkpoint attempt');
    }
    final updated = _withAttempt(current, null);
    await _write(updated);
    return updated;
  });

  HybridProgressCheckpoint _withAttempt(
      HybridProgressCheckpoint current, String? attemptId) =>
      HybridProgressCheckpoint(
        ownerId: current.ownerId, sessionId: current.sessionId,
        taskId: current.taskId, totalSteps: current.totalSteps,
        completedSteps: current.completedSteps, revision: current.revision,
        lastExecutor: current.lastExecutor, status: current.status,
        updatedAt: _now().toUtc(), localAttemptId: attemptId,
      );

  /// Commits exactly one completed local/Cloud stage.
  ///
  /// The caller must have already finished that stage and independently
  /// approved any Cloud disclosure. This function never invokes a model.
  Future<HybridProgressCheckpoint> completeStep({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required int expectedRevision,
    required HybridCheckpointExecutor executor,
    String? expectedAttemptId,
  }) => _serialize(() async {
        await _requireAuthorized(ownerId, sessionId, taskId);
        if (executor == HybridCheckpointExecutor.none) {
          throw ArgumentError.value(executor, 'executor');
        }
        final current = await _read(ownerId, sessionId, taskId);
        if (current == null || !current.canContinue ||
            current.revision != expectedRevision ||
            current.localAttemptId != expectedAttemptId ||
            (current.localAttemptId != null &&
             executor != HybridCheckpointExecutor.local)) {
          throw StateError('Missing, corrupt, finished or stale checkpoint');
        }
        final next = current.completedSteps + 1;
        final updated = HybridProgressCheckpoint(
          ownerId: ownerId,
          sessionId: sessionId,
          taskId: taskId,
          totalSteps: current.totalSteps,
          completedSteps: next,
          revision: current.revision + 1,
          lastExecutor: executor,
          status: next == current.totalSteps
              ? HybridCheckpointStatus.completed
              : HybridCheckpointStatus.paused,
          updatedAt: _now().toUtc(),
        );
        await _write(updated);
        return updated;
      });

  Future<void> remove({
    required String ownerId,
    required String sessionId,
    required String taskId,
  }) => _serialize(() async {
        await _requireAuthorized(ownerId, sessionId, taskId);
        final key = _recordKey(ownerId, sessionId, taskId);
        await _storage.delete(key);
        if (await _storage.read(key) != null) {
          throw StateError('Protected checkpoint deletion readback failed');
        }
      });

  Future<void> _requireAuthorized(
      String ownerId, String sessionId, String taskId) async {
    for (final id in <String>[ownerId, sessionId, taskId]) {
      if (!_identifier.hasMatch(id)) {
        throw ArgumentError('Checkpoint identity must be a bounded opaque ID');
      }
    }
    if (!await _authorizeOwnerSession(ownerId, sessionId)) {
      throw StateError('Checkpoint owner/session authorization denied');
    }
  }

  String _recordKey(String owner, String session, String task) {
    final encoded = utf8.encode(jsonEncode(<String>[owner, session, task]));
    return _keyPrefix + sha256.convert(encoded).toString();
  }

  Future<List<int>?> _macKey({required bool create}) async {
    final previous = await _storage.read(_secretKey);
    if (previous != null) {
      try {
        final bytes = base64.decode(previous);
        if (bytes.length != 32) return null;
        return bytes;
      } catch (_) {
        return null;
      }
    }
    if (!create) return null;
    final random = Random.secure();
    final key = List<int>.generate(32, (_) => random.nextInt(256));
    final encoded = base64.encode(key);
    await _storage.write(_secretKey, encoded);
    if (await _storage.read(_secretKey) != encoded) {
      throw StateError('Protected checkpoint integrity key readback failed');
    }
    return key;
  }

  String _mac(List<int> key, String payload) =>
      Hmac(sha256, key).convert(utf8.encode(payload)).toString();

  bool _sameMac(String left, String right) {
    if (left.length != right.length) return false;
    var difference = 0;
    for (var i = 0; i < left.length; i++) {
      difference |= left.codeUnitAt(i) ^ right.codeUnitAt(i);
    }
    return difference == 0;
  }

  Future<void> _write(HybridProgressCheckpoint entry) async {
    final key = await _macKey(create: true);
    if (key == null) {
      throw StateError('Protected checkpoint integrity key is unavailable');
    }
    final scope = _recordKey(entry.ownerId, entry.sessionId, entry.taskId);
    final payload = jsonEncode(<String, Object>{
      'version': _version,
      'scope': scope,
      'total': entry.totalSteps,
      'completed': entry.completedSteps,
      'revision': entry.revision,
      'executor': entry.lastExecutor.name,
      'status': entry.status.name,
      'updatedAt': entry.updatedAt.toUtc().toIso8601String(),
      if (entry.localAttemptId != null) 'localAttemptId': entry.localAttemptId!,
    });
    final envelope = jsonEncode(<String, String>{
      'payload': payload,
      'mac': _mac(key, payload),
    });
    await _storage.write(scope, envelope);
    // A successful Future alone is not a durable acknowledgement.
    if (await _storage.read(scope) != envelope) {
      throw StateError('Protected checkpoint progress readback failed');
    }
  }

  Future<HybridProgressCheckpoint?> _read(
      String owner, String session, String task) async {
    final scope = _recordKey(owner, session, task);
    final encoded = await _storage.read(scope);
    if (encoded == null) return null;
    try {
      final outer = jsonDecode(encoded);
      if (outer is! Map<String, dynamic>) return null;
      final payload = outer['payload'];
      final mac = outer['mac'];
      if (payload is! String || mac is! String) return null;
      final key = await _macKey(create: false);
      if (key == null || !_sameMac(_mac(key, payload), mac)) return null;
      final data = jsonDecode(payload);
      if (data is! Map<String, dynamic> ||
          data['version'] != _version ||
          data['scope'] != scope) return null;
      final total = data['total'];
      final complete = data['completed'];
      final revision = data['revision'];
      final executorValue = data['executor'];
      final statusValue = data['status'];
      final timestamp = data['updatedAt'];
      final attemptId = data['localAttemptId'];
      if (data.containsKey('localAttemptId') &&
          (attemptId is! String || !_attemptFormat.hasMatch(attemptId))) return null;
      if (total is! int || total < 1 || total > 1000 ||
          complete is! int || complete < 0 || complete > total ||
          revision is! int || revision != complete ||
          timestamp is! String ||
          executorValue is! String || statusValue is! String) return null;
      final executor = HybridCheckpointExecutor.values
          .where((value) => value.name == executorValue).firstOrNull;
      final status = HybridCheckpointStatus.values
          .where((value) => value.name == statusValue).firstOrNull;
      if (executor == null || status == null ||
          (complete == 0) != (executor == HybridCheckpointExecutor.none) ||
          (complete == total) != (status == HybridCheckpointStatus.completed) ||
          (attemptId != null && complete == total)) {
        return null;
      }
      final updatedAt = DateTime.tryParse(timestamp);
      if (updatedAt == null || !updatedAt.isUtc) return null;
      return HybridProgressCheckpoint(
        ownerId: owner,
        sessionId: session,
        taskId: task,
        totalSteps: total,
        completedSteps: complete,
        revision: revision,
        lastExecutor: executor,
        status: status,
        updatedAt: updatedAt,
        localAttemptId: attemptId as String?,
      );
    } catch (_) {
      // Never recover progress from a malformed, tampered or partial record.
      return null;
    }
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _mutationTail = _mutationTail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}
