import 'cancellation_token.dart';
import 'hybrid_progress_checkpoint_journal.dart';
import 'hybrid_protected_resume_adapter.dart';
import 'hybrid_semantic_step_evidence_store.dart';

/// A local model's explicit, completed and externally validated output.
/// A partial stream or hidden reasoning cannot be submitted as evidence.
typedef HybridLocalStepExecutor = Future<HybridVerifiedStepResult> Function(
  String instruction,
  List<String> verifiedPreviousResults,
);

/// H50: manual, opt-in LOCAL continuation of exactly one verified step.
/// This class never accesses a remote provider or initiates Web searches.
/// The caller must supply an already-configured LOCAL-only executor.
final class HybridLocalStepCoordinator {
  const HybridLocalStepCoordinator({
    required HybridProtectedResumeAdapter resume,
    required HybridProgressCheckpointJournal journal,
    required HybridSemanticStepEvidenceStore evidence,
  }) : _resume = resume, _journal = journal, _evidence = evidence;

  final HybridProtectedResumeAdapter _resume;
  final HybridProgressCheckpointJournal _journal;
  final HybridSemanticStepEvidenceStore _evidence;

  // In-isolate lease: prevent two coordinators from dispatching the same step.
  // The protected journal revision is still the persistent concurrency guard.
  static final _activeScopes = <(String, String, String)>{};

  static void _requireActive(CancellationToken? token) {
    if (token?.isCancelled ?? false) {
      throw StateError('LOCAL checkpoint continuation cancelled');
    }
  }

  /// Does not auto-resume on app start or network recovery.
  /// Only a direct caller can launch a stage, with an explicit LOCAL executor.
  Future<HybridProgressCheckpoint> executeOneLocal({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required HybridLocalStepExecutor executeLocal,
    required Future<bool> Function(HybridVerifiedStepResult result)
        validateResult,
    CancellationToken? cancellationToken,
  }) => _withScope(ownerId, sessionId, taskId, () async {
    _requireActive(cancellationToken);
    return _executeScoped(
      ownerId: ownerId, sessionId: sessionId, taskId: taskId,
      executeLocal: executeLocal, validateResult: validateResult,
      cancellationToken: cancellationToken,
    );
  });

  /// Explicit recovery action; never dispatches inference. Only the exact
  /// authenticated, already-verified receipt may advance the revision.
  Future<HybridProgressCheckpoint> reconcileStoredReceipt({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required int expectedRevision,
    CancellationToken? cancellationToken,
  }) => _withScope(ownerId, sessionId, taskId, () async {
    _requireActive(cancellationToken);
    final preview = await _resume.inspect(
      ownerId: ownerId, sessionId: sessionId, taskId: taskId);
    if (preview.isComplete || preview.revision != expectedRevision) {
      throw StateError('Stale HYBRID recovery decision');
    }
    return _evidence.reconcileStoredReceipt(
      ownerId: ownerId, sessionId: sessionId, taskId: taskId,
      expectedRevision: expectedRevision, cancellationToken: cancellationToken);
  });

  /// Deliberate user-reviewed retry after uncertain dispatch. Caller must
  /// confirm old execution has ended (including native teardown). Never
  /// deletes a receipt, changes completed steps, or launches a new request.
  Future<HybridProgressCheckpoint> authorizeRetryAfterReview({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required int expectedRevision,
    required String expectedAttemptId,
    required bool runtimeTeardownConfirmed,
  }) => _withScope(ownerId, sessionId, taskId, () async {
    if (!runtimeTeardownConfirmed) {
      throw StateError('Prior LOCAL runtime teardown not confirmed');
    }
    final preview = await _resume.inspect(
      ownerId: ownerId, sessionId: sessionId, taskId: taskId);
    if (preview.isComplete || preview.revision != expectedRevision) {
      throw StateError('Stale HYBRID retry decision');
    }
    return _evidence.clearLocalAttempt(
      ownerId: ownerId, sessionId: sessionId, taskId: taskId,
      expectedRevision: expectedRevision, expectedAttemptId: expectedAttemptId);
  });

  Future<T> _withScope<T>(
    String ownerId, String sessionId, String taskId,
    Future<T> Function() operation,
  ) async {
    final scope = (ownerId, sessionId, taskId);
    if (!_activeScopes.add(scope)) {
      throw StateError('HYBRID checkpoint continuation already active');
    }
    try {
      return await operation();
    } finally {
      _activeScopes.remove(scope);
    }
  }

  Future<HybridProgressCheckpoint> _executeScoped({
    required String ownerId,
    required String sessionId,
    required String taskId,
    required HybridLocalStepExecutor executeLocal,
    required Future<bool> Function(HybridVerifiedStepResult result) validateResult,
    required CancellationToken? cancellationToken,
  }) async {
    final preview = await _resume.inspect(
      ownerId: ownerId,
      sessionId: sessionId,
      taskId: taskId,
    );
    _requireActive(cancellationToken);
    final instruction = preview.nextInstruction;
    if (preview.isComplete || instruction == null) {
      throw StateError('No unfinished HYBRID step');
    }

    final reserved = await _evidence.reserveLocalAttempt(
      ownerId: ownerId, sessionId: sessionId, taskId: taskId,
      expectedRevision: preview.revision, cancellationToken: cancellationToken);
    final attemptId = reserved.localAttemptId!;
    // Before dispatch or after a returned (terminal) result, we can discard
    // an uncommitted attempt. A thrown executor may hide incomplete native
    // teardown; a failed commit may have written a receipt. Preserve intent.
    var canClear = true;
    try {
      // Reservation itself awaited protected storage. Recheck live owner
      // authorization and exact intent immediately before model dispatch.
      final confirmed = await _journal.load(
        ownerId: ownerId, sessionId: sessionId, taskId: taskId);
      _requireActive(cancellationToken);
      if (confirmed == null || confirmed.revision != preview.revision ||
          confirmed.localAttemptId != attemptId) {
        throw StateError('LOCAL checkpoint reservation no longer authorized');
      }
      canClear = false;
      final candidate = await executeLocal(
        instruction,
        List<String>.unmodifiable(preview.verifiedResults),
      );
      canClear = true;
      _requireActive(cancellationToken);
      if (candidate.output.trim().isEmpty ||
          candidate.provenance.trim().isEmpty ||
          !await validateResult(candidate)) {
        throw StateError('LOCAL result not verified');
      }

      _requireActive(cancellationToken);
      final current = await _journal.load(
        ownerId: ownerId, sessionId: sessionId, taskId: taskId,
      );
      _requireActive(cancellationToken);
      if (current == null || current.revision != preview.revision ||
          current.completedSteps != preview.completedSteps ||
          current.localAttemptId != attemptId) {
        throw StateError('HYBRID progress changed during LOCAL inference');
      }
      canClear = false;
      return await _evidence.completeVerifiedStep(
        ownerId: ownerId,
        sessionId: sessionId,
        taskId: taskId,
        expectedRevision: preview.revision,
        expectedAttemptId: attemptId,
        executor: HybridCheckpointExecutor.local,
        result: candidate,
        cancellationToken: cancellationToken,
      );
    } catch (_) {
      if (canClear) {
        try {
          await _evidence.clearLocalAttempt(
            ownerId: ownerId, sessionId: sessionId, taskId: taskId,
            expectedRevision: preview.revision, expectedAttemptId: attemptId);
        } catch (_) {
          // A revoked scope, changed revision or failed storage clear leaves
          // the durable intent intact. Never mask the original failure.
        }
      }
      rethrow;
    }
  }
}
