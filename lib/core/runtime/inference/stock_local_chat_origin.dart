import 'dart:async';

/// First-party per-call provenance. The source decorator grants only known
/// stock Local chat, then actual Chat consumes once with exact source.
abstract final class StockLocalChatOrigin {
  static final _key = Object();
  static int _historyRevision = 0;
  static int get historyRevision => _historyRevision;
  // Global conservative invalidation; no per-chat registry or raw history.
  static void invalidateHistory() { _historyRevision++; }
  static Future<T> run<T>({
    required bool eligible, required String sessionId, required String prompt,
    required String? systemPrompt, required Future<T> Function() action,
  }) => runZoned(action, zoneValues: {_key: eligible
      ? _StockLocalChatPermit(sessionId, prompt, systemPrompt, _historyRevision) : null});
  static bool claim(String sessionId, String prompt, String? systemPrompt) {
    final origin = Zone.current[_key];
    if (origin is! _StockLocalChatPermit || origin.claimed ||
        origin.historyRevision != _historyRevision ||
        origin.sessionId != sessionId || origin.prompt != prompt ||
        origin.systemPrompt != systemPrompt) return false;
    origin.claimed = true;
    return true;
  }
}
class _StockLocalChatPermit {
  _StockLocalChatPermit(this.sessionId,this.prompt,this.systemPrompt,this.historyRevision);
  final int historyRevision;
  final String sessionId,prompt;
  final String? systemPrompt;
  bool claimed = false;
}
