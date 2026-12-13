import 'dart:convert';

import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_disclosure_consent.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_progress_checkpoint_journal.dart';
import 'package:flutter_test/flutter_test.dart';

final class _CheckpointProtectedBackend implements HybridCloudConsentStorage {
  final Map<String, String> entries = <String, String>{};
  bool rejectWrites = false;
  bool dropKeyWrite = false;
  bool dropProgressWrite = false;
  bool dropDelete = false;

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String value) async {
    if (rejectWrites) {
      throw StateError('OS-secure storage unavailable');
    }
    if (dropKeyWrite && key == 'aivexus.hybrid.progress.hmac.v1') return;
    if (dropProgressWrite && key.startsWith('aivexus.hybrid.progress.v1.')) return;
    entries[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (!dropDelete) entries.remove(key);
  }
}

void main() {
  late _CheckpointProtectedBackend backend;
  var authorized = true;
  DateTime clock = DateTime.utc(2026, 11, 6, 12);

  HybridProgressCheckpointJournal journal() => HybridProgressCheckpointJournal(
        storage: backend,
        now: () => clock,
        authorizeOwnerSession: (owner, session) async =>
            authorized && owner == 'owner1' && session == 'chat1',
      );

  setUp(() {
    backend = _CheckpointProtectedBackend();
    authorized = true;
    clock = DateTime.utc(2026, 11, 6, 12);
  });

  test('H48 local -> Cloud -> local progress survives app restart, '
      'but never resumes automatically', () async {
    final first = journal();
    final started = await first.begin(
      ownerId: 'owner1',
      sessionId: 'chat1',
      taskId: 'task1',
      totalSteps: 3,
    );
    expect(started.completedSteps, 0);
    expect(started.revision, 0);
    expect(started.status, HybridCheckpointStatus.paused);
    expect(started.canContinue, isTrue);

    final local = await first.completeStep(
      ownerId: 'owner1',
      sessionId: 'chat1',
      taskId: 'task1',
      expectedRevision: 0,
      executor: HybridCheckpointExecutor.local,
    );
    expect(local.completedSteps, 1);
    expect(local.lastExecutor, HybridCheckpointExecutor.local);

    clock = clock.add(const Duration(hours: 1));
    // A newly constructed journal represents a restarted application.
    // Reading it must not trigger any LOCAL or CLOUD inference.
    final reopened = journal();
    final checkpoint = await reopened.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    );
    expect(checkpoint, isNotNull);
    expect(checkpoint!.completedSteps, 1);
    expect(checkpoint.revision, 1);
    expect(checkpoint.status, HybridCheckpointStatus.paused);
    expect(checkpoint.updatedAt, local.updatedAt);

    final remote = await reopened.completeStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: 1,
      executor: HybridCheckpointExecutor.cloud,
    );
    expect(remote.completedSteps, 2);
    expect(remote.lastExecutor, HybridCheckpointExecutor.cloud);
    expect(remote.status, HybridCheckpointStatus.paused);

    final finalRecord = await reopened.completeStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: 2,
      executor: HybridCheckpointExecutor.local,
    );
    expect(finalRecord.completedSteps, 3);
    expect(finalRecord.status, HybridCheckpointStatus.completed);
    expect(finalRecord.canContinue, isFalse);
    await expectLater(
      reopened.completeStep(
        ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
        expectedRevision: 3, executor: HybridCheckpointExecutor.cloud,
      ),
      throwsStateError,
    );
    // Only HMAC and metadata are stored; no prompt, output or credential.
    final stored = backend.entries.values.join(' ');
    expect(stored, isNot(contains('LOCAL PRIVATE MEMORY')));
    expect(stored, isNot(contains('synthetic-api-key')));
    expect(stored, isNot(contains('Cloud restored')));
    expect(stored, isNot(contains('userPrompt')));
    expect(stored, isNot(contains('outboundText')));
    expect(stored, isNot(contains('accountId')));
  });

  test('H48 cross-session access is denied; opaque ID keys are isolated',
      () async {
    final store = journal();
    await store.begin(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', totalSteps: 4,
    );
    expect(await store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'other-task',
    ), isNull);
    authorized = false;
    await expectLater(store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    ), throwsStateError);
    await expectLater(store.remove(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    ), throwsStateError);
    await expectLater(store.load(
      ownerId: 'owner1', sessionId: 'other-chat', taskId: 'task1',
    ), throwsStateError);
    expect(backend.entries.length, 2);
  });

  test('H48 forged progress / removed integrity key always fails closed',
      () async {
    final store = journal();
    await store.begin(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', totalSteps: 5,
    );
    final recordKey = backend.entries.keys.singleWhere(
      (key) => key.startsWith('aivexus.hybrid.progress.v1.'),
    );
    final envelope = jsonDecode(backend.entries[recordKey]!)
        as Map<String, dynamic>;
    final payload = jsonDecode(envelope['payload'] as String)
        as Map<String, dynamic>;
    payload['completed'] = 5;
    envelope['payload'] = jsonEncode(payload);
    // Attack/corruption does not have the protected HMAC key.
    backend.entries[recordKey] = jsonEncode(envelope);
    expect(await store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    ), isNull);
    await expectLater(store.completeStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: 0, executor: HybridCheckpointExecutor.local,
    ), throwsStateError);
    await expectLater(store.begin(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', totalSteps: 5,
    ), throwsStateError);
    backend.entries.remove('aivexus.hybrid.progress.hmac.v1');
    expect(await store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    ), isNull);
  });

  test('H48 duplicate concurrent step cannot overcount or skip revision',
      () async {
    final store = journal();
    await store.begin(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', totalSteps: 3,
    );
    final calls = await Future.wait(
      <Future<HybridProgressCheckpoint?>>[
        store.completeStep(
          ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
          expectedRevision: 0, executor: HybridCheckpointExecutor.local,
        ).then<HybridProgressCheckpoint?>((entry) => entry)
            .catchError((Object _) => null),
        store.completeStep(
          ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
          expectedRevision: 0, executor: HybridCheckpointExecutor.cloud,
        ).then<HybridProgressCheckpoint?>((entry) => entry)
            .catchError((Object _) => null),
      ],
    );
    expect(calls.whereType<HybridProgressCheckpoint>(), hasLength(1));
    final result = await store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    );
    expect(result!.completedSteps, 1);
    expect(result.revision, 1);
    await expectLater(store.completeStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: 0, executor: HybridCheckpointExecutor.local,
    ), throwsStateError);
  });

  test('H48 OS-protected storage failure cannot fabricate a checkpoint',
      () async {
    final store = journal();
    backend.rejectWrites = true;
    await expectLater(store.begin(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', totalSteps: 2,
    ), throwsStateError);
    expect(backend.entries, isEmpty);
    backend.rejectWrites = false;
    expect(await store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
    ), isNull);
  });

  test('H56 silent key write failure cannot create a usable checkpoint', () async {
    final store = journal();
    backend.dropKeyWrite = true;
    await expectLater(store.begin(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1', totalSteps: 2,
    ), throwsStateError);
    expect(backend.entries, isEmpty);
    backend.dropKeyWrite = false;
    expect((await store.begin(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1', totalSteps: 2,
    )).completedSteps, 0);
  });

  test('H56 silent progress write failure cannot acknowledge start or advance',
      () async {
    final store = journal();
    backend.dropProgressWrite = true;
    await expectLater(store.begin(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1', totalSteps: 2,
    ), throwsStateError);
    expect(await store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1'), isNull);
    backend.dropProgressWrite = false;
    await store.begin(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1', totalSteps: 2);
    backend.dropProgressWrite = true;
    await expectLater(store.completeStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: 0, executor: HybridCheckpointExecutor.local,
    ), throwsStateError);
    expect((await journal().load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1'))!.revision, 0);
    backend.dropProgressWrite = false;
    expect((await store.completeStep(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1',
      expectedRevision: 0, executor: HybridCheckpointExecutor.local,
    )).revision, 1);
  });

  test('H56 silent deletion failure is not acknowledged', () async {
    final store = journal();
    await store.begin(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1', totalSteps: 2);
    backend.dropDelete = true;
    await expectLater(store.remove(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1'), throwsStateError);
    expect(await store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1'), isNotNull);
    backend.dropDelete = false;
    await store.remove(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1');
    expect(await store.load(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'task1'), isNull);
  });

  test('H59 catalog records pending registration and fenced deletion', () async {
    final store = journal();
    Future<List<HybridManagedCheckpointTask>> list() => journal().listManagedTasks(
      ownerId: 'owner1', sessionId: 'chat1');
    await store.registerManagedTask(ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'managed', totalSteps: 2);
    expect((await list()).single.state, HybridManagedTaskState.creating);
    await expectLater(store.markManagedTaskReady(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'managed'), throwsStateError);
    await store.begin(ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'managed', totalSteps: 2);
    await store.markManagedTaskReady(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'managed');
    expect((await list()).single.state, HybridManagedTaskState.ready);
    await store.markManagedTaskDeleting(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'managed');
    await expectLater(store.requireManagedDeletion(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'managed'), throwsStateError);
    await store.remove(ownerId: 'owner1', sessionId: 'chat1', taskId: 'managed');
    expect((await store.requireManagedDeletion(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'managed')).totalSteps, 2);
    await store.finishManagedDeletion(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'managed');
    expect(await list(), isEmpty);
  });

  test('H59 damaged or unauthorized catalog fails closed', () async {
    final store = journal();
    await store.registerManagedTask(ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'managed', totalSteps: 2);
    final key = backend.entries.keys.singleWhere(
      (key) => key.startsWith('aivexus.hybrid.catalog.h59.'));
    final saved = backend.entries[key]!;
    backend.entries[key] = 'damaged';
    await expectLater(store.listManagedTasks(
      ownerId: 'owner1', sessionId: 'chat1'), throwsStateError);
    await expectLater(store.registerManagedTask(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'other', totalSteps: 1),
      throwsStateError);
    expect(backend.entries[key], 'damaged');
    backend.entries[key] = saved;
    authorized = false;
    await expectLater(store.listManagedTasks(
      ownerId: 'owner1', sessionId: 'chat1'), throwsStateError);
    await expectLater(store.markManagedTaskDeleting(
      ownerId: 'owner1', sessionId: 'chat1', taskId: 'managed'), throwsStateError);
  });

  test('H48 rejects non-opaque ids and impossible step counts', () async {
    final store = journal();
    await expectLater(store.begin(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'Full private prompt must never be used as an ID',
      totalSteps: 2,
    ), throwsArgumentError);
    await expectLater(store.begin(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', totalSteps: 0,
    ), throwsArgumentError);
    await expectLater(store.begin(
      ownerId: 'owner1', sessionId: 'chat1',
      taskId: 'task1', totalSteps: 1001,
    ), throwsArgumentError);
    expect(backend.entries, isEmpty);
  });
}
