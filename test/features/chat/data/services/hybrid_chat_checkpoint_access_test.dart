import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_disclosure_consent.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_local_identity.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_progress_checkpoint_journal.dart';
import 'package:ai_orchestrator/features/chat/data/services/chat_session_store.dart';
import 'package:ai_orchestrator/features/chat/data/services/hybrid_chat_checkpoint_access.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_immutable_step_plan_store.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/features/chat/data/services/hybrid_chat_checkpoint_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final class _ProtectedStorage implements HybridCloudConsentStorage {
  final values = <String, String>{};
  bool rejectPlanWrite = false;
  bool rejectProgressWrite = false;
  bool dropReceiptDelete = false;
  bool rejectCatalogWrite = false;
  bool rejectNonemptyCatalogWrite = false;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    if ((rejectPlanWrite && key.startsWith('aivexus.hybrid.plan.h49b.')) ||
        (rejectProgressWrite && key.startsWith('aivexus.hybrid.progress.v1.')) ||
        (rejectCatalogWrite && key.startsWith('aivexus.hybrid.catalog.h59.')) ||
        (rejectNonemptyCatalogWrite && key.startsWith('aivexus.hybrid.catalog.h59.') &&
            value.contains('creating'))) {
      throw StateError('simulated protected write failure');
    }
    values[key] = value;
  }
  @override
  Future<void> delete(String key) async {
    if (dropReceiptDelete && key.startsWith('aivexus.hybrid.semantic.h49a.') &&
        key != 'aivexus.hybrid.semantic.h49a.mac') return;
    values.remove(key);
  }
}

final class _CheckpointInference extends Mock implements InferenceService {
  final requests = <InferenceRequest>[];

  @override
  TokenStream stream(InferenceRequest request) async* {
    requests.add(request);
    yield InferenceResponse.token(text: 'verified', model: 'local-model');
    yield InferenceResponse.finalChunk(
      text: 'verified', tokensGenerated: 1, model: 'local-model');
  }
}

