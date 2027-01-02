import 'dart:async';

import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/runtime/inference/conversation_context_limits.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/features/chat_memory/chronological_recall_policy.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn_normalizer.dart';
import 'package:ai_orchestrator/features/chat_memory/rolling_context_builder.dart';
import 'package:ai_orchestrator/features/semantic_index/semantic_workspace_index.dart';
import 'package:ai_orchestrator/features/semantic_index/workspace_embedding_service.dart';
import 'package:flutter/foundation.dart';

class ConversationMemoryService {
  ConversationMemoryService({
    required RollingContextBuilder rollingContextBuilder,
    required SemanticWorkspaceIndex semanticWorkspaceIndex,
    required WorkspaceEmbeddingService embeddingService,
  })  : _rollingContextBuilder = rollingContextBuilder,
        _semanticWorkspaceIndex = semanticWorkspaceIndex,
        _embeddingService = embeddingService;

  final RollingContextBuilder _rollingContextBuilder;
  final SemanticWorkspaceIndex _semanticWorkspaceIndex;
  final WorkspaceEmbeddingService _embeddingService;
  static const ChatTurnNormalizer _normalizer = ChatTurnNormalizer();

  /// Per-session indexing tail.
  ///
  /// ChatRepository awaits [storeMessageEmbedding], but the method only queues
  /// work and returns immediately. Actual embedding/database work therefore no
  /// longer delays inference startup while ordering is still deterministic.
  final Map<String, Future<void>> _indexingTails = <String, Future<void>>{};

  /// Incremented before a session is cleared. Queued work captures the current
  /// epoch and becomes stale as soon as a clear starts.
  final Map<String, int> _indexEpochs = <String, int>{};

  /// New writes are ignored while a clear is draining the previous queue.
  final Set<String> _clearingSessions = <String>{};

  /// Coalesces concurrent clear requests for the same session.
  final Map<String, Future<void>> _clearOperations = <String, Future<void>>{};

  /// Per-session purge barrier. Successful irreversible deletion also
  /// tombstones the session ID for this service instance, so delayed callbacks
  /// cannot create a fresh semantic index for an already-deleted conversation.
  /// This is not a replacement for the durable cross-device tombstone in ME-2.
  final Set<String> _purgingSessions = <String>{};
  final Set<String> _purgedSessions = <String>{};

  /// Global barrier used by the Settings Danger Zone.
  ///
  /// While active, semantic writes and recalls are rejected. Existing indexing
  /// tails and per-session clear operations are drained before the destructive
  /// operation runs so a delayed embedding cannot recreate memory after reset.
  bool _globalResetInProgress = false;

  bool get globalResetInProgress => _globalResetInProgress;

  Future<T> runWithGlobalResetBarrier<T>(
    Future<T> Function() operation,
  ) async {
    if (_globalResetInProgress) {
      throw StateError('Assistant memory reset is already in progress.');
    }

    _globalResetInProgress = true;
    try {
      final pending = <Future<void>>[
        ..._indexingTails.values,
        ..._clearOperations.values,
      ];
      if (pending.isNotEmpty) {
        await Future.wait(pending);
      }
      return await operation();
    } finally {
      _globalResetInProgress = false;
    }
  }

  /// Drain this session's queued embeddings before a destructive transaction.
  ///
  /// The caller is responsible for verifying user consent, draining durable
  /// memory capture (runWithResetBarrier), and committing the SQLite purge in
  /// [operation]. Other sessions keep indexing normally. No UI is wired here.
  ///
  /// If the transaction throws, the ID is not tombstoned, so the chat remains
  /// recoverable. In-flight embeddings are still invalidated for safety.
  Future<T> runWithSessionPurgeBarrier<T>(
    String sessionId,
    Future<T> Function() operation,
  ) async {
    final id = sessionId.trim();
    if (id.isEmpty) throw ArgumentError('Session id must not be empty');
    if (_purgedSessions.contains(id) ||
        _purgingSessions.contains(id) ||
        _clearingSessions.contains(id) ||
        _globalResetInProgress) {
      throw StateError('Session purge conflicts with another memory operation');
    }

    _purgingSessions.add(id);
    _indexEpochs[id] = (_indexEpochs[id] ?? 0) + 1;
    try {
      final pending = _indexingTails[id];
      if (pending != null) await pending;
      // Even if the embedder was already running, no stale upsert is allowed.
      final result = await operation();
      _purgedSessions.add(id);
      return result;
    } finally {
      _purgingSessions.remove(id);
    }
  }

