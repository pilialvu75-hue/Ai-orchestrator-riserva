import 'dart:async';
import 'dart:io';

import 'package:ai_orchestrator/core/runtime/inference/qwen3_vl_reference.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/reference_asset_verifier.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late File file;
  const bytes = <int>[0x47, 0x47, 0x55, 0x46, 1, 2, 3, 4];
  final asset = Qwen3VlReferenceAsset('fixture.gguf', bytes.length,
      sha256.convert(bytes).toString());

  setUp(() async {
    root = await Directory.systemTemp.createTemp('reference-asset-worker-');
    file = File('${root.path}/fixture.gguf');
    await file.writeAsBytes(bytes);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('real worker isolate streams exact SHA and never certifies changed file', () async {
    final verifier = ReferenceAssetVerifier();
    expect(await verifier.matches(file, asset), isTrue);
    final wrong = Qwen3VlReferenceAsset(asset.fileName, asset.sizeBytes,
        sha256.convert(List<int>.filled(bytes.length, 0)).toString());
    expect(await verifier.matches(file, wrong), isFalse);

    await file.writeAsBytes(List<int>.filled(bytes.length, 0));
    await file.setLastModified(DateTime.now().add(const Duration(seconds: 5)));
    expect(await verifier.matches(file, asset), isFalse);
    await file.delete();
    expect(await verifier.matches(file, asset), isFalse);
  });

  test('same-stamp concurrent callers share one pending digest, not a result',
      () async {
    final started = Completer<void>();
    final digest = Completer<String>();
    var calls = 0;
    final verifier = ReferenceAssetVerifier.withDigestForTest((path) {
      expect(path, file.absolute.path);
      calls++;
      if (!started.isCompleted) started.complete();
      return digest.future;
    });
    final first = verifier.matches(file, asset);
    final second = verifier.matches(file, asset);
    final completions = <bool>[];
    unawaited(first.then(completions.add));
    unawaited(second.then(completions.add));
    await started.future.timeout(const Duration(seconds: 5));
    expect(digest.isCompleted, isFalse);
    expect(completions, isEmpty);
    digest.complete(asset.sha256);
    expect(await Future.wait([first, second]), [true, true]);
    expect(calls, 1);
    expect(await verifier.matches(file, asset), isTrue);
    expect(calls, 1);
  });

  test('changed stamp during pending hash is refused and requires fresh digest',
      () async {
    final started = Completer<void>();
    final pending = Completer<String>();
    var calls = 0;
    final verifier = ReferenceAssetVerifier.withDigestForTest((path) {
      calls++;
      if (calls == 1) {
        started.complete();
        return pending.future;
      }
      return Future.value(asset.sha256);
    });
    final first = verifier.matches(file, asset);
    await started.future.timeout(const Duration(seconds: 5));
    await file.writeAsBytes(bytes);
    await file.setLastModified(DateTime.now().add(const Duration(seconds: 10)));
    final second = verifier.matches(file, asset);
    // The second caller sees a different stamp and must not await the old job.
    expect(await second.timeout(const Duration(seconds: 5)), isTrue);
    pending.complete(asset.sha256);
    expect(await first, isFalse);
    expect(calls, 2);
    expect(await verifier.matches(file, asset), isTrue);
    expect(calls, 2);
  });

  test('deletion during hash is never cached as available', () async {
    final began = Completer<void>();
    final pending = Completer<String>();
    final verifier = ReferenceAssetVerifier.withDigestForTest((_) {
      began.complete();
      return pending.future;
    });
    final result = verifier.matches(file, asset);
    await began.future.timeout(const Duration(seconds: 5));
    await file.delete();
    pending.complete(asset.sha256);
    expect(await result, isFalse);
    expect(await verifier.matches(file, asset), isFalse);
  });
}
