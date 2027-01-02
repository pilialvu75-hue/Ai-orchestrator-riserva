import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/core/memory/assistant_durable_memory.dart';
import 'package:ai_orchestrator/core/memory/assistant_durable_memory_store.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

/// A new conversation never deletes the history of earlier conversations.
class ChatSessionInfo {
  const ChatSessionInfo({
    required this.id,
    required this.title,
    required this.lastActivity,
    required this.pinned,
  });
  final String id;
  final String title;
  final int lastActivity;
  final bool pinned;
}

class ChatSessionStore {
  ChatSessionStore({required DatabaseHelper databaseHelper})
      : _databaseHelper = databaseHelper,
        _testDatabase = null;

  /// Unit tests inject an in-memory database; never use real user data.
  ChatSessionStore.forTesting(Database database)
      : _databaseHelper = null,
        _testDatabase = database;

  static const String defaultSessionId = 'default';
  static const String activeSessionPreference = 'assistant.chat.active_session';
  static const String _titlePreferencePrefix = 'assistant.chat.title.';
  static const String _trashPreferencePrefix = 'assistant.chat.trash.';
  static const String _checkpointScopePrefix = 'assistant.chat.hybrid.checkpoint.scope.';
  static const String _checkpointPendingPrefix = 'assistant.chat.hybrid.checkpoint.pending.';
  static final _checkpointNonceFormat = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
  final DatabaseHelper? _databaseHelper;
  final Database? _testDatabase;

  Future<Database> get _database async =>
      _testDatabase ?? await _databaseHelper!.database;