  Future<List<ChatTurn>> buildContext({
    required String sessionId,
    required List<ChatMessage> messages,
    required String userPrompt,
    String? systemPrompt,
    String? excludedMessageId,
  }) async {
    // First build the ordinary recent chronological window. This path never
    // executes semantic search or query embeddings.
    final recent = _rollingContextBuilder.build(
      messages: messages,
      userPrompt: userPrompt,
      systemPrompt: systemPrompt,
      excludedMessageId: excludedMessageId,
    );

    final recallIntent = ChronologicalRecallPolicy.shouldRecall(userPrompt);
    var recallRequested = false;
    List<ChatTurn> recalled = const <ChatTurn>[];

    if (recallIntent) {
      final normalizedHistory = _normalizedConversationTurns(
        messages: messages,
        excludedMessageId: excludedMessageId,
      );
      final portableRecent = _portableRecentTail(
        normalizedHistory,
        maxTurns: ConversationContextLimits.safeCrossRuntimeTurns,
      );

      recallRequested = portableRecent.length < normalizedHistory.length;
      if (recallRequested) {
        recalled = _selectChronologicalRecall(
          history: normalizedHistory,
          recentContext: portableRecent,
          maxExchanges: ChronologicalRecallPolicy.maxRecalledExchanges,
        );
      }
    }

    final result = recalled.isEmpty
        ? recent
        : _rollingContextBuilder.build(
            messages: messages,
            userPrompt: userPrompt,
            systemPrompt: systemPrompt,
            excludedMessageId: excludedMessageId,
            recalledContext: recalled,
          );

    debugPrint(
      '[MEMORY_WINDOW] session=$sessionId turns=${result.contextTurns.length} trimmed=${result.trimmedLines} total_chars=${result.totalChars}',
    );

    if (result.trimmedLines > 0) {
      debugPrint(
        '[MEMORY_TRIM] session=$sessionId trimmed_lines=${result.trimmedLines}',
      );
    }

    if (result.overflowDetected) {
      debugPrint('[CONTEXT_OVERFLOW] session=$sessionId detected=true');
    }

    debugPrint(
      '[CONTEXT_REBUILD] session=$sessionId '
      'context_turns=${result.contextTurns.length} '
      'recall_turns=${recalled.length} '
      'recall_mode=${recalled.isEmpty ? 'recent_only' : 'chronological_conditional'} '
      'recall_requested=$recallRequested',
    );

    // The local debugPrint above is not a RuntimeEventLog producer. Publish
    // only the closed numeric receipt to the existing opt-in projection.
    // These are memory-window turns, not proof of final provider injection.
    RuntimeEventLog.instance.emit(
      '[CONTEXT_REBUILD] history_turns=${result.inputTurns} '
      'selected_turns=${result.contextTurns.length} '
      'trimmed_recent_turns=${result.trimmedLines} '
      'recall_candidate_turns=${recalled.length} '
      'recall_selected_turns=${result.recalledTurns} '
      'recall_intent=$recallIntent recall_requested=$recallRequested',
    );

    return result.contextTurns;
  }

  List<ChatTurn> _normalizedConversationTurns({
    required List<ChatMessage> messages,
    required String? excludedMessageId,
  }) {
    final turns = <ChatTurn>[];

    for (final message in messages) {
      if (excludedMessageId != null && message.id == excludedMessageId) {
        continue;
      }

      final normalized = _normalizer.normalize(
        ChatTurn(
          role: ChatTurnNormalizer.roleFromText(message.role),
          content: message.content,
        ),
      );

      if (normalized.content.isEmpty || normalized.role == ChatRole.system) {
        continue;
      }
      turns.add(normalized);
    }

    return List<ChatTurn>.unmodifiable(turns);
  }

  List<ChatTurn> _portableRecentTail(
    List<ChatTurn> history, {
    required int maxTurns,
  }) {
    if (maxTurns <= 0 || history.isEmpty) {
      return const <ChatTurn>[];
    }

    var start = history.length > maxTurns ? history.length - maxTurns : 0;

    while (start < history.length && history[start].role == ChatRole.assistant) {
      start++;
    }

    if (start >= history.length) {
      return const <ChatTurn>[];
    }

    return List<ChatTurn>.unmodifiable(history.sublist(start));
  }

