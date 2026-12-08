import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

class OmniAsset {
  const OmniAsset(this.name, this.digest, this.maxBytes);
  final String name;
  final String digest;
  final int maxBytes;

  Uri get uri => Uri.parse(
      'https://huggingface.co/LiquidAI/LFM3-Omni-2B-GGUF/resolve/d508b88/$name');
}

class OmniAssetStore {
  OmniAssetStore(this.directory);

  final Directory directory;
  static const model = OmniAsset(
    'LFM3-Omni-2B-Q4_K_M.gguf',
    '9f8d30e9d4fd7a9349d586e077988229b3ca0a0e4ad730897563d1eccc9893e2',
    1500 * 1024 * 1024,
  );
  static const projector = OmniAsset(
    'mmproj-LFM3-Omni-2B-Q4_K_M.gguf',
    '0a746c0794782a16d4456b230c2a0b5888a2d94a6677211edbed7d7a4177a39a',
    600 * 1024 * 1024,
  );

  File fileFor(OmniAsset asset) => File('${directory.path}/${asset.name}');
  String get modelPath => fileFor(model).path;
  String get projectorPath => fileFor(projector).path;

  HttpClient? _client;
  bool _cancelled = false;

  bool get filesPresent => fileFor(model).existsSync() &&
      fileFor(projector).existsSync();

  Future<bool> _verify(File file, OmniAsset asset) {
    final path = file.path;
    final digest = asset.digest;
    final limit = asset.maxBytes;
    return Isolate.run(() async {
      final candidate = File(path);
      if (!await candidate.exists()) return false;
      final size = await candidate.length();
      if (size <= 0 || size > limit) return false;
      final actual = await sha256.bind(candidate.openRead()).first;
      return actual.toString() == digest;
    });
  }

  Future<bool> verifyPair() async =>
      await _verify(fileFor(model), model) &&
      await _verify(fileFor(projector), projector);

  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
  }

  void _checkActive() {
    if (_cancelled) throw StateError('Download annullato');
  }

  Future<void> downloadPair(
      void Function(String file, int bytes, int total) onProgress) async {
    if (_client != null) throw StateError('Download già in corso');
    _cancelled = false;
    await directory.create(recursive: true);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    _client = client;
    try {
      for (final asset in [model, projector]) {
        _checkActive();
        final target = fileFor(asset);
        if (await _verify(target, asset)) continue;
        _checkActive();
        final partial = File('${target.path}.part');
        if (await partial.exists()) await partial.delete();
        IOSink? sink;
        try {
          final request = await client.getUrl(asset.uri);
          final response = await request.close();
          if (response.statusCode != HttpStatus.ok ||
              response.contentLength > asset.maxBytes) {
            throw StateError('Download non valido: HTTP ${response.statusCode}');
          }
          sink = partial.openWrite();
          var received = 0;
          var lastFlush = 0;
          await for (final chunk in response.timeout(const Duration(seconds: 60))) {
            _checkActive();
            received += chunk.length;
            if (received > asset.maxBytes) throw StateError('File troppo grande');
            sink.add(chunk);
            if (received - lastFlush >= 8 * 1024 * 1024) {
              await sink.flush();
              lastFlush = received;
              onProgress(asset.name, received, response.contentLength);
            }
          }
          await sink.flush();
          await sink.close();
          sink = null;
          _checkActive();
          if (response.contentLength >= 0 && received != response.contentLength) {
            throw StateError('Download incompleto');
          }
          onProgress(asset.name, received, response.contentLength);
          if (!await _verify(partial, asset)) {
            throw StateError('SHA-256 non corrispondente: ${asset.name}');
          }
          _checkActive();
          if (await target.exists()) await target.delete();
          await partial.rename(target.path);
        } finally {
          if (sink != null) await sink.close();
          if (await partial.exists()) await partial.delete();
        }
      }
      _checkActive();
    } finally {
      client.close(force: true);
      _client = null;
    }
  }

  Future<void> removePair() async {
    if (_client != null) throw StateError('Download in corso');
    for (final asset in [model, projector]) {
      final target = fileFor(asset);
      for (final file in [target, File('${target.path}.part')]) {
        if (await file.exists()) await file.delete();
      }
    }
  }
}
