import 'dart:async';

import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_disclosure_consent.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_immutable_step_plan_store.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_local_step_coordinator.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_progress_checkpoint_journal.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_protected_resume_adapter.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_semantic_step_evidence_store.dart';
import 'package:flutter_test/flutter_test.dart';

final class _Store implements HybridCloudConsentStorage {
  final values = <String, String>{};
  bool rejectProgressWrites = false;
  bool dropProgressWrites = false;
  void Function()? afterProgressWrite;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    if (key.startsWith('aivexus.hybrid.progress.v1.')) {
      if (rejectProgressWrites) throw StateError('simulated interrupted commit');
      if (dropProgressWrites) return;
    }
    values[key] = value;
    if (key.startsWith('aivexus.hybrid.progress.v1.')) afterProgressWrite?.call();
  }
  @override
  Future<void> delete(String key) async { values.remove(key); }
}

void main() {
  late _Store storage;
  late HybridProgressCheckpointJournal journal;
  late HybridSemanticStepEvidenceStore evidence;
  late HybridLocalStepCoordinator coordinator;
  var access = true;

  void reopen() {
    journal = HybridProgressCheckpointJournal(
      storage: storage,
      authorizeOwnerSession: (o, s) async =>
          access && o == 'owner1' && s == 'chat1',
    );
    final plans = HybridImmutableStepPlanStore(storage: storage, journal: journal);
    evidence = HybridSemanticStepEvidenceStore(storage: storage, journal: journal);
    coordinator = HybridLocalStepCoordinator(
      resume: HybridProtectedResumeAdapter(
        journal: journal, plans: plans, evidence: evidence),
      journal: journal, evidence: evidence,
    );
  }

  setUp(() async {
    access = true;
    storage = _Store();
    journal = HybridProgressCheckpointJournal(
      storage: storage,
      authorizeOwnerSession: (o, s) async =>
          access && o == 'owner1' && s == 'chat1',
    );
    final plans = HybridImmutableStepPlanStore(
      storage: storage, journal: journal);
    evidence = HybridSemanticStepEvidenceStore(
      storage: storage, journal: journal);
    await journal.begin(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      totalSteps: 2);
    await plans.save(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      plan: HybridImmutableStepPlan(['first local', 'second local']));
    coordinator = HybridLocalStepCoordinator(
      resume: HybridProtectedResumeAdapter(
        journal: journal, plans: plans, evidence: evidence),
      journal: journal,
      evidence: evidence,
    );
  });

  Future<HybridProgressCheckpoint> run(
    HybridLocalStepExecutor local, {
    Future<bool> Function(HybridVerifiedStepResult)? validate,
  }) => coordinator.executeOneLocal(
    ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    executeLocal: local,
    validateResult: validate ?? (result) async => true,
  );

  test('H50 manual LOCAL work advances exactly one step at a time', () async {
    var calls = 0;
    final first = await run((instruction, previous) async {
      calls++;
      expect(instruction, 'first local');
      expect(previous, isEmpty);
      return const HybridVerifiedStepResult(
        output: 'step-1 output', provenance: 'local-validated');
    });
    expect(first.completedSteps, 1);
    expect(first.lastExecutor, HybridCheckpointExecutor.local);
    final second = await run((instruction, previous) async {
      calls++;
      expect(instruction, 'second local');
      expect(previous, ['step-1 output']);
      return const HybridVerifiedStepResult(
        output: 'step-2 output', provenance: 'local-validated');
    });
    expect(second.status, HybridCheckpointStatus.completed);
    expect(calls, 2);
    await expectLater(
      run((_, __) async {
        calls++;
        return const HybridVerifiedStepResult(
          output: 'unexpected', provenance: 'local-validated');
      }),
      throwsStateError);
    expect(calls, 2);
  });

  test('H50 rejected result never advances progress', () async {
    await expectLater(run(
      (_, __) async => const HybridVerifiedStepResult(
        output: 'unverified local output', provenance: 'untrusted'),
      validate: (_) async => false,
    ), throwsStateError);
    expect((await journal.load(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1'))!.completedSteps, 0);
  });

  test('H58 unbound competing completion cannot replace reserved LOCAL result',
      () async {
    final finished = await run((_, __) async {
      await expectLater(evidence.completeVerifiedStep(
        ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
        expectedRevision: 0, executor: HybridCheckpointExecutor.local,
        result: const HybridVerifiedStepResult(
          output: 'other candidate', provenance: 'local-validated')),
        throwsStateError);
      await expectLater(journal.completeStep(
        ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
        expectedRevision: 0, executor: HybridCheckpointExecutor.cloud),
        throwsStateError);
      return const HybridVerifiedStepResult(
        output: 'reserved result', provenance: 'local-validated');
    });
    expect(finished.completedSteps, 1);
    expect(finished.localAttemptId, isNull);
    final result = await evidence.loadCompletedStep(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', step: 1);
    expect(result?.output, 'reserved result');
  });

  test('H50 owner revoked while LOCAL runs prevents committing output',
      () async {
    await expectLater(run((_, __) async {
      access = false;
      return const HybridVerifiedStepResult(
        output: 'result after revocation', provenance: 'local-validated');
    }), throwsStateError);
    access = true;
    expect((await journal.load(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1'))!.completedSteps, 0);
    expect(await evidence.loadCompletedStep(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', step: 1), isNull);
  });

  test('H55 simultaneous LOCAL attempts dispatch and commit only one first step',
      () async {
    final started = Completer<void>();
    final release = Completer<void>();
    var starts = 0;
    Future<HybridVerifiedStepResult> attempted(
        String instruction, List<String> previous) async {
      expect(instruction, 'first local');
      expect(previous, isEmpty);
      starts++;
      if (!started.isCompleted) started.complete();
      await release.future;
      return const HybridVerifiedStepResult(
        output: 'candidate-1', provenance: 'local-validated');
    }

    final first = run(attempted);
    try {
      await started.future;
      await expectLater(run(attempted), throwsStateError);
      expect(starts, 1);
      expect((await journal.load(
        ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1'))!
          .completedSteps, 0);
    } finally {
      release.complete();
    }
    expect((await first).completedSteps, 1);
    final progress = await journal.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1');
    expect(progress!.completedSteps, 1);
    final result = await evidence.loadCompletedStep(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', step: 1);
    expect(result?.output, 'candidate-1');
    expect(starts, 1);
  });

  Future<HybridProgressCheckpoint> load() async => (await journal.load(
    ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1'))!;

  Future<HybridProgressCheckpoint> reconcile({int revision = 0}) =>
    coordinator.reconcileStoredReceipt(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: revision);

  Future<HybridProgressCheckpoint> reviewedRetry(String attempt,
      {bool stopped = true}) => coordinator.authorizeRetryAfterReview(
    ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    expectedRevision: 0, expectedAttemptId: attempt,
    runtimeTeardownConfirmed: stopped);

  const verified = HybridVerifiedStepResult(
    output: 'confirmed result', provenance: 'local-validated');

  test('H58 failed durable reservation prevents even one runtime dispatch',
      () async {
    storage.dropProgressWrites = true;
    var dispatched = false;
    await expectLater(run((_, __) async {
      dispatched = true;
      return verified;
    }), throwsStateError);
    expect(dispatched, isFalse);
    expect((await load()).localAttemptId, isNull);
    storage.dropProgressWrites = false;
    expect((await run((_, __) async => verified)).completedSteps, 1);
  });

  test('H58 authorization revoked during reservation prevents runtime dispatch',
      () async {
    storage.afterProgressWrite = () => access = false;
    var dispatched = false;
    await expectLater(run((_, __) async {
      dispatched = true;
      return verified;
    }), throwsStateError);
    expect(dispatched, isFalse);
    storage.afterProgressWrite = null;
    access = true;
    final pending = await load();
    expect(pending.localAttemptId, isNotNull);
    expect(pending.completedSteps, 0);
    // Revocation blocked the cleanup too; an explicit reviewed retry is
    // required, so a failed authorization never silently removes the fence.
    await reviewedRetry(pending.localAttemptId!);
    expect((await run((_, __) async => verified)).completedSteps, 1);
  });

  test('H58 uncertain LOCAL dispatch survives recreation and blocks replay',
      () async {
    String? attempt;
    var calls = 0;
    await expectLater(run((_, __) async {
      calls++;
      final pending = await load();
      attempt = pending.localAttemptId;
      expect(attempt, isNotNull);
      expect(pending.completedSteps, 0);
      throw StateError('runtime interrupted with unknown teardown');
    }), throwsStateError);
    reopen();
    expect((await load()).localAttemptId, attempt);
    await expectLater(run((_, __) async {
      calls++;
      return verified;
    }), throwsStateError);
    expect(calls, 1);
    await expectLater(reconcile(), throwsStateError);
    await expectLater(reviewedRetry(attempt!, stopped: false), throwsStateError);
    final cleared = await reviewedRetry(attempt!);
    expect(cleared.localAttemptId, isNull);
    expect(cleared.revision, 0);
    // A delayed acknowledgement of the old attempt cannot clear the new one.
    await expectLater(run((_, __) async {
      calls++;
      throw StateError('second uncertain runtime exit');
    }), throwsStateError);
    final second = (await load()).localAttemptId!;
    expect(second, isNot(attempt));
    await expectLater(reviewedRetry(attempt!), throwsStateError);
    expect((await load()).localAttemptId, second);
    await reviewedRetry(second);
    expect((await run((_, __) async {
      calls++;
      return verified;
    })).completedSteps, 1);
    expect(calls, 3);
  });

  test('H58 verified orphan LOCAL receipt reconciles without re-inference',
      () async {
    var calls = 0;
    await expectLater(run((_, __) async {
      calls++;
      return verified;
    }, validate: (_) async {
      // Reservation already persisted, fail only the final journal write.
      storage.rejectProgressWrites = true;
      return true;
    }), throwsStateError);
    storage.rejectProgressWrites = false;
    reopen();
    final pending = await load();
    expect(pending.revision, 0);
    expect(pending.localAttemptId, isNotNull);
    expect(await evidence.loadCompletedStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1', step: 1), isNull);
    await expectLater(run((_, __) async {
      calls++;
      return verified;
    }), throwsStateError);
    await expectLater(reviewedRetry(pending.localAttemptId!), throwsStateError);
    final recovered = await reconcile();
    expect(recovered.completedSteps, 1);
    expect(recovered.localAttemptId, isNull);
    expect(recovered.lastExecutor, HybridCheckpointExecutor.local);
    expect(calls, 1);
    expect((await evidence.loadCompletedStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1', step: 1))?.output,
      verified.output);
    await expectLater(reconcile(), throwsStateError);
    expect((await run((instruction, previous) async {
      expect(instruction, 'second local');
      expect(previous, [verified.output]);
      calls++;
      return verified;
    })).completedSteps, 2);
    expect(calls, 2);
  });

  test('H58 legacy Cloud receipt recovery does not launch a LOCAL model',
      () async {
    storage.rejectProgressWrites = true;
    await expectLater(evidence.completeVerifiedStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: 0, executor: HybridCheckpointExecutor.cloud,
      result: verified), throwsStateError);
    storage.rejectProgressWrites = false;
    reopen();
    expect((await load()).localAttemptId, isNull);
    var dispatched = false;
    await expectLater(run((_, __) async {
      dispatched = true;
      return verified;
    }), throwsStateError);
    expect(dispatched, isFalse);
    final recovered = await reconcile();
    expect(recovered.lastExecutor, HybridCheckpointExecutor.cloud);
    expect(recovered.completedSteps, 1);
  });

  test('H58 receipt from an older attempt cannot advance a newer attempt',
      () async {
    await expectLater(run((_, __) async => verified, validate: (_) async {
      storage.rejectProgressWrites = true;
      return true;
    }), throwsStateError);
    storage.rejectProgressWrites = false;
    final oldAttempt = (await load()).localAttemptId!;
    final receiptKey = storage.values.keys.singleWhere((key) =>
      key.startsWith('aivexus.hybrid.semantic.h49a.') &&
      key != 'aivexus.hybrid.semantic.h49a.mac');
    // Simulate an interrupted storage restore that temporarily lost the
    // old receipt and later restores it while a different attempt exists.
    final oldReceipt = storage.values.remove(receiptKey)!;
    await reviewedRetry(oldAttempt);
    await expectLater(run((_, __) async {
      storage.values[receiptKey] = oldReceipt;
      throw StateError('new execution interrupted');
    }), throwsStateError);
    reopen();
    final pending = await load();
    expect(pending.localAttemptId, isNotNull);
    expect(pending.localAttemptId, isNot(oldAttempt));
    await expectLater(reconcile(), throwsStateError);
    await expectLater(reviewedRetry(pending.localAttemptId!), throwsStateError);
    expect((await load()).completedSteps, 0);
    expect(storage.values[receiptKey], oldReceipt);
  });

  test('H58 damaged orphan receipt cannot be replayed or reconciled', () async {
    storage.rejectProgressWrites = true;
    await expectLater(evidence.completeVerifiedStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: 0, executor: HybridCheckpointExecutor.cloud,
      result: verified), throwsStateError);
    storage.rejectProgressWrites = false;
    final receiptKey = storage.values.keys.singleWhere((key) =>
      key.startsWith('aivexus.hybrid.semantic.h49a.') &&
      key != 'aivexus.hybrid.semantic.h49a.mac');
    storage.values[receiptKey] = 'damaged';
    reopen();
    var dispatched = false;
    await expectLater(run((_, __) async {
      dispatched = true;
      return verified;
    }), throwsStateError);
    await expectLater(reconcile(), throwsStateError);
    expect(dispatched, isFalse);
    expect((await load()).completedSteps, 0);
    expect(storage.values[receiptKey], 'damaged');
  });

  test('H50 owner revocation blocks even the LOCAL execution', () async {
    access = false;
    var invoked = false;
    await expectLater(run((_, __) async {
      invoked = true;
      return const HybridVerifiedStepResult(
        output: 'no', provenance: 'local');
    }), throwsStateError);
    expect(invoked, isFalse);
  });
}