  List<ChatTurn> _selectChronologicalRecall({
    required List<ChatTurn> history,
    required List<ChatTurn> recentContext,
    required int maxExchanges,
  }) {
    if (maxExchanges <= 0 || history.isEmpty) {
      return const <ChatTurn>[];
    }

    final recentKeys = recentContext.map(_turnKey).toSet();
    final olderPairs = <List<ChatTurn>>[];
    ChatTurn? pendingUser;

    for (final turn in history) {
      if (turn.role == ChatRole.user) {
        pendingUser = turn;
        continue;
      }

      final user = pendingUser;
      if (user == null || turn.role != ChatRole.assistant) {
        continue;
      }
      pendingUser = null;

      final userKey = _turnKey(user);
      final assistantKey = _turnKey(turn);

      if (recentKeys.contains(userKey) || recentKeys.contains(assistantKey)) {
        continue;
      }

      olderPairs.add(<ChatTurn>[user, turn]);
    }

    if (olderPairs.isEmpty) {
      return const <ChatTurn>[];
    }

    final start = olderPairs.length > maxExchanges
        ? olderPairs.length - maxExchanges
        : 0;
    final selected = <ChatTurn>[];
    final seen = <String>{};

    for (final pair in olderPairs.sublist(start)) {
      final userKey = _turnKey(pair[0]);
      final assistantKey = _turnKey(pair[1]);
      if (seen.contains(userKey) || seen.contains(assistantKey)) {
        continue;
      }
      seen
        ..add(userKey)
        ..add(assistantKey);
      selected.addAll(pair);
    }

    return List<ChatTurn>.unmodifiable(selected);
  }

  String _turnKey(ChatTurn turn) =>
      '${turn.role.name}:${turn.content.trim().toLowerCase()}';

  /// Queues semantic indexing without delaying the response hot path.
  ///
  /// Errors are contained and logged inside the queue because callers no
  /// longer wait for the database operation itself.
  void storeMessageEmbeddingAsync({
    required String sessionId,
    required String messageId,
    required String role,
    required String content,
    required int timestamp,
  }) {
    unawaited(
      storeMessageEmbedding(
        sessionId: sessionId,
        messageId: messageId,
        role: role,
        content: content,
        timestamp: timestamp,
      ),
    );
  }

  /// Enqueues semantic indexing and returns as soon as the work is scheduled.
  ///
  /// This preserves the existing Future-based API used by ChatRepository while
  /// removing embedding/vector-index work from the pre-first-token path.
  Future<void> storeMessageEmbedding({
    required String sessionId,
    required String messageId,
    required String role,
    required String content,
    required int timestamp,
  }) async {
    final normalized = content.trim();

    if (normalized.isEmpty) return;

    if (_globalResetInProgress) {
      debugPrint(
        '[EMBEDDING_STORE_SKIPPED] session=$sessionId message=$messageId reason=global_memory_reset',
      );
      return;
    }

    if (_clearingSessions.contains(sessionId) ||
        _purgingSessions.contains(sessionId) ||
        _purgedSessions.contains(sessionId)) {
      debugPrint(
        '[EMBEDDING_STORE_SKIPPED] session=$sessionId message=$messageId reason=session_clearing',
      );
      return;
    }

    final epoch = _indexEpochs[sessionId] ?? 0;
    final previous = _indexingTails[sessionId] ?? Future<void>.value();

    late final Future<void> scheduled;
    scheduled = previous
        .catchError((Object error, StackTrace stackTrace) {
          debugPrint(
            '[EMBEDDING_QUEUE_PREVIOUS_ERROR] session=$sessionId error=$error',
          );
        })
        .then((_) async {
          if (_isIndexWriteStale(sessionId, epoch)) {
            return;
          }

          final turnRole = ChatTurnNormalizer.roleFromText(role);
          final embedding = await _embeddingService.embedTextAsync(normalized);

          // clearSessionMemory may have started while the embedding was being
          // calculated. Re-check before mutating the semantic index.
          if (_isIndexWriteStale(sessionId, epoch)) {
            debugPrint(
              '[EMBEDDING_STORE_SKIPPED] session=$sessionId message=$messageId reason=stale_epoch',
            );
            return;
          }

          await _semanticWorkspaceIndex.upsertChunk(
            workspaceId: _workspaceId(sessionId),
            documentPath: 'chat://$sessionId/$messageId',
            documentTitle: turnRole.name,
            chunkIndex: timestamp,
            chunkText: normalized,
            vector: embedding,
          );

          debugPrint(
            '[EMBEDDING_STORE] scope=chat session=$sessionId message=$messageId role=${turnRole.name} dims=${embedding.length}',
          );
        })
        .catchError((Object error, StackTrace stackTrace) {
          debugPrint(
            '[EMBEDDING_STORE_ASYNC_ERROR] session=$sessionId message=$messageId error=$error',
          );
        });

    _indexingTails[sessionId] = scheduled;

    unawaited(
      scheduled.whenComplete(() {
        if (identical(_indexingTails[sessionId], scheduled)) {
          _indexingTails.remove(sessionId);
        }
      }),
    );
  }

