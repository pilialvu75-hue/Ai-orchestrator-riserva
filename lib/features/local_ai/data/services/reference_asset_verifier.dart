import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import 'package:ai_orchestrator/core/runtime/inference/qwen3_vl_reference.dart';

typedef _AssetStamp = ({
  int size,
  DateTime modified,
  DateTime changed,
  String digest,
});
typedef _VerificationKey = ({String path, _AssetStamp stamp});

/// Stream model bytes on a worker isolate, not on the Flutter UI isolate.
/// Only a local path is transferred to the worker, never model-sized bytes.
Future<String> _streamDigest(String path) async {
  return (await sha256.bind(File(path).openRead()).first).toString();
}

Future<String> _workerDigest(String path) =>
    Isolate.run(() => _streamDigest(path), debugName: 'model-reference-sha256');

/// Exact integrity verification of the pinned model/projector pair. Concurrent
/// callers may share work only for the same absolute path and file stamp.
/// Pending or changed files are never reported as verified.
class ReferenceAssetVerifier {
  ReferenceAssetVerifier() : _digest = _workerDigest;

  /// Enables deterministic delayed verification tests without large files.
  ReferenceAssetVerifier.withDigestForTest(this._digest);

  final Future<String> Function(String) _digest;
  final Map<String, _AssetStamp> _verified = {};
  final Map<_VerificationKey, Future<String>> _inFlight = {};

  bool _matchesStamp(FileStat stat, _AssetStamp stamp) =>
      stat.type == FileSystemEntityType.file &&
      stat.size == stamp.size &&
      stat.modified == stamp.modified &&
      stat.changed == stamp.changed;

  Future<bool> matches(File file, Qwen3VlReferenceAsset asset) async {
    final absolute = file.absolute;
    final path = absolute.path;
    final before = await absolute.stat();
    if (before.type != FileSystemEntityType.file ||
        before.size != asset.sizeBytes) {
      _verified.remove(path);
      return false;
    }

    final stamp = (
      size: before.size,
      modified: before.modified,
      changed: before.changed,
      digest: asset.sha256,
    );
    if (_verified[path] == stamp) return true;
    _verified.remove(path);

    final key = (path: path, stamp: stamp);
    final pending = _inFlight.putIfAbsent(key, () => _digest(path));
    try {
      final actual = await pending;
      // EACH caller rechecks the file after awaiting shared work. Never retain
      // availability when a file disappears or changes while it was hashing.
      final after = await absolute.stat();
      if (actual != asset.sha256 || !_matchesStamp(after, stamp)) return false;
      if (_verified.length >= 8) {
        _verified.remove(_verified.keys.first);
      }
      _verified[path] = stamp;
      return true;
    } finally {
      if (identical(_inFlight[key], pending)) _inFlight.remove(key);
    }
  }
}