void main() {
  late Database db;
  late ChatSessionStore sessions;
  late _ProtectedStorage storage;
  late HybridCloudLocalIdentity identity;
  late HybridCloudLocalSession principal;
  late _CheckpointInference inference;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('CREATE TABLE user_preferences (pref_key TEXT PRIMARY KEY, pref_value TEXT NOT NULL)');
    await db.execute('CREATE TABLE chat_sessions (id TEXT PRIMARY KEY, created_at INTEGER NOT NULL, pinned INTEGER NOT NULL DEFAULT 0)');
    await db.execute('CREATE TABLE chat_history (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL, timestamp INTEGER NOT NULL)');
    await db.execute('CREATE TABLE document_chunks (id TEXT PRIMARY KEY, document_id TEXT NOT NULL)');
    sessions = ChatSessionStore.forTesting(db);
    storage = _ProtectedStorage();
    identity = HybridCloudLocalIdentity(storage: storage);
    principal = await identity.openSession();
    inference = _CheckpointInference();
    await sessions.createSession('default');
    await sessions.createSession('other');
    await sessions.selectSession('other');
  });
  tearDown(() async => db.close());

  Future<HybridChatCheckpointAccess> bind(String chat, {bool create = false}) =>
      HybridChatCheckpointAccess.bind(
        sessions: sessions, identity: identity, principal: principal,
        chatSessionId: chat, createScopeForReviewedPlan: create,
      );

  HybridProgressCheckpointJournal journal(HybridChatCheckpointAccess access) =>
      HybridProgressCheckpointJournal(storage: storage,
        authorizeOwnerSession: access.authorizeOwnerSession);

  test('H57 read-only binding never creates a chat or scope', () async {
    await expectLater(bind('default'), throwsStateError);
    await expectLater(bind('missing', create: true), throwsStateError);
    expect(await sessions.readHybridCheckpointScope('default'), isNull);
    expect(await db.query('chat_sessions'), hasLength(2));
    expect((await db.query('user_preferences')).single['pref_value'], 'other');
  });

  test('H57 same installation and real chat scope survive recreation', () async {
    final first = await bind('default', create: true);
    final j = journal(first);
    await j.begin(ownerId: first.ownerId, sessionId: first.scopeId,
      taskId: 'task-1', totalSteps: 2);
    await j.completeStep(ownerId: first.ownerId, sessionId: first.scopeId,
      taskId: 'task-1', expectedRevision: 0,
      executor: HybridCheckpointExecutor.cloud);
    identity.endSession();
    identity = HybridCloudLocalIdentity(storage: storage);
    principal = await identity.openSession();
    sessions = ChatSessionStore.forTesting(db);
    final reopened = await bind('default');
    expect(reopened.ownerId, first.ownerId);
    expect(reopened.scopeId, first.scopeId);
    expect(reopened.chatSessionId, 'default');
    expect(await first.authorizeOwnerSession(first.ownerId, first.scopeId),
      isFalse);
    final progress = await journal(reopened).load(
      ownerId: reopened.ownerId, sessionId: reopened.scopeId, taskId: 'task-1');
    expect(progress?.completedSteps, 1);
    expect(progress?.status, HybridCheckpointStatus.paused);
    final other = await bind('other', create: true);
    expect(other.scopeId, isNot(first.scopeId));
    await expectLater(journal(other).load(ownerId: first.ownerId,
      sessionId: first.scopeId, taskId: 'task-1'), throwsStateError);
  });

  test('H57 trash revokes access, explicit restore preserves same incarnation',
      () async {
    final access = await bind('default', create: true);
    await sessions.moveToTrash('default');
    expect(await access.authorizeOwnerSession(access.ownerId, access.scopeId),
      isFalse);
    await expectLater(bind('default', create: true), throwsStateError);
    await sessions.restoreFromTrash('default');
    expect((await bind('default')).scopeId, access.scopeId);
    expect(await access.authorizeOwnerSession(access.ownerId, access.scopeId),
      isTrue);
  });

  test('H57 permanent deletion and recreation cannot reuse old scope',
      () async {
    final old = await bind('default', create: true);
    await journal(old).begin(ownerId: old.ownerId, sessionId: old.scopeId,
      taskId: 'task-1', totalSteps: 2);
    await sessions.moveToTrash('default');
    await sessions.permanentlyDeleteTrashedSession('default');
    await sessions.createSession('default');
    await expectLater(bind('default'), throwsStateError);
    final fresh = await bind('default', create: true);
    expect(fresh.scopeId, isNot(old.scopeId));
    expect(await old.authorizeOwnerSession(old.ownerId, old.scopeId), isFalse);
    expect(await journal(fresh).load(ownerId: fresh.ownerId,
      sessionId: fresh.scopeId, taskId: 'task-1'), isNull);
  });

  test('H57 full history wipe invalidates only chat checkpoint bindings', () async {
    final old = await bind('default', create: true);
    await bind('other', create: true);
    await db.insert('user_preferences',
      {'pref_key': 'user.theme', 'pref_value': 'dark'});
    await DatabaseHelper.forTesting(db).deleteAllChatMessages();
    final prefs = await db.query('user_preferences');
    expect(prefs.single['pref_key'], 'user.theme');
    await sessions.createSession('default');
    final fresh = await bind('default', create: true);
    expect(fresh.scopeId, isNot(old.scopeId));
    expect(await old.authorizeOwnerSession(old.ownerId, old.scopeId), isFalse);
  });

  test('H57 revoked identity and corrupt scope cannot be silently repaired',
      () async {
    final access = await bind('default', create: true);
    identity.endSession();
    expect(await access.authorizeOwnerSession(access.ownerId, access.scopeId),
      isFalse);
    await expectLater(bind('other', create: true), throwsStateError);
    expect(await sessions.readHybridCheckpointScope('other'), isNull);
    principal = await identity.openSession();
    await db.update('user_preferences', {'pref_value': 'corrupt'},
      where: 'pref_key = ?',
      whereArgs: ['assistant.chat.hybrid.checkpoint.scope.default']);
    await expectLater(bind('default'), throwsStateError);
    await expectLater(bind('default', create: true), throwsStateError);
    final rows = await db.query('user_preferences', where: 'pref_key = ?',
      whereArgs: ['assistant.chat.hybrid.checkpoint.scope.default']);
    expect(rows.single['pref_value'], 'corrupt');
  });
  Future<HybridChatCheckpointService> service(String chat,
      {bool create = false, bool cleanup = false}) =>
      HybridChatCheckpointService.open(
        sessions: sessions, identity: identity, principal: principal,
        storage: storage, inference: inference, chatSessionId: chat,
        createScopeForReviewedPlan: create, cleanupOnly: cleanup);

  final plan = HybridImmutableStepPlan(['first instruction', 'second instruction']);

  Future<String> register(HybridChatCheckpointService service) =>
      service.registerReviewedPlan(plan: plan, reviewConfirmed: true);

  Future<void> purgeAll(HybridChatCheckpointService service) =>
      service.purgeAll(deletionConfirmed: true, runtimeTeardownConfirmed: true);

  Future<HybridProgressCheckpoint> continueStep(
      HybridChatCheckpointService service, String task) =>
      service.continueOneLocal(taskId: task, validateResult: (_) async => true);

  bool isTaskPayload(String key) =>
      key.startsWith('aivexus.hybrid.progress.v1.') ||
      key.startsWith('aivexus.hybrid.catalog.h59.') ||
      (key.startsWith('aivexus.hybrid.plan.h49b.') &&
          key != 'aivexus.hybrid.plan.h49b.mac') ||
      (key.startsWith('aivexus.hybrid.semantic.h49a.') &&
          key != 'aivexus.hybrid.semantic.h49a.mac');

  test('H59 explicit registration and continuation reuse real Chat inference',
      () async {
    final current = await service('default', create: true);
    await expectLater(current.registerReviewedPlan(
      plan: plan, reviewConfirmed: false), throwsStateError);
    expect(await current.listTasks(), isEmpty);
    final task = await register(current);
    expect((await current.listTasks()).single.state, HybridManagedTaskState.ready);
    expect(inference.requests, isEmpty);
    expect((await current.inspect(task)).nextInstruction, 'first instruction');
    final first = await continueStep(current, task);
    expect(first.completedSteps, 1);
    expect(first.sessionId, isNot('default'));
    expect(inference.requests.single.sessionId, 'default');
    expect(inference.requests.single.taskId, task);
    expect(inference.requests.single.routeDirective, InferenceRouteDirective.localOnly);
    expect(inference.requests.single.isOffline, isTrue);
    expect(inference.requests.single.allowWebSearchTool, isFalse);
    expect(inference.requests.single.allowCloudProviderFailover, isFalse);
    identity.endSession();
    identity = HybridCloudLocalIdentity(storage: storage);
    principal = await identity.openSession();
    sessions = ChatSessionStore.forTesting(db);
    final reopened = await service('default');
    expect((await reopened.listTasks()).single.taskId, task);
    expect((await reopened.inspect(task)).verifiedResults, ['verified']);
    expect((await continueStep(reopened, task)).completedSteps, 2);
    expect(inference.requests, hasLength(2));
    expect((await db.query('user_preferences', where: 'pref_key = ?',
      whereArgs: ['assistant.chat.active_session'])).single['pref_value'], 'other');
  });

  test('H59 partial registration is visible and cannot start inference',
      () async {
    final current = await service('default', create: true);
    storage.rejectPlanWrite = true;
    await expectLater(register(current), throwsStateError);
    storage.rejectPlanWrite = false;
    final reopened = await service('default');
    final pending = (await reopened.listTasks()).single;
    expect(pending.state, HybridManagedTaskState.creating);
    await expectLater(continueStep(reopened, pending.taskId), throwsStateError);
    expect(inference.requests, isEmpty);
    await expectLater(DatabaseHelper.forTesting(db).deleteAllChatMessages(),
      throwsStateError);
    await purgeAll(reopened);
    expect(await reopened.listTasks(), isEmpty);
    expect(storage.values.keys.where(isTaskPayload), isEmpty);
    await DatabaseHelper.forTesting(db).deleteAllChatMessages();
    expect(await db.query('chat_sessions'), isEmpty);
  });

  test('H59 catalog failure before payload creation leaves recoverable guard',
      () async {
    final current = await service('default', create: true);
    storage.rejectNonemptyCatalogWrite = true;
    await expectLater(register(current), throwsStateError);
    storage.rejectNonemptyCatalogWrite = false;
    expect(await current.listTasks(), isEmpty);
    expect(storage.values.keys.where(isTaskPayload).single,
      startsWith('aivexus.hybrid.catalog.h59.'));
    await expectLater(DatabaseHelper.forTesting(db).deleteAllChatMessages(),
      throwsStateError);
    await purgeAll(await service('default'));
    await DatabaseHelper.forTesting(db).deleteAllChatMessages();
    expect(await db.query('chat_sessions'), isEmpty);
  });

  test('H59 initial empty catalog failure never creates a chat deletion guard',
      () async {
    final current = await service('default', create: true);
    storage.rejectCatalogWrite = true;
    await expectLater(register(current), throwsStateError);
    storage.rejectCatalogWrite = false;
    expect(storage.values.keys.where(isTaskPayload), isEmpty);
    await DatabaseHelper.forTesting(db).deleteAllChatMessages();
    expect(await db.query('chat_sessions'), isEmpty);
  });

  test('H59 missing required catalog never permits cleanup or silent recreation',
      () async {
    final current = await service('default', create: true);
    final task = await register(current);
    await continueStep(current, task);
    final key = storage.values.keys.singleWhere(
      (key) => key.startsWith('aivexus.hybrid.catalog.h59.'));
    final saved = storage.values.remove(key)!;
    final reopened = await service('default');
    await expectLater(reopened.listTasks(), throwsStateError);
    await expectLater(register(reopened), throwsStateError);
    await expectLater(purgeAll(reopened), throwsStateError);
    await expectLater(DatabaseHelper.forTesting(db).deleteAllChatMessages(),
      throwsStateError);
    expect(inference.requests, hasLength(1));
    expect(storage.values.containsKey(key), isFalse);
    storage.values[key] = saved;
    await purgeAll(reopened);
    expect(storage.values.keys.where(isTaskPayload), isEmpty);
    await DatabaseHelper.forTesting(db).deleteAllChatMessages();
  });

  test('H59 trashed chat cleanup deletes orphan receipts and permits purge',
      () async {
    final current = await service('default', create: true);
    final task = await register(current);
    await continueStep(current, task);
    await expectLater(current.continueOneLocal(taskId: task, validateResult: (_) async {
      storage.rejectProgressWrite = true;
      return true;
    }), throwsStateError);
    storage.rejectProgressWrite = false;
    expect((await current.inspect(task)).completedSteps, 1);
    expect((await current.inspect(task)).localAttemptId, isNotNull);
    await sessions.moveToTrash('default');
    await expectLater(service('default'), throwsStateError);
    await expectLater(sessions.permanentlyDeleteTrashedSession('default'),
      throwsStateError);
    final cleanup = await service('default', cleanup: true);
    await expectLater(continueStep(cleanup, task), throwsStateError);
    await expectLater(cleanup.purgeAll(
      deletionConfirmed: true, runtimeTeardownConfirmed: false), throwsStateError);
    await purgeAll(cleanup);
    expect(storage.values.keys.where(isTaskPayload), isEmpty);
    await sessions.permanentlyDeleteTrashedSession('default');
    expect((await sessions.listSessions()).single.id, 'other');
    expect(inference.requests, hasLength(2));
  });

  test('H59 interrupted deletion is retriable and cannot expose partial task',
      () async {
    final current = await service('default', create: true);
    final task = await register(current);
    await continueStep(current, task);
    storage.dropReceiptDelete = true;
    await expectLater(purgeAll(current), throwsStateError);
    final reopened = await service('default');
    expect((await reopened.listTasks()).single.state, HybridManagedTaskState.deleting);
    await expectLater(reopened.inspect(task), throwsStateError);
    await expectLater(continueStep(reopened, task), throwsStateError);
    await expectLater(DatabaseHelper.forTesting(db).deleteAllChatMessages(),
      throwsStateError);
    storage.dropReceiptDelete = false;
    await purgeAll(reopened);
    expect(storage.values.keys.where(isTaskPayload), isEmpty);
    expect(inference.requests, hasLength(1));
  });

  test('H59 generic preference reset and direct chat clear cannot orphan tasks',
      () async {
    final current = await service('default', create: true);
    final task = await register(current);
    await continueStep(current, task);
    final helper = DatabaseHelper.forTesting(db);
    await expectLater(helper.deleteChatSession('default'), throwsStateError);
    await expectLater(helper.deletePreferencesWithPrefix('assistant.chat.'),
      throwsStateError);
    await expectLater(helper.setPreference(
      'assistant.chat.hybrid.checkpoint.pending.default', 'forged'),
      throwsArgumentError);
    await helper.setPreference('user.theme', 'dark');
    expect(await helper.deletePreferencesWithPrefix('user.theme'), 1);
    expect(await helper.deleteChatSession('other'), 0);
    expect((await current.inspect(task)).verifiedResults, ['verified']);
    await purgeAll(current);
    expect(await helper.deleteChatSession('default'), 0);
    expect(storage.values.keys.where(isTaskPayload), isEmpty);
  });

  test('H59 deleting one task preserves another task and unrelated chat',
      () async {
    final a = await service('default', create: true);
    final b = await service('other', create: true);
    final first = await register(a);
    final second = await register(a);
    final other = await register(b);
    await continueStep(a, first);
    await continueStep(a, second);
    await continueStep(b, other);
    await expectLater(b.purgeTask(taskId: first, deletionConfirmed: true,
      runtimeTeardownConfirmed: true), throwsStateError);
    await a.purgeTask(taskId: first, deletionConfirmed: true,
      runtimeTeardownConfirmed: true);
    expect((await a.listTasks()).single.taskId, second);
    expect((await a.inspect(second)).verifiedResults, ['verified']);
    expect((await b.inspect(other)).verifiedResults, ['verified']);
    await purgeAll(a);
    expect((await b.listTasks()).single.taskId, other);
    await expectLater(DatabaseHelper.forTesting(db).deleteAllChatMessages(),
      throwsStateError);
    await purgeAll(b);
    expect(storage.values.keys.where(isTaskPayload), isEmpty);
  });

}
