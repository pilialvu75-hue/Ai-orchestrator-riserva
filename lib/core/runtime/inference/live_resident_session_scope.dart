import 'package:uuid/uuid.dart';

/// Local-only revocable resident process identity. The native ID contains
/// no chat identifier, transcript, model path or cross-chat cache key.
/// Private model binding is never serialized.
final class LiveResidentSessionKey {
  LiveResidentSessionKey._(this._modelId, this._modelPath)
      : nativeSessionId = 'live_overlay_${const Uuid().v4()}';

  final String nativeSessionId;
  final String _modelId;
  final String _modelPath;
  bool _revoked = false;

  bool isValidFor(String? modelId, String? modelPath) =>
      !_revoked && modelId == _modelId && modelPath == _modelPath;

  void _revoke() => _revoked = true;
}

/// Owned by one explicitly opened, fixed-chat Live overlay. Only consecutive
/// requests for its same selected model can share a native process identity.
/// The overlay never closes the shared native provider (ordinary Chat may
/// own it); a different key makes the resident runtime replace its cache
/// using the existing ownership and shutdown rules.
final class LiveResidentSessionScope {
  LiveResidentSessionScope.forChat(String chatSessionId)
      : _chatSessionId = chatSessionId {
    if (chatSessionId.trim().isEmpty) {
      throw ArgumentError('A Live scope requires an associated chat.');
    }
  }

  final String _chatSessionId;
  String? _modelId;
  String? _modelPath;
  LiveResidentSessionKey? _key;
  bool _closed = false;

  LiveResidentSessionKey keyForModel(String modelId, String modelPath) {
    if (_closed) throw StateError('Live scope is closed.');
    if (modelId.trim().isEmpty || modelPath.trim().isEmpty) {
      throw ArgumentError('A Live resident key requires the resolved model.');
    }
    if (_key == null || _modelId != modelId || _modelPath != modelPath) {
      _key?._revoke();
      _modelId = modelId;
      _modelPath = modelPath;
      _key = LiveResidentSessionKey._(modelId, modelPath);
    }
    return _key!;
  }

  /// A deliberate interruption or failed turn must not reuse the old scope.
  LiveResidentSessionScope renew() {
    if (_closed) throw StateError('Live scope is closed.');
    close();
    return LiveResidentSessionScope.forChat(_chatSessionId);
  }

  void close() {
    _closed = true;
    _key?._revoke();
    _key = null;
    _modelId = null;
    _modelPath = null;
  }
}
