import 'package:uuid/uuid.dart';

/// Owns one conversation's draft namespace for the lifetime of its app tab.
/// Restarting the process leaves old drafts recoverable, but no new tab
/// automatically claims another tab's prompt.
final class WorkshopDraftScope {
  WorkshopDraftScope() : _id = const Uuid().v4() {
    _activeIds.add(_id);
  }

  static final Set<String> _activeIds = <String>{};
  String _id;
  bool _disposed = false;

  String get id => _id;

  static bool isActive(String id) => _activeIds.contains(id);

  /// Park the current saved draft rather than deleting it.
  void nextConversation() {
    if (_disposed) {
      throw StateError('Workshop draft scope is disposed.');
    }
    _activeIds.remove(_id);
    _id = const Uuid().v4();
    _activeIds.add(_id);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _activeIds.remove(_id);
  }
}

/// Durable owner prompt captured before Cantiere inference starts.
///
/// A draft is intentionally not a Workshop project: project creation remains
/// gated by an approved proposal. The draft only guarantees that a process
/// crash cannot erase the owner's submitted instruction before that boundary.
final class WorkshopPendingPromptDraft {
  const WorkshopPendingPromptDraft({
    required this.instruction,
    required this.title,
    required this.updatedAt,
    this.workspaceProjectId,
  });

  final String instruction;
  final String title;
  final DateTime updatedAt;
  final String? workspaceProjectId;
}
