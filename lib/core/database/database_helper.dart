import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/search/semantic_top_k.dart';

class DatabaseHelper {
  DatabaseHelper._internal();

  /// Injects an isolated SQLite database for integration tests, preventing
  /// memory/RAG tests from reading or deleting a user's actual app database.
  @visibleForTesting
  DatabaseHelper.forTesting(Database database) : _database = database;

  static final DatabaseHelper instance = DatabaseHelper._internal();
  Database? _database;

  Future<Database> get database async {
    _database ??= await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {
    _configurePlatformFactory();
    final String basePath;
    if (!kIsWeb && Platform.isWindows) {
      // sqflite_common_ffi may resolve getDatabasesPath() relative to the
      // process working directory on desktop. Installed builds run from
      // Program Files, which is not writable by a standard user.
      //
      // Resolve a per-user path directly from the Windows environment instead
      // of path_provider so database access also works in pure Dart tests and
      // during early startup before Flutter platform channels are available.
      final environment = Platform.environment;
      final userDataRoot =
          environment['LOCALAPPDATA'] ??
          environment['APPDATA'] ??
          (environment['USERPROFILE'] == null
              ? null
              : join(environment['USERPROFILE']!, 'AppData', 'Local'));
      if (userDataRoot == null || userDataRoot.trim().isEmpty) {
        throw FileSystemException(
          'Unable to resolve a writable Windows user data directory.',
        );
      }
      basePath = join(userDataRoot, 'AI Orchestrator', 'database');
    } else if (!kIsWeb && Platform.isLinux) {
      final environment = Platform.environment;
      final xdgDataHome = environment['XDG_DATA_HOME'];
      final home = environment['HOME'];
      if (xdgDataHome != null && xdgDataHome.trim().isNotEmpty) {
        basePath = join(xdgDataHome, 'ai_orchestrator', 'database');
      } else if (home != null && home.trim().isNotEmpty) {
        basePath = join(home, '.local', 'share', 'ai_orchestrator', 'database');
      } else {
        basePath = await getDatabasesPath();
      }
    } else if (!kIsWeb && Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      basePath = home != null && home.trim().isNotEmpty
          ? join(home, 'Library', 'Application Support', 'AI Orchestrator', 'database')
          : await getDatabasesPath();
    } else {
      basePath = await getDatabasesPath();
    }

    if (!kIsWeb) {
      final databaseDirectory = Directory(basePath);
      if (!await databaseDirectory.exists()) {
        await databaseDirectory.create(recursive: true);
      }
    }

    final dbPath = join(basePath, AppConstants.databaseName);
    return openDatabase(
      dbPath,
      version: AppConstants.databaseVersion,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  void _configurePlatformFactory() {
    if (!kIsWeb &&
        (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE ${AppConstants.tableProjectMemory} (
        ${AppConstants.colId}              TEXT    PRIMARY KEY,
        ${AppConstants.colMasterGoal}      TEXT    NOT NULL DEFAULT '',
        ${AppConstants.colCurrentContext}  TEXT    NOT NULL DEFAULT '',
        ${AppConstants.colLastCodeSnippet} TEXT    NOT NULL DEFAULT '',
        ${AppConstants.colTimestamp}       INTEGER NOT NULL
      )
    ''');
    await _createChatHistoryTable(db);
    await _createChatSessionsTable(db);
    await _createUserPreferencesTable(db);
    await _createDocumentChunksTable(db);
    await _createSyncChangesTable(db);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _createChatHistoryTable(db);
      await _createUserPreferencesTable(db);
    }
    if (oldVersion < 3) {
      final columns = await db.rawQuery(
        'PRAGMA table_info(${AppConstants.tableChatHistory})',
      );
      final hasAttachmentsColumn = columns.any(
        (column) => column['name'] == AppConstants.colAttachments,
      );
      if (!hasAttachmentsColumn) {
        await db.execute('''
          ALTER TABLE ${AppConstants.tableChatHistory}
          ADD COLUMN ${AppConstants.colAttachments} TEXT DEFAULT '[]'
        ''');
      }
    }
    if (oldVersion < 4) {
      await _createDocumentChunksTable(db);
    }
    if (oldVersion < 5) {
      await _createSyncChangesTable(db);
    }
    if (oldVersion < 6) {
      await _createChatSessionsTable(db);
    }
  }

  Future<void> _createChatHistoryTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ${AppConstants.tableChatHistory} (
        ${AppConstants.colId}        TEXT    PRIMARY KEY,
        ${AppConstants.colSessionId} TEXT    NOT NULL,
        ${AppConstants.colRole}      TEXT    NOT NULL,
        ${AppConstants.colContent}   TEXT    NOT NULL DEFAULT '',
        ${AppConstants.colTimestamp} INTEGER NOT NULL,
        ${AppConstants.colProvider}  TEXT,
        ${AppConstants.colAttachments} TEXT NOT NULL DEFAULT '[]'
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_chat_session
      ON ${AppConstants.tableChatHistory} (${AppConstants.colSessionId}, ${AppConstants.colTimestamp})
    ''');
  }

  Future<void> _createChatSessionsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ${AppConstants.tableChatSessions} (
        id TEXT PRIMARY KEY,
        created_at INTEGER NOT NULL,
        pinned INTEGER NOT NULL DEFAULT 0
      )
    ''');
    // Preserve every existing conversation when upgrading from the legacy
    // single-session UI. No chat message or semantic memory is modified.
    await db.execute('''
      INSERT OR IGNORE INTO ${AppConstants.tableChatSessions}
        (id, created_at, pinned)
      SELECT ${AppConstants.colSessionId},
             MIN(${AppConstants.colTimestamp}), 0
      FROM ${AppConstants.tableChatHistory}
      GROUP BY ${AppConstants.colSessionId}
    ''');
  }

  Future<void> _createUserPreferencesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ${AppConstants.tableUserPreferences} (
        ${AppConstants.colPrefKey}   TEXT PRIMARY KEY,
        ${AppConstants.colPrefValue} TEXT NOT NULL DEFAULT ''
      )
    ''');
  }

  Future<void> _createDocumentChunksTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ${AppConstants.tableDocumentChunks} (
        ${AppConstants.colId}           TEXT    PRIMARY KEY,
        ${AppConstants.colDocumentId}   TEXT    NOT NULL,
        ${AppConstants.colDocumentPath} TEXT    NOT NULL,
        ${AppConstants.colDocumentTitle} TEXT   NOT NULL DEFAULT '',
        ${AppConstants.colChunkIndex}   INTEGER NOT NULL,
        ${AppConstants.colChunkText}    TEXT    NOT NULL DEFAULT '',
        ${AppConstants.colVectorJson}   TEXT    NOT NULL DEFAULT '[]',
        ${AppConstants.colTimestamp}    INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_document_chunks_document
      ON ${AppConstants.tableDocumentChunks} (${AppConstants.colDocumentId}, ${AppConstants.colChunkIndex})
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_document_chunks_path
      ON ${AppConstants.tableDocumentChunks} (${AppConstants.colDocumentPath})
    ''');
  }

  Future<void> _createSyncChangesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ${AppConstants.tableSyncChanges} (
        ${AppConstants.colSyncId}         TEXT    PRIMARY KEY,
        ${AppConstants.colSyncCollection} TEXT    NOT NULL,
        ${AppConstants.colSyncKey}        TEXT    NOT NULL,
        ${AppConstants.colSyncValue}      TEXT    NOT NULL DEFAULT '',
        ${AppConstants.colSyncHlc}        TEXT    NOT NULL,
        ${AppConstants.colSyncNodeId}     TEXT    NOT NULL,
        ${AppConstants.colSyncApplied}    INTEGER NOT NULL DEFAULT 1,
        ${AppConstants.colTimestamp}      INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sync_changes_hlc
      ON ${AppConstants.tableSyncChanges} (${AppConstants.colSyncHlc})
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sync_changes_collection_key
      ON ${AppConstants.tableSyncChanges} (${AppConstants.colSyncCollection}, ${AppConstants.colSyncKey})
    ''');
  }

  // ── project_memory CRUD ─────────────────────────────────────────────────────

  Future<int> insertProjectMemory(Map<String, dynamic> row) async {
    final db = await database;
    return db.insert(
      AppConstants.tableProjectMemory,
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, dynamic>>> getAllProjectMemories() async {
    final db = await database;
    return db.query(
      AppConstants.tableProjectMemory,
      orderBy: '${AppConstants.colTimestamp} DESC',
    );
  }

  Future<Map<String, dynamic>?> getProjectMemoryById(String id) async {
    final db = await database;
    final results = await db.query(
      AppConstants.tableProjectMemory,
      where: '${AppConstants.colId} = ?',
      whereArgs: [id],
      limit: 1,
    );
    return results.isEmpty ? null : results.first;
  }

  Future<Map<String, dynamic>?> getLatestProjectMemory() async {
    final db = await database;
    final results = await db.query(
      AppConstants.tableProjectMemory,
      orderBy: '${AppConstants.colTimestamp} DESC',
      limit: 1,
    );
    return results.isEmpty ? null : results.first;
  }

  Future<int> updateProjectMemory(Map<String, dynamic> row) async {
    final db = await database;
    return db.update(
      AppConstants.tableProjectMemory,
      row,
      where: '${AppConstants.colId} = ?',
      whereArgs: [row[AppConstants.colId]],
    );
  }

  Future<int> deleteProjectMemory(String id) async {
    final db = await database;
    return db.delete(
      AppConstants.tableProjectMemory,
      where: '${AppConstants.colId} = ?',
      whereArgs: [id],
    );
  }

  Future<int> deleteAllProjectMemories() async {
    final db = await database;
    return db.delete(AppConstants.tableProjectMemory);
  }

  // ── chat_history CRUD ───────────────────────────────────────────────────────

  Future<void> insertChatMessage(Map<String, dynamic> row) async {
    final db = await database;
    await db.insert(
      AppConstants.tableChatHistory,
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, dynamic>>> getChatMessages(
    String sessionId, {
    int? limit,
  }) async {
    final db = await database;
    return db.query(
      AppConstants.tableChatHistory,
      where: '${AppConstants.colSessionId} = ?',
      whereArgs: [sessionId],
      orderBy: '${AppConstants.colTimestamp} ASC',
      limit: limit,
    );
  }

  Future<int> countChatMessages() async {
    final db = await database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as c FROM ${AppConstants.tableChatHistory}',
    );
    return (result.first['c'] as int?) ?? 0;
  }

  Future<int> deleteOldChatMessages(DateTime cutoff) async {
    final db = await database;
    return db.delete(
      AppConstants.tableChatHistory,
      where: '${AppConstants.colTimestamp} < ?',
      whereArgs: [cutoff.millisecondsSinceEpoch],
    );
  }

  /// Deletes all persisted Assistant chat messages.
  ///
  /// Semantic vectors are intentionally a separate category so Settings can
  /// report partial failures and let the user choose exactly what is erased.
  Future<int> deleteAllChatMessages() async {
    final db = await database;
    return db.transaction<int>((txn) async {
      // Preserve the only binding to protected task payloads until the
      // explicit cleanup operation confirms their deletion. Normal chats
      // never have this marker and retain their existing wipe behavior.
      final pendingCheckpoints = await txn.query(
        AppConstants.tableUserPreferences,
        columns: <String>[AppConstants.colPrefKey],
        where: '${AppConstants.colPrefKey} LIKE ?',
        whereArgs: const <String>['assistant.chat.hybrid.checkpoint.pending.%'],
        limit: 1,
      );
      if (pendingCheckpoints.isNotEmpty) {
        throw StateError('Purge managed HYBRID checkpoints before clearing chats');
      }
      final removed = await txn.delete(AppConstants.tableChatHistory);
      await txn.delete(AppConstants.tableChatSessions);
      await txn.delete(
        AppConstants.tableUserPreferences,
        where: '${AppConstants.colPrefKey} = ?',
        whereArgs: const <String>['assistant.chat.active_session'],
      );
      // User-supplied chat titles are part of deleted conversation history.
      // Leave unrelated user preferences and durable memories untouched.
      await txn.delete(
        AppConstants.tableUserPreferences,
        where: '${AppConstants.colPrefKey} LIKE ?',
        whereArgs: const <String>['assistant.chat.title.%'],
      );
      // Remove only orphan trash markers when the user explicitly wipes
      // the entire history, otherwise a newly-created default chat could
      // remain hidden after the reset. No effect on ordinary moves to trash.
      await txn.delete(
        AppConstants.tableUserPreferences,
        where: '${AppConstants.colPrefKey} LIKE ?',
        whereArgs: const <String>['assistant.chat.trash.%'],
      );
      // Invalidate only the deleted conversations' checkpoint bindings.
      // A new default chat must never inherit an old protected task scope.
      await txn.delete(
        AppConstants.tableUserPreferences,
        where: '${AppConstants.colPrefKey} LIKE ?',
        whereArgs: const <String>['assistant.chat.hybrid.checkpoint.scope.%'],
      );
      return removed;
    });
  }

  Future<int> deleteChatMessagesBeyondLimit(int maxRows) async {
    final db = await database;
    final count = await countChatMessages();
    if (count <= maxRows) return 0;

    final excess = count - maxRows;

    final result = await db.rawQuery(
      'SELECT ${AppConstants.colId} FROM ${AppConstants.tableChatHistory} '
      'ORDER BY ${AppConstants.colTimestamp} ASC LIMIT ?',
      [excess],
    );

    if (result.isEmpty) return 0;

    final ids = result
        .map((r) => r[AppConstants.colId] as String)
        .toList();

    final placeholders = List.filled(ids.length, '?').join(',');

    return db.delete(
      AppConstants.tableChatHistory,
      where: '${AppConstants.colId} IN ($placeholders)',
      whereArgs: ids,
    );
  }

  /// Removes a conversation branch starting at [messageId].
  ///
  /// The target message and every message after it in the same session
  /// are removed atomically from:
  ///
  /// 1. chat_history
  /// 2. document_chunks semantic memory
  ///
  /// Messages before [messageId] are preserved.
  ///
  /// The ordering used here is the same logical ordering used by the chat
  /// history: timestamp ASC, with message id as a deterministic tie-breaker.
  ///
  /// Returns the number of chat messages removed.
  Future<int> deleteChatMessagesFrom(
    String sessionId,
    String messageId,
  ) async {
    final db = await database;

    return db.transaction<int>((txn) async {
      final rows = await txn.query(
        AppConstants.tableChatHistory,
        columns: [
          AppConstants.colId,
          AppConstants.colTimestamp,
        ],
        where: '${AppConstants.colSessionId} = ?',
        whereArgs: [sessionId],
        orderBy:
            '${AppConstants.colTimestamp} ASC, ${AppConstants.colId} ASC',
      );

      if (rows.isEmpty) {
        return 0;
      }

      final targetIndex = rows.indexWhere(
        (row) => row[AppConstants.colId] == messageId,
      );

      if (targetIndex < 0) {
        return 0;
      }

      final idsToDelete = rows
          .skip(targetIndex)
          .map((row) => row[AppConstants.colId] as String)
          .toList(growable: false);

      if (idsToDelete.isEmpty) {
        return 0;
      }

      final placeholders = List.filled(idsToDelete.length, '?').join(',');

      // The semantic memory uses:
      //
      // documentId   = chat_memory:<sessionId>
      // documentPath = chat://<sessionId>/<messageId>
      //
      // Remove only the vectors belonging to the branch being edited.
      final workspaceId = 'chat_memory:$sessionId';

      final documentPaths = idsToDelete
          .map((id) => 'chat://$sessionId/$id')
          .toList(growable: false);

      final documentPathPlaceholders =
          List.filled(documentPaths.length, '?').join(',');

      await txn.delete(
        AppConstants.tableDocumentChunks,
        where:
            '${AppConstants.colDocumentId} = ? AND '
            '${AppConstants.colDocumentPath} IN ($documentPathPlaceholders)',
        whereArgs: [
          workspaceId,
          ...documentPaths,
        ],
      );

      final rowsDeleted = await txn.delete(
        AppConstants.tableChatHistory,
        where: '${AppConstants.colId} IN ($placeholders)',
        whereArgs: idsToDelete,
      );

      return rowsDeleted;
    });
  }

  Future<int> deleteChatSession(String sessionId) async {
    final db = await database;

    // Transazione atomica per eliminare sia i vettori matematici
    // sia la cronologia messaggi.
    return await db.transaction<int>((txn) async {
      final pendingCheckpoints = await txn.query(
        AppConstants.tableUserPreferences,
        columns: <String>[AppConstants.colPrefKey],
        where: '${AppConstants.colPrefKey} = ?',
        whereArgs: ['assistant.chat.hybrid.checkpoint.pending.$sessionId'],
        limit: 1,
      );
      if (pendingCheckpoints.isNotEmpty) {
        throw StateError('Purge managed HYBRID checkpoints before clearing chat');
      }
      // 1. Rimuove i vettori associati a questa sessione specifica
      //    da document_chunks.
      await txn.delete(
        AppConstants.tableDocumentChunks,
        where: '${AppConstants.colDocumentId} = ?',
        whereArgs: ['chat_memory:$sessionId'],
      );

      // 2. Rimuove la cronologia dei messaggi di testo.
      final rowsDeleted = await txn.delete(
        AppConstants.tableChatHistory,
        where: '${AppConstants.colSessionId} = ?',
        whereArgs: [sessionId],
      );

      return rowsDeleted;
    });
  }

  // ── document_chunks CRUD ─────────────────────────────────────────────────────

  Future<void> insertDocumentChunk(Map<String, dynamic> row) async {
    final db = await database;
    await db.insert(
      AppConstants.tableDocumentChunks,
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> clearDocumentChunksByDocumentId(String documentId) async {
    final db = await database;
    await db.delete(
      AppConstants.tableDocumentChunks,
      where: '${AppConstants.colDocumentId} = ?',
      whereArgs: [documentId],
    );
  }

  Future<void> clearDocumentChunksByPath(String documentPath) async {
    final db = await database;
    await db.delete(
      AppConstants.tableDocumentChunks,
      where: '${AppConstants.colDocumentPath} = ?',
      whereArgs: [documentPath],
    );
  }

  /// Deletes only semantic vectors derived from Assistant conversations.
  ///
  /// GLOB treats the underscore in chat_memory as a literal character.
  /// Document/project indexes use different ids and remain untouched.
  Future<int> deleteAllChatSemanticMemory() async {
    final db = await database;
    return db.delete(
      AppConstants.tableDocumentChunks,
      where: '${AppConstants.colDocumentId} GLOB ?',
      whereArgs: const <Object?>['chat_memory:*'],
    );
  }

  /// Deletes generated document and project RAG indexes without deleting
  /// source files or conversation embeddings. The latter have their own
  /// independently selectable reset category in Danger Zone.
  Future<int> deleteAllDocumentAndProjectRagIndexes() async {
    final db = await database;
    return db.delete(
      AppConstants.tableDocumentChunks,
      where: '${AppConstants.colDocumentId} NOT GLOB ?',
      whereArgs: const <Object?>['chat_memory:*'],
    );
  }

  Future<List<Map<String, dynamic>>> getAllDocumentChunks({
    int? limit,
  }) async {
    final db = await database;
    return db.query(
      AppConstants.tableDocumentChunks,
      orderBy: '${AppConstants.colTimestamp} DESC',
      limit: limit,
    );
  }

  Future<List<Map<String, dynamic>>> getDocumentChunksByDocumentId(
    String documentId, {
    int? limit,
  }) async {
    final normalized = documentId.trim();
    if (normalized.isEmpty) {
      return const <Map<String, dynamic>>[];
    }

    final db = await database;
    return db.query(
      AppConstants.tableDocumentChunks,
      where: '${AppConstants.colDocumentId} = ?',
      whereArgs: <Object?>[normalized],
      orderBy: '${AppConstants.colTimestamp} DESC',
      limit: limit,
    );
  }


  /// Exact vector ranking on a consistent SQLite snapshot. Load only IDs and
  /// encoded vectors for candidates; fetch text/path metadata for winners.
  /// The 4000-candidate cap and caller's existing scoring algorithm remain.
  Future<List<({Map<String, dynamic> row, double score})>> rankDocumentChunks({
    required double Function(String vectorJson) score,
    String? documentId,
    int topK = 6,
  }) async {
    if (topK <= 0) return const [];
    final db = await database;
    final scope = documentId?.trim();
    final scoped = scope != null && scope.isNotEmpty;
    final limit = topK > 4000 ? 4000 : topK;
    return db.transaction((txn) async {
      final vectors = await txn.query(
        AppConstants.tableDocumentChunks,
        columns: [AppConstants.colId, AppConstants.colVectorJson],
        where: scoped ? '${AppConstants.colDocumentId} = ?' : null,
        whereArgs: scoped ? [scope] : null,
        orderBy: '${AppConstants.colTimestamp} DESC, ${AppConstants.colId} ASC',
        limit: 4000,
      );
      final best = SemanticTopK<({String id, double score})>(limit);
      for (final row in vectors) {
        final id = row[AppConstants.colId] as String?;
        if (id == null) continue;
        final value = score(row[AppConstants.colVectorJson] as String? ?? '[]');
        best.offer(value, () => (id: id, score: value));
      }
      final ranked = best.results();
      final byId = <String, Map<String, dynamic>>{};
      // Keep parameter counts safe on legacy SQLite implementations.
      for (var start = 0; start < ranked.length; start += 128) {
        final end = start + 128 > ranked.length ? ranked.length : start + 128;
        final ids = ranked.sublist(start, end).map((item) => item.id).toList();
        final marks = List.filled(ids.length, '?').join(',');
        final rows = await txn.query(
          AppConstants.tableDocumentChunks,
          columns: [
            AppConstants.colId, AppConstants.colDocumentId,
            AppConstants.colDocumentPath, AppConstants.colDocumentTitle,
            AppConstants.colChunkIndex, AppConstants.colChunkText,
          ],
          where: '${AppConstants.colId} IN ($marks)',
          whereArgs: ids,
        );
        for (final row in rows) {
          byId[row[AppConstants.colId] as String] = row;
        }
      }
      return [
        for (final match in ranked)
          if (byId.containsKey(match.id))
            (row: byId[match.id]!, score: match.score),
      ];
    }, exclusive: false);
  }

  /// Retrieve only this chat's file excerpts. Apply scope before the row
  /// limit, and never materialize vectors or paths for lexical retrieval.
  Future<List<Map<String, dynamic>>> getChatFileContextChunks({
    required String sessionId,
    String? attachmentId,
    int limit = 4000,
  }) async {
    if (sessionId.isEmpty || limit <= 0) return const [];
    final prefix = 'chat_file:$sessionId:';
    final db = await database;
    // The existing document ID index uses BINARY collation. A range ending
    // at the next ASCII delimiter is a literal prefix match (no LIKE wildcards).
    return db.query(
      AppConstants.tableDocumentChunks,
      columns: [
        AppConstants.colDocumentId,
        AppConstants.colDocumentTitle,
        AppConstants.colChunkText,
        AppConstants.colTimestamp,
      ],
      where: attachmentId == null
          ? '${AppConstants.colDocumentId} >= ? AND ${AppConstants.colDocumentId} < ?'
          : '${AppConstants.colDocumentId} = ?',
      whereArgs: attachmentId == null
          ? [prefix, 'chat_file:$sessionId;']
          : ['$prefix$attachmentId'],
      orderBy: '${AppConstants.colTimestamp} DESC',
      limit: limit,
    );
  }

  // ── user_preferences CRUD ───────────────────────────────────────────────────

  Future<void> setPreference(String key, String value) async {
    // These local lifecycle bindings are transaction-owned by ChatSessionStore,
    // not generic user settings or sync-import data.
    if (key.startsWith('assistant.chat.hybrid.checkpoint.')) {
      throw ArgumentError('Protected checkpoint binding is not a user preference');
    }
    final db = await database;
    await db.insert(
      AppConstants.tableUserPreferences,
      {
        AppConstants.colPrefKey: key,
        AppConstants.colPrefValue: value,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<String?> getPreference(String key) async {
    final db = await database;
    final rows = await db.query(
      AppConstants.tableUserPreferences,
      where: '${AppConstants.colPrefKey} = ?',
      whereArgs: [key],
      limit: 1,
    );

    if (rows.isEmpty) return null;

    return rows.first[AppConstants.colPrefValue] as String?;
  }

  Future<Map<String, String>> getAllPreferences() async {
    final db = await database;
    final rows = await db.query(
      AppConstants.tableUserPreferences,
    );

    return {
      for (final r in rows)
        r[AppConstants.colPrefKey] as String:
            r[AppConstants.colPrefValue] as String,
    };
  }

  /// Deletes only preference rows whose key starts with [prefix].
  ///
  /// Used by the Assistant memory Danger Zone so provider credentials,
  /// runtime settings and unrelated preferences remain untouched.
  Future<int> deletePreferencesWithPrefix(String prefix) async {
    final normalized = prefix.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(prefix, 'prefix', 'must not be empty');
    }

    final db = await database;
    return db.transaction<int>((txn) async {
      // Preserve checkpoint scope/cleanup markers from generic settings resets.
      // The dedicated lifecycle removes them only after protected cleanup.
      final bindings = await txn.query(
        AppConstants.tableUserPreferences,
        columns: <String>[AppConstants.colPrefKey],
        where: '${AppConstants.colPrefKey} LIKE ? AND '
            '${AppConstants.colPrefKey} GLOB ?',
        whereArgs: <Object?>[
          '$normalized%', 'assistant.chat.hybrid.checkpoint.*',
        ],
        limit: 1,
      );
      if (bindings.isNotEmpty) {
        throw StateError('Use managed HYBRID checkpoint cleanup for bindings');
      }
      return txn.delete(
        AppConstants.tableUserPreferences,
        where: '${AppConstants.colPrefKey} LIKE ?',
        whereArgs: <Object?>['$normalized%'],
      );
    });
  }

  // ── sync_changes CRUD ───────────────────────────────────────────────────────

  Future<void> insertSyncChange(Map<String, dynamic> row) async {
    final db = await database;
    await db.insert(
      AppConstants.tableSyncChanges,
      row,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, dynamic>>> getSyncChangesSince(
    String hlc,
  ) async {
    final db = await database;
    return db.query(
      AppConstants.tableSyncChanges,
      where: '${AppConstants.colSyncHlc} > ?',
      whereArgs: [hlc],
      orderBy: '${AppConstants.colSyncHlc} ASC',
    );
  }

  Future<Map<String, dynamic>?> getLatestSyncChangeForKey(
    String collection,
    String key,
  ) async {
    final db = await database;
    final rows = await db.query(
      AppConstants.tableSyncChanges,
      where:
          '${AppConstants.colSyncCollection} = ? AND ${AppConstants.colSyncKey} = ?',
      whereArgs: [collection, key],
      orderBy: '${AppConstants.colSyncHlc} DESC',
      limit: 1,
    );

    return rows.isEmpty ? null : rows.first;
  }

  Future<String?> getMaxSyncHlc() async {
    final db = await database;
    final result = await db.rawQuery(
      'SELECT MAX(${AppConstants.colSyncHlc}) AS max_hlc'
      ' FROM ${AppConstants.tableSyncChanges}',
    );

    return result.first['max_hlc'] as String?;
  }

  Future<int> countSyncChanges() async {
    final db = await database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM ${AppConstants.tableSyncChanges}',
    );

    return (result.first['c'] as int?) ?? 0;
  }

  // ── Lifecycle ───────────────────────────────────────────────────────────────

  Future<void> close() async {
    if (_database != null) {
      await _database!.close();
      _database = null;
    }
  }
}
