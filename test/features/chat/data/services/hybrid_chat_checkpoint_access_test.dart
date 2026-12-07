import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_disclosure_consent.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_local_identity.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_progress_checkpoint_journal.dart';
import 'package:ai_orchestrator/features/chat/data/services/chat_session_store.dart';
import 'package:ai_orchestrator/features/chat/data/services/hybrid_chat_checkpoint_access.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final class _ProtectedStorage implements HybridCloudConsentStorage {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async { values[key] = value; }
  @override
  Future<void> delete(String key) async { values.remove(key); }
}

void main() {
  late Database db;
  late ChatSessionStore sessions;
  late _ProtectedStorage storage;
  late HybridCloudLocalIdentity identity;
  late HybridCloudLocalSession principal;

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
}
