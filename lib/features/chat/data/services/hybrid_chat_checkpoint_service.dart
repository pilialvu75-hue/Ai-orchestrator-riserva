import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_disclosure_consent.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_local_identity.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_immutable_step_plan_store.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_local_continuation_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_local_step_coordinator.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_progress_checkpoint_journal.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_protected_resume_adapter.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_resume_preflight.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_semantic_step_evidence_store.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:uuid/uuid.dart';

import 'chat_session_store.dart';
import 'hybrid_chat_checkpoint_access.dart';

/// Explicit Chat-facing lifecycle for protected checkpoints. Reuses H48–H58
/// and the existing InferenceService. No ordinary-chat interception, startup
/// execution, automatic retry, remote dispatch, or Cloud approval.
/// UI callers must review plans, validate results independently and obtain
/// trusted teardown confirmation before destructive/retry operations.
final class HybridChatCheckpointService {
  HybridChatCheckpointService._(
    this._access, HybridCloudConsentStorage storage, InferenceService inference,
  ) {
    _journal = HybridProgressCheckpointJournal(
      storage: storage, authorizeOwnerSession: _access.authorizeOwnerSession);
    _plans = HybridImmutableStepPlanStore(storage: storage, journal: _journal);
    final evidence = HybridSemanticStepEvidenceStore(
      storage: storage, journal: _journal);
    _resume = HybridProtectedResumeAdapter(
      journal: _journal, plans: _plans, evidence: evidence);
    _continuation = HybridLocalContinuationService(
      inference: inference,
      coordinator: HybridLocalStepCoordinator(
        journal: _journal, resume: _resume, evidence: evidence));
    // Cleanup authorization is intentionally never connected to inference.
    _cleanupJournal = HybridProgressCheckpointJournal(
      storage: storage, authorizeOwnerSession: _access.authorizeCleanup);
    _cleanupPlans = HybridImmutableStepPlanStore(
      storage: storage, journal: _cleanupJournal);
    _cleanupEvidence = HybridSemanticStepEvidenceStore(
      storage: storage, journal: _cleanupJournal);
  }

  final HybridChatCheckpointAccess _access;
  late final HybridProgressCheckpointJournal _journal, _cleanupJournal;
  late final HybridImmutableStepPlanStore _plans, _cleanupPlans;
  late final HybridSemanticStepEvidenceStore _cleanupEvidence;
  late final HybridProtectedResumeAdapter _resume;
  late final HybridLocalContinuationService _continuation;

  static final _activeScopes = <(String, String)>{};

  String get _owner => _access.ownerId;
  String get _scope => _access.scopeId;

  /// Opening an existing scope does not create tasks or execute anything.
  /// Only explicit reviewed registration may establish a new chat binding.
  /// Cleanup-only binding also permits a trashed chat, never inference.
  static Future<HybridChatCheckpointService> open({
    required ChatSessionStore sessions,
    required HybridCloudLocalIdentity identity,
    required HybridCloudLocalSession principal,
    required HybridCloudConsentStorage storage,
    required InferenceService inference,
    required String chatSessionId,
    bool createScopeForReviewedPlan = false,
    bool cleanupOnly = false,
  }) async {
    final access = await HybridChatCheckpointAccess.bind(
      sessions: sessions, identity: identity, principal: principal,
      chatSessionId: chatSessionId,
      createScopeForReviewedPlan: createScopeForReviewedPlan,
      cleanupOnly: cleanupOnly,
    );
    return HybridChatCheckpointService._(access, storage, inference);
  }

  /// Serializes explicit lifecycle actions across facades in this isolate.
  /// Does not claim cross-process atomicity or native runtime teardown.
  Future<T> _exclusive<T>(Future<T> Function() operation) async {
    final key = (_owner, _scope);
    if (!_activeScopes.add(key)) {
      throw StateError('HYBRID checkpoint chat operation already active');
    }
    try {
      return await operation();
    } finally {
      _activeScopes.remove(key);
    }
  }

  Future<List<HybridManagedCheckpointTask>> _list() async {
    final pending = await _access.hasDataPending();
    final tasks = await _cleanupJournal.listManagedTasks(
      ownerId: _owner, sessionId: _scope, requireExisting: pending);
    if (!pending && tasks.isNotEmpty) {
      throw StateError('Managed checkpoint deletion guard is missing');
    }
    return tasks;
  }

  /// Cleanup metadata only, including interrupted registrations/deletions.
  Future<List<HybridManagedCheckpointTask>> listTasks() => _exclusive(_list);

  Future<void> _requireReady(String taskId) async {
    if (!await _access.hasDataPending()) {
      throw StateError('Managed checkpoint deletion guard is missing');
    }
    final tasks = await _journal.listManagedTasks(
      ownerId: _owner, sessionId: _scope, requireExisting: true);
    if (!tasks.any((task) => task.taskId == taskId &&
        task.state == HybridManagedTaskState.ready)) {
      throw StateError('HYBRID checkpoint is not ready for execution');
    }
  }