  Future<String?> _getActivePreference() async {
    final db = await _database;
    final rows = await db.query(
      AppConstants.tableUserPreferences,
      where: '${AppConstants.colPrefKey} = ?',
      whereArgs: const <String>[activeSessionPreference],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first[AppConstants.colPrefValue] as String?;
  }

  Future<String> restoreActiveSession() async {
    final saved = await _getActivePreference();
    final sessions = await listSessions();
    if (saved != null && sessions.any((item) => item.id == saved)) {
      return saved;
    }
    if (sessions.isEmpty) {
      // The default conversation may still exist in the reversible trash.
      // Never resurrect it by silently reusing its identifier.
      final defaultTrashed = (await listSessions(inTrash: true))
          .any((item) => item.id == defaultSessionId);
      final newId = defaultTrashed ? const Uuid().v4() : defaultSessionId;
      await createSession(newId);
      await selectSession(newId);
      return newId;
    }
    final restored = sessions.first.id;
    await selectSession(restored);
    return restored;
  }

  Future<void> createSession(String sessionId) async {
    final id = sessionId.trim();
    if (id.isEmpty) throw ArgumentError('Session id must not be empty');
    final db = await _database;
    await db.insert(
      AppConstants.tableChatSessions,
      <String, Object>{
        'id': id,
        'created_at': DateTime.now().millisecondsSinceEpoch,
        'pinned': 0,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> selectSession(String sessionId) async {
    final db = await _database;
    await db.insert(
      AppConstants.tableUserPreferences,
      <String, Object>{
        AppConstants.colPrefKey: activeSessionPreference,
        AppConstants.colPrefValue: sessionId,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> setPinned(String sessionId, bool pinned) async {
    final db = await _database;
    await db.update(
      AppConstants.tableChatSessions,
      <String, Object>{'pinned': pinned ? 1 : 0},
      where: 'id = ?',
      whereArgs: <Object>[sessionId],
    );
  }

  /// Read the existing checkpoint incarnation of a live conversation.
  /// Never creates a chat, activates it, or repairs a missing/damaged marker.
  Future<String?> readHybridCheckpointScope(String sessionId,
      {bool includeTrashForCleanup = false}) async {
    if (!_validCheckpointChatId(sessionId)) return null;
    final db = await _database;
    final rows = await _checkpointScopeRows(db, sessionId,
      includeTrashForCleanup: includeTrashForCleanup);
    if (rows.isEmpty) return null;
    final marker = rows.single['scope_value'];
    return marker is String && _checkpointNonceFormat.hasMatch(marker)
        ? marker : null;
  }

  /// Explicit checkpoint registration boundary. Ordinary Chat never calls
  /// this. A fresh opaque incarnation prevents reuse of an old checkpoint
  /// when a deleted chat ID (e.g. "default") is created again.
  Future<String> ensureHybridCheckpointScope(String sessionId) async {
    if (!_validCheckpointChatId(sessionId)) {
      throw ArgumentError('Invalid checkpoint chat ID');
    }
    final db = await _database;
    return db.transaction<String>((txn) async {
      final rows = await _checkpointScopeRows(txn, sessionId);
      if (rows.isEmpty) throw StateError('Checkpoint chat is unavailable');
      final marker = rows.single['scope_value'];
      if (marker != null) {
        if (marker is! String || !_checkpointNonceFormat.hasMatch(marker)) {
          throw StateError('Invalid existing checkpoint chat scope');
        }
        return marker;
      }
      final nonce = const Uuid().v4();
      await txn.insert(
        AppConstants.tableUserPreferences,
        <String, Object>{
          AppConstants.colPrefKey: '$_checkpointScopePrefix$sessionId',
          AppConstants.colPrefValue: nonce,
        },
        conflictAlgorithm: ConflictAlgorithm.abort,
      );
      final confirmed = await _checkpointScopeRows(txn, sessionId);
      if (confirmed.length != 1 || confirmed.single['scope_value'] != nonce) {
        throw StateError('Checkpoint chat scope readback failed');
      }
      return nonce;
    });
  }

  /// Read the exact cleanup guard without mutating the chat. The guard
  /// requires a catalog to exist; missing/corrupt storage must fail closed.
  Future<bool> hasHybridCheckpointDataPending({
    required String sessionId,
    required String expectedScope,
  }) async {
    if (!_validCheckpointChatId(sessionId) ||
        !_checkpointNonceFormat.hasMatch(expectedScope)) {
      throw ArgumentError('Invalid checkpoint chat binding');
    }
    final db = await _database;
    return db.transaction<bool>((txn) async {
      final rows = await _checkpointScopeRows(txn, sessionId,
        includeTrashForCleanup: true);
      if (rows.length != 1 || rows.single['scope_value'] != expectedScope) {
        throw StateError('Checkpoint chat binding changed');
      }
      final flags = await txn.query(AppConstants.tableUserPreferences,
        columns: <String>[AppConstants.colPrefValue],
        where: '${AppConstants.colPrefKey} = ?',
        whereArgs: ['$_checkpointPendingPrefix$sessionId'], limit: 1);
      if (flags.isEmpty) return false;
      if (flags.single[AppConstants.colPrefValue] != expectedScope) {
        throw StateError('Invalid checkpoint cleanup marker');
      }
      return true;
    });
  }

  /// Preserve the chat incarnation until all managed protected data has
  /// actually been purged. Only explicit lifecycle operations set this flag.
  /// A trashed conversation can be cleaned up, never registered anew.
  Future<void> setHybridCheckpointDataPending({
    required String sessionId,
    required String expectedScope,
    required bool pending,
  }) async {
    if (!_validCheckpointChatId(sessionId) ||
        !_checkpointNonceFormat.hasMatch(expectedScope)) {
      throw ArgumentError('Invalid checkpoint chat binding');
    }
    final db = await _database;
    await db.transaction((txn) async {
      final rows = await _checkpointScopeRows(txn, sessionId,
        includeTrashForCleanup: !pending);
      if (rows.length != 1 || rows.single['scope_value'] != expectedScope) {
        throw StateError('Checkpoint chat binding changed');
      }
      final key = '$_checkpointPendingPrefix$sessionId';
      final flags = await txn.query(AppConstants.tableUserPreferences,
        columns: <String>[AppConstants.colPrefValue],
        where: '${AppConstants.colPrefKey} = ?', whereArgs: [key], limit: 1);
      if (flags.isNotEmpty &&
          flags.single[AppConstants.colPrefValue] != expectedScope) {
        throw StateError('Invalid checkpoint cleanup marker');
      }
      if (pending && flags.isEmpty) {
        await txn.insert(AppConstants.tableUserPreferences,
          <String, Object>{
            AppConstants.colPrefKey: key,
            AppConstants.colPrefValue: expectedScope,
          }, conflictAlgorithm: ConflictAlgorithm.abort);
      } else if (!pending && flags.isNotEmpty) {
        await txn.delete(AppConstants.tableUserPreferences,
          where: '${AppConstants.colPrefKey} = ?', whereArgs: [key]);
      }
    });
  }

  bool _validCheckpointChatId(String id) =>
      id.isNotEmpty && id == id.trim() && id.length <= 128;

  // One bounded indexed lookup, no chat content, no session creation.
  Future<List<Map<String, Object?>>> _checkpointScopeRows(
      DatabaseExecutor db, String sessionId,
      {bool includeTrashForCleanup = false}) => db.rawQuery('''
    SELECT p.${AppConstants.colPrefValue} AS scope_value
    FROM ${AppConstants.tableChatSessions} AS s
    LEFT JOIN ${AppConstants.tableUserPreferences} AS p
      ON p.${AppConstants.colPrefKey} = ?
    WHERE s.id = ?
      AND (? = 1 OR NOT EXISTS (
        SELECT 1 FROM ${AppConstants.tableUserPreferences} AS t
        WHERE t.${AppConstants.colPrefKey} = ?
      ))
    LIMIT 1
  ''', <Object>[
    '$_checkpointScopePrefix$sessionId', sessionId,
    includeTrashForCleanup ? 1 : 0, '$_trashPreferencePrefix$sessionId',
  ]);

  /// Persist a user-provided title without changing the original message.
  /// Existing SQLite databases already contain user_preferences: no migration.
  Future<void> renameSession(String sessionId, String title) async {
    final normalized = title.trim();
    if (normalized.isEmpty || normalized.length > 80) {
      throw ArgumentError('Chat title must contain 1 to 80 characters');
    }
    final db = await _database;
    await db.transaction((txn) async {
      final existing = await txn.query(
        AppConstants.tableChatSessions,
        columns: const <String>['id'],
        where: 'id = ?',
        whereArgs: <String>[sessionId],
        limit: 1,
      );
      if (existing.isEmpty) throw StateError('Chat session not found');
      await txn.insert(
        AppConstants.tableUserPreferences,
        <String, Object>{
          AppConstants.colPrefKey: '$_titlePreferencePrefix$sessionId',
          AppConstants.colPrefValue: normalized,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  /// A reversible, per-session trash marker. Messages, titles, attachments
  /// and semantic indexes are never removed by this operation.
  Future<void> moveToTrash(String sessionId) async {
    final db = await _database;
    await db.transaction((txn) async {
      final session = await txn.query(
        AppConstants.tableChatSessions,
        columns: const <String>['id'],
        where: 'id = ?',
        whereArgs: <String>[sessionId],
        limit: 1,
      );
      if (session.isEmpty) throw StateError('Chat session not found');
      await txn.insert(
        AppConstants.tableUserPreferences,
        <String, Object>{
          AppConstants.colPrefKey: '$_trashPreferencePrefix$sessionId',
          AppConstants.colPrefValue:
              DateTime.now().millisecondsSinceEpoch.toString(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  Future<void> restoreFromTrash(String sessionId) async {
    final db = await _database;
    await db.delete(
      AppConstants.tableUserPreferences,
      where: '${AppConstants.colPrefKey} = ?',
      whereArgs: <String>['$_trashPreferencePrefix$sessionId'],
    );
  }

  /// Irreversibly purge *only* a chat that was previously moved to trash.
  ///
  /// This is a storage primitive, not a UI action: the caller must obtain
  /// explicit confirmation and quiesce in-flight memory capture/indexing
  /// before invoking it. No application path invokes it automatically.
  ///
  /// A USER-scoped confirmed memory is independent of the originating chat
  /// and must survive. Conversation-scoped durable memory, chat vectors,
  /// messages, title and trash marker are erased in one SQLite transaction.
  Future<int> permanentlyDeleteTrashedSession(String sessionId) async {
    final id = sessionId.trim();
    if (id.isEmpty) throw ArgumentError('Session id must not be empty');

    final db = await _database;
    return db.transaction<int>((txn) async {
      final exists = await txn.query(
        AppConstants.tableChatSessions,
        columns: const <String>['id'],
        where: 'id = ?',
        whereArgs: <String>[id],
        limit: 1,
      );
      if (exists.isEmpty) throw StateError('Chat session not found');

      final trashKey = '$_trashPreferencePrefix$id';
      final trashed = await txn.query(
        AppConstants.tableUserPreferences,
        columns: <String>[AppConstants.colPrefKey],
        where: '${AppConstants.colPrefKey} = ?',
        whereArgs: <String>[trashKey],
        limit: 1,
      );
      if (trashed.isEmpty) {
        throw StateError('Move the chat to trash before permanent deletion');
      }

      final pendingCheckpoints = await txn.query(
        AppConstants.tableUserPreferences,
        columns: <String>[AppConstants.colPrefKey],
        where: '${AppConstants.colPrefKey} = ?',
        whereArgs: <String>['$_checkpointPendingPrefix$id'],
        limit: 1,
      );
      if (pendingCheckpoints.isNotEmpty) {
        throw StateError('Purge managed HYBRID checkpoints before deleting chat');
      }

      await txn.delete(
        AppConstants.tableDocumentChunks,
        where: '${AppConstants.colDocumentId} = ?',
        whereArgs: <String>['chat_memory:$id'],
      );
      final messagesRemoved = await txn.delete(
        AppConstants.tableChatHistory,
        where: '${AppConstants.colSessionId} = ?',
        whereArgs: <String>[id],
      );

      // Only this conversation's private durable-memory scope is removed.
      // Keep the USER scope, all other conversations and project memories.
      final privateMemoryKey =
          '${AssistantDurableMemoryStore.storagePrefix}'
          '${AssistantMemoryScope.conversation.name}:${Uri.encodeComponent(id)}';
      await txn.delete(
        AppConstants.tableUserPreferences,
        where: '${AppConstants.colPrefKey} IN (?, ?, ?, ?)',
        whereArgs: <String>[
          '$_titlePreferencePrefix$id',
          trashKey,
          privateMemoryKey,
          '$_checkpointScopePrefix$id',
        ],
      );
      await txn.delete(
        AppConstants.tableUserPreferences,
        where: '${AppConstants.colPrefKey} = ? AND '
            '${AppConstants.colPrefValue} = ?',
        whereArgs: <String>[activeSessionPreference, id],
      );
      await txn.delete(
        AppConstants.tableChatSessions,
        where: 'id = ?',
        whereArgs: <String>[id],
      );
      return messagesRemoved;
    });
  }

  /// Pinned sessions first, then most recent. User titles override titles
  /// derived from the first message; the original message is never edited.
  Future<List<ChatSessionInfo>> listSessions({bool inTrash = false}) async {
    final db = await _database;
    final rows = await db.rawQuery('''
      SELECT s.id, s.pinned,
             (SELECT t.${AppConstants.colPrefValue}
              FROM ${AppConstants.tableUserPreferences} AS t
              WHERE t.${AppConstants.colPrefKey} = '$_trashPreferencePrefix' || s.id
              LIMIT 1) AS trash_marker,
             (SELECT p.${AppConstants.colPrefValue}
              FROM ${AppConstants.tableUserPreferences} AS p
              WHERE p.${AppConstants.colPrefKey} = '$_titlePreferencePrefix' || s.id
              LIMIT 1) AS custom_title,
             COALESCE(
               (SELECT MAX(m.${AppConstants.colTimestamp})
                FROM ${AppConstants.tableChatHistory} AS m
                WHERE m.${AppConstants.colSessionId} = s.id),
               s.created_at
             ) AS last_activity,
             (SELECT m.${AppConstants.colContent}
              FROM ${AppConstants.tableChatHistory} AS m
              WHERE m.${AppConstants.colSessionId} = s.id
                AND m.${AppConstants.colRole} = 'user'
              ORDER BY m.${AppConstants.colTimestamp} ASC,
                       m.${AppConstants.colId} ASC
              LIMIT 1) AS first_prompt
      FROM ${AppConstants.tableChatSessions} AS s
      ORDER BY s.pinned DESC, last_activity DESC, s.id DESC
    ''');

    return rows.where((row) =>
        inTrash ? row['trash_marker'] != null : row['trash_marker'] == null
    ).map((row) {
      final firstPrompt = (row['first_prompt'] as String? ?? '')
          .trim()
          .replaceAll(RegExp(r'\s+'), ' ');
      final fallbackTitle = firstPrompt.isEmpty
          ? 'Nuova chat'
          : firstPrompt.length <= 65
              ? firstPrompt
              : '${firstPrompt.substring(0, 62)}...';
      final customTitle = (row['custom_title'] as String? ?? '').trim();
      final title = customTitle.isEmpty ? fallbackTitle : customTitle;
      return ChatSessionInfo(
        id: row['id'] as String,
        title: title,
        lastActivity: row['last_activity'] as int,
        pinned: row['pinned'] == 1,
      );
    }).toList(growable: false);
  }
}
