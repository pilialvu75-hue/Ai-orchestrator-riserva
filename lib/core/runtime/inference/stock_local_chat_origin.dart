import 'dart:async';

import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_web_search_policy.dart';

/// First-party per-call provenance. The source decorator grants only known
/// stock Local chat, then actual Chat consumes once with exact source.
abstract final class StockLocalChatOrigin {
  static final _key = Object();
  static int _historyRevision = 0;
  static int get historyRevision => _historyRevision;
  static StockLocalFourThreadArm? _fourThreadArm;
  static int _pilotRevision = 0;

  // Explicit, in-memory, one-use. No configuration is persisted.
  static void armFourThread(String sessionId, String modelId, String modelPath,
      {Duration Function()? elapsed}) {
    _pilotRevision++;
    _fourThreadArm = StockLocalFourThreadArm(sessionId, modelId, modelPath,
        elapsed: elapsed);
  }

  static bool disarmFourThread() {
    final wasArmed = _fourThreadArm != null;
    _pilotRevision++; // revoke captured-but-not-yet-started turns as well
    _fourThreadArm = null;
    return wasArmed;
  }

  /// Capture at the beginning of a real outgoing Chat turn, before memory
  /// commands or any other early-return path. Never put it back.
  static StockLocalFourThreadArm? captureFourThreadForSend() {
    final arm = _fourThreadArm;
    _fourThreadArm = null;
    return arm;
  }

  // Global conservative invalidation; no per-chat registry or raw history.
  static void invalidateHistory() { _historyRevision++; disarmFourThread(); }

  static Future<T> run<T>({
    required bool eligible, required String sessionId, required String prompt,
    required String? systemPrompt, required Future<T> Function() action,
    StockLocalFourThreadArm? capturedFourThreadArm,
    void Function()? onFourThreadArmDiscarded,
  }) {
    // The global arm was cleared at the real Chat entry, before awaits.
    // It may live only in this first-party Zone during this one send.
    final arm = capturedFourThreadArm;
    final claimedArm = arm?._claimZone(sessionId, eligible, _historyRevision) == true
        ? arm : null;
    final permit = eligible ? _StockLocalChatPermit(sessionId, prompt, systemPrompt,
        _historyRevision, claimedArm) : null;
    if (arm == null) return runZoned(action, zoneValues: {_key: permit});
    void notifyDiscarded() {
      // An optional UI notice must never fail an ordinary request.
      try { onFourThreadArmDiscarded?.call(); } catch (_) {}
    }
    if (permit?.fourThreadArm == null) notifyDiscarded();
    return runZoned(() async {
      try {
        return await action();
      } finally {
        if (permit != null && permit.fourThreadArm != null && !permit.fourThreadTaken) {
          permit.fourThreadTaken = true; // revoke before returning to the caller
          notifyDiscarded();
        }
      }
    }, zoneValues: {_key: permit});
  }

  static bool claim(String sessionId, String prompt, String? systemPrompt) {
    final origin = Zone.current[_key];
    if (origin is! _StockLocalChatPermit || origin.claimed ||
        origin.historyRevision != _historyRevision ||
        origin.sessionId != sessionId || origin.prompt != prompt ||
        origin.systemPrompt != systemPrompt) return false;
    origin.claimed = true;
    return true;
  }

  /// Only the already-claimed stock request in the same Zone can use the arm.
  /// A mismatched model or expired arm is returned for explicit refusal.
  static StockLocalFourThreadArm? takeFourThread(String sessionId) {
    final origin = Zone.current[_key];
    if (origin is! _StockLocalChatPermit || !origin.claimed ||
        origin.fourThreadTaken || origin.sessionId != sessionId) return null;
    origin.fourThreadTaken = true;
    return origin.fourThreadArm;
  }
}

class _StockLocalChatPermit {
  _StockLocalChatPermit(this.sessionId,this.prompt,this.systemPrompt,this.historyRevision,
      this.fourThreadArm);
  final int historyRevision;
  final String sessionId,prompt;
  final String? systemPrompt;
  final StockLocalFourThreadArm? fourThreadArm;
  bool claimed = false;
  bool fourThreadTaken = false;
}

class StockLocalFourThreadArm {
  StockLocalFourThreadArm(this.sessionId, this.modelId, this.modelPath,
      {Duration Function()? elapsed}) : _elapsed = elapsed ?? _startClock(),
      armedRevision = StockLocalChatOrigin.historyRevision,
      _armedPilotRevision = StockLocalChatOrigin._pilotRevision;
  final String sessionId, modelId, modelPath;
  final int armedRevision;
  final int _armedPilotRevision;
  bool _boundToZone = false;
  final Duration Function() _elapsed;
  bool _claimZone(String id, bool eligible, int revision) {
    if (_boundToZone) return false;
    _boundToZone = true;
    return eligible && id == sessionId && !expired && armedRevision == revision &&
        _armedPilotRevision == StockLocalChatOrigin._pilotRevision;
  }
  static Duration Function() _startClock() {
    final age = Stopwatch()..start();
    return () => age.elapsed;
  }
  bool get expired => _elapsed() >= const Duration(minutes: 2);
  bool matches(String model, String? path) =>
      model == modelId && model == 'qwen3_4b' && path == modelPath;

  bool matchesRequest(InferenceRequest request, String resolvedModelId,
      String resolvedModelPath, int currentHistoryRevision) =>
      !expired && armedRevision == currentHistoryRevision &&
      _armedPilotRevision == StockLocalChatOrigin._pilotRevision &&
      matches(resolvedModelId, resolvedModelPath) &&
      request.sessionId == sessionId && request.stockLocalWarmPrefix &&
      request.stockLocalWarmPrefixRevision == currentHistoryRevision &&
      request.routeDirective == InferenceRouteDirective.localOnly &&
      !request.preserveMaxTokens && !request.preserveTemperature &&
      request.liveResidentSessionKey == null && request.trustedDocumentWebQuery == null &&
      request.trustedCloudSourceEvidence == null && request.projectId == null &&
      request.taskId == null &&
      !AssistantWebSearchPolicy.hasInjectedContext(prompt: request.prompt,
          systemPrompt: request.systemPrompt);

  static bool matchesGeometry(Map<String, int> geometry,
          Map<String, int> threads) =>
      geometry['gpu_layers'] == 5 && geometry['context'] == 1536 &&
      geometry['batch'] == 64 && geometry['micro_batch'] == 16 &&
      threads['threads'] == 6 && threads['batch_threads'] == 6;
}