  /// Register an immutable reviewed plan without invoking any model.
  /// Set the SQLite deletion guard BEFORE recording any protected payload.
  /// A partial registration remains discoverable for explicit deletion.
  Future<String> registerReviewedPlan({
    required HybridImmutableStepPlan plan,
    required bool reviewConfirmed,
  }) => _exclusive(() async {
    if (!reviewConfirmed) throw StateError('Plan review not confirmed');
    // The guard always implies a signed catalog exists. Never recreate a
    // missing catalog while a pending guard says task payloads may exist.
    final pending = await _access.hasDataPending();
    final tasks = await _journal.listManagedTasks(ownerId: _owner,
      sessionId: _scope, requireExisting: pending);
    if (!pending && tasks.isNotEmpty) {
      throw StateError('Managed checkpoint deletion guard is missing');
    }
    if (!pending) {
      await _journal.ensureManagedCatalog(ownerId: _owner, sessionId: _scope);
      await _access.setDataPending(true);
    }
    final taskId = const Uuid().v4();
    await _journal.registerManagedTask(ownerId: _owner, sessionId: _scope,
      taskId: taskId, totalSteps: plan.steps.length);
    await _journal.begin(ownerId: _owner, sessionId: _scope,
      taskId: taskId, totalSteps: plan.steps.length);
    await _plans.save(ownerId: _owner, sessionId: _scope,
      taskId: taskId, plan: plan);
    final saved = await _plans.load(ownerId: _owner, sessionId: _scope,
      taskId: taskId);
    if (saved == null || saved.steps.length != plan.steps.length) {
      throw StateError('Checkpoint plan verification failed');
    }
    await _journal.markManagedTaskReady(
      ownerId: _owner, sessionId: _scope, taskId: taskId);
    return taskId;
  });

  Future<HybridResumePreview> inspect(String taskId) => _exclusive(() async {
    await _requireReady(taskId);
    return _resume.inspect(ownerId: _owner, sessionId: _scope, taskId: taskId);
  });

  Future<HybridProgressCheckpoint> continueOneLocal({
    required String taskId,
    required Future<bool> Function(HybridVerifiedStepResult result) validateResult,
    int maxTokens = 512,
    CancellationToken? cancellationToken,
  }) => _exclusive(() async {
    await _requireReady(taskId);
    return _continuation.continueOneLocal(
      ownerId: _owner, sessionId: _scope, taskId: taskId,
      runtimeSessionId: _access.chatSessionId,
      validateResult: validateResult, maxTokens: maxTokens,
      cancellationToken: cancellationToken);
  });

  Future<HybridProgressCheckpoint> reconcileStoredReceipt({
    required String taskId,
    required int expectedRevision,
    CancellationToken? cancellationToken,
  }) => _exclusive(() async {
    await _requireReady(taskId);
    return _continuation.reconcileStoredReceipt(
      ownerId: _owner, sessionId: _scope, taskId: taskId,
      expectedRevision: expectedRevision, cancellationToken: cancellationToken);
  });

  Future<HybridProgressCheckpoint> authorizeRetryAfterReview({
    required String taskId,
    required int expectedRevision,
    required String expectedAttemptId,
    required bool runtimeTeardownConfirmed,
  }) => _exclusive(() async {
    await _requireReady(taskId);
    return _continuation.authorizeRetryAfterReview(
      ownerId: _owner, sessionId: _scope, taskId: taskId,
      expectedRevision: expectedRevision, expectedAttemptId: expectedAttemptId,
      runtimeTeardownConfirmed: runtimeTeardownConfirmed);
  });

  /// Explicit deletion only. Progress is fenced first, then all possible
  /// receipts and the plan are removed. A failure keeps catalog + chat guard.
  Future<void> purgeTask({
    required String taskId,
    required bool deletionConfirmed,
    required bool runtimeTeardownConfirmed,
  }) => _exclusive(() async {
    _requirePurgeApproval(deletionConfirmed, runtimeTeardownConfirmed);
    await _list();
    await _purgeTask(taskId);
    await _releaseGuardIfEmpty();
  });

  /// Explicit whole-chat checkpoint cleanup, not chat-message deletion.
  /// A trashed chat is eligible; authorization and runtime gates still apply.
  Future<void> purgeAll({
    required bool deletionConfirmed,
    required bool runtimeTeardownConfirmed,
  }) => _exclusive(() async {
    _requirePurgeApproval(deletionConfirmed, runtimeTeardownConfirmed);
    for (final task in await _list()) {
      await _purgeTask(task.taskId);
    }
    await _releaseGuardIfEmpty();
  });

  Future<void> _releaseGuardIfEmpty() async {
    if ((await _list()).isNotEmpty) return;
    // The signed empty catalog proves all managed entries finished deletion.
    // Release the guard before removing this content-free metadata record;
    // an interruption here can leave only an empty catalog, never task data.
    await _access.setDataPending(false);
    await _cleanupJournal.removeEmptyManagedCatalog(
      ownerId: _owner, sessionId: _scope);
  }

  void _requirePurgeApproval(bool confirmed, bool stopped) {
    if (!confirmed || !stopped) {
      throw StateError('Checkpoint deletion or runtime teardown not confirmed');
    }
  }

  Future<void> _purgeTask(String taskId) async {
    await _cleanupJournal.markManagedTaskDeleting(
      ownerId: _owner, sessionId: _scope, taskId: taskId);
    await _cleanupJournal.remove(
      ownerId: _owner, sessionId: _scope, taskId: taskId);
    await _cleanupEvidence.purgeManagedReceipts(
      ownerId: _owner, sessionId: _scope, taskId: taskId);
    await _cleanupPlans.purgeManagedPlan(
      ownerId: _owner, sessionId: _scope, taskId: taskId);
    await _cleanupJournal.finishManagedDeletion(
      ownerId: _owner, sessionId: _scope, taskId: taskId);
  }
}
