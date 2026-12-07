import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ai_orchestrator/core/runtime/inference/hybrid_cloud_local_identity.dart';
import 'package:ai_orchestrator/features/chat/data/services/chat_session_store.dart';

/// Explicit local checkpoint authorization for one real SQLite chat.
/// Reuses the existing protected installation identity, not another owner
/// token. The journal's session ID is an opaque chat incarnation; the actual
/// Chat session ID remains separate for runtime inference.
/// No identity enrollment, task creation, automatic resume or Cloud approval.
final class HybridChatCheckpointAccess {
  HybridChatCheckpointAccess._({
    required ChatSessionStore sessions,
    required HybridCloudLocalIdentity identity,
    required HybridCloudLocalSession principal,
    required this.chatSessionId,
    required String nonce,
  }) : _sessions = sessions, _identity = identity, _principal = principal,
       _nonce = nonce,
       scopeId = 'chat-' + sha256.convert(
         utf8.encode(jsonEncode([chatSessionId, nonce])),
       ).toString();

  final ChatSessionStore _sessions;
  final HybridCloudLocalIdentity _identity;
  final HybridCloudLocalSession _principal;
  final String _nonce;
  final String chatSessionId;
  final String scopeId;
  String get ownerId => _principal.ownerId;

  /// Caller supplies its already-open protected identity. Only an explicit
  /// reviewed-plan registration may establish a new chat incarnation.
  static Future<HybridChatCheckpointAccess> bind({
    required ChatSessionStore sessions,
    required HybridCloudLocalIdentity identity,
    required HybridCloudLocalSession principal,
    required String chatSessionId,
    bool createScopeForReviewedPlan = false,
  }) async {
    if (!await identity.isAuthorized(principal.ownerId, principal.sessionId)) {
      throw StateError('Checkpoint installation authorization denied');
    }
    final nonce = createScopeForReviewedPlan
        ? await sessions.ensureHybridCheckpointScope(chatSessionId)
        : await sessions.readHybridCheckpointScope(chatSessionId);
    if (nonce == null ||
        !await identity.isAuthorized(principal.ownerId, principal.sessionId)) {
      throw StateError('Checkpoint chat authorization denied');
    }
    return HybridChatCheckpointAccess._(
      sessions: sessions, identity: identity, principal: principal,
      chatSessionId: chatSessionId, nonce: nonce,
    );
  }

  /// Pass directly to the existing HybridProgressCheckpointJournal. Deny
  /// other owners/scopes, trashed/deleted chats, replaced incarnations and
  /// lost/revoked installation identity. No mutation during authorization.
  Future<bool> authorizeOwnerSession(String owner, String session) async {
    if (owner != ownerId || session != scopeId) return false;
    try {
      if (!await _identity.isAuthorized(ownerId, _principal.sessionId)) {
        return false;
      }
      if (await _sessions.readHybridCheckpointScope(chatSessionId) != _nonce) {
        return false;
      }
      return await _identity.isAuthorized(ownerId, _principal.sessionId);
    } catch (_) {
      return false;
    }
  }
}
