import 'dart:async';
import 'dart:collection';

import 'package:ai_orchestrator/core/runtime/inference/runtime_session.dart';
import 'package:flutter/foundation.dart';

class RuntimeSessionManager {
  final Map<String, RuntimeSession> _sessions = {};
  final Queue<({RuntimeSession session, Completer<bool> result})> _waiting = Queue();
  RuntimeSession? _localOwner;
  static int _sessionCreateCount = 0;

  // Compatibility view only: cancellation and completion use exact identity.
  RuntimeSession? get activeSession =>
      _sessions.isEmpty ? null : _sessions.values.last;
  String? get activeSessionId => activeSession?.sessionId;

  RuntimeSession startSession(String sessionId) {
    final previous = _sessions.remove(sessionId);
    previous?.cancellationToken.cancel();
    final session = RuntimeSession(sessionId: sessionId);
    _sessionCreateCount++;
    debugPrint(
      '[RUNTIME_LOOKUP] session=$sessionId stage=cancellation_token_create token=${session.cancellationToken.hashCode.toRadixString(16)} session_create_count=$_sessionCreateCount',
    );
    _sessions[sessionId] = session;
    return session;
  }

  void cancel(String sessionId) {
    _sessions[sessionId]?.cancellationToken.cancel();
  }

  /// One local-capable request at a time across all services sharing this
  /// manager. Cancelled waiters never acquire the engine.
  Future<bool> acquireLocal(RuntimeSession session) {
    if (!_isCurrent(session) || session.cancellationToken.isCancelled) {
      return Future.value(false);
    }
    if (identical(_localOwner, session)) return Future.value(true);
    for (final entry in _waiting) {
      if (identical(entry.session, session)) return entry.result.future;
    }
    final result = Completer<bool>();
    final entry = (session: session, result: result);
    _waiting.addLast(entry);
    session.cancellationToken.onCancel(() {
      if (_waiting.remove(entry)) result.complete(false);
    });
    _grantNext();
    return result.future;
  }

  void _grantNext() {
    if (_localOwner != null) return;
    while (_waiting.isNotEmpty) {
      final entry = _waiting.removeFirst();
      if (!_isCurrent(entry.session) || entry.session.cancellationToken.isCancelled) {
        entry.result.complete(false);
        continue;
      }
      _localOwner = entry.session;
      entry.result.complete(true);
      return;
    }
  }

  bool _isCurrent(RuntimeSession session) =>
      identical(_sessions[session.sessionId], session);

  void complete(RuntimeSession session) {
    // Completing a queued session must also resolve and remove its lease.
    // Otherwise it may acquire the engine later without a caller to release it.
    final abandoned = _waiting.where((entry) => identical(entry.session, session)).toList();
    for (final entry in abandoned) {
      _waiting.remove(entry);
      entry.result.complete(false);
    }
    if (identical(_sessions[session.sessionId], session)) {
      _sessions.remove(session.sessionId);
    }
    if (identical(_localOwner, session)) {
      _localOwner = null;
      _grantNext();
    }
  }
}