  Future<List<ChatTurn>> recallRelevantMessages({
    required String sessionId,
    required String query,
    int topK = 4,
  }) async {
    final normalized = query.trim();

    if (normalized.isEmpty ||
        _globalResetInProgress ||
        _purgingSessions.contains(sessionId) ||
        _purgedSessions.contains(sessionId)) {
      return const <ChatTurn>[];
    }

    final workspaceId = _workspaceId(sessionId);

    try {
      final queryVector = await _embeddingService.embedTextAsync(normalized);

      final matches = await _semanticWorkspaceIndex.search(
        queryVector: queryVector,
        workspaceId: workspaceId,
        topK: topK,
      );

      debugPrint(
        '[SEMANTIC_RETRIEVE] scope=chat session=$sessionId top_k=$topK matches=${matches.length}',
      );

      final recalled = <ChatTurn>[];
      final seen = <String>{};

      for (final match in matches) {
        final normalizedContent = _normalizer.normalizeContent(
          match.chunkText,
          fallbackRole: _roleFromMetadata(match.documentTitle),
        );

        if (normalizedContent.isEmpty) continue;

        final turn = ChatTurn(
          role: _roleFromMetadata(match.documentTitle),
          content: normalizedContent,
        );

        if (turn.content.toLowerCase() == normalized.toLowerCase()) {
          continue;
        }

        if (!seen.add('${turn.role.name}:${turn.content.toLowerCase()}')) {
          continue;
        }

        recalled.add(turn);
      }

      debugPrint(
        '[MEMORY_RECALL] session=$sessionId recalled_turns=${recalled.length}',
      );

      return recalled;
    } catch (e) {
      debugPrint('[MEMORY_RECALL_ERROR] session=$sessionId error=$e');
      return const <ChatTurn>[];
    }
  }

  Future<void> clearSessionMemory(String sessionId) {
    final existing = _clearOperations[sessionId];
    if (existing != null) return existing;

    late final Future<void> operation;
    operation = _clearSessionMemoryInternal(sessionId).whenComplete(() {
      if (identical(_clearOperations[sessionId], operation)) {
        _clearOperations.remove(sessionId);
      }
    });

    _clearOperations[sessionId] = operation;
    return operation;
  }

  Future<void> _clearSessionMemoryInternal(String sessionId) async {
    _clearingSessions.add(sessionId);
    _indexEpochs[sessionId] = (_indexEpochs[sessionId] ?? 0) + 1;

    try {
      // Drain any work already in flight. The epoch increment makes queued
      // operations skip their upsert after an outstanding embedding returns.
      final pending = _indexingTails[sessionId];
      if (pending != null) {
        await pending;
      }

      await _semanticWorkspaceIndex.clearWorkspace(_workspaceId(sessionId));
    } finally {
      _indexingTails.remove(sessionId);
      _clearingSessions.remove(sessionId);
    }
  }

  bool _isIndexWriteStale(String sessionId, int expectedEpoch) {
    return _globalResetInProgress ||
        _purgingSessions.contains(sessionId) ||
        _purgedSessions.contains(sessionId) ||
        _clearingSessions.contains(sessionId) ||
        (_indexEpochs[sessionId] ?? 0) != expectedEpoch;
  }

  String _workspaceId(String sessionId) => 'chat_memory:$sessionId';

  ChatRole _roleFromMetadata(String? value) {
    return ChatTurnNormalizer.roleFromText(value);
  }
}
