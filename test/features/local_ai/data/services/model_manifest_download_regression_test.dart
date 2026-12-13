import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/core/runtime/inference/qwen3_vl_reference.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/download_integrity.dart';

void main() {
  group('bundled model manifest download regressions', () {
    late Map<String, dynamic> manifest;

    setUpAll(() async {
      final raw = await File('assets/models/manifest.json').readAsString();
      manifest = jsonDecode(raw) as Map<String, dynamic>;
    });

    test('Qwen3-VL reference assets share a pinned revision and exact LFS sizes', () {
      final entry = manifest[Qwen3VlReference.modelId] as Map<String, dynamic>;
      final companion = entry['projector'] as Map<String, dynamic>;
      expect(entry['platformTarget'], isNull,
          reason: 'Shared Downloads entry; S24 is the first qualification target only.');
      for (final pair in [(entry, Qwen3VlReference.model),
          (companion, Qwen3VlReference.projector)]) {
        expect(pair.$1['fileName'], pair.$2.fileName);
        expect(pair.$1['sizeBytes'], pair.$2.sizeBytes);
        expect(pair.$1['sha256'], pair.$2.sha256);
        expect(pair.$1['downloadUrl'], pair.$2.downloadUrl);
        expect(pair.$2.downloadUrl, contains('/resolve/${Qwen3VlReference.revision}/'));
        expect(Qwen3VlReference.assetForName('${pair.$2.fileName}.part'), same(pair.$2));
      }
      expect(Qwen3VlReference.model.sizeBytes + Qwen3VlReference.projector.sizeBytes,
          Qwen3VlReference.totalBytes);
      expect(Qwen3VlReference.isProjectorName(Qwen3VlReference.projector.fileName), isTrue);
      expect(Qwen3VlReference.isProjectorName(Qwen3VlReference.model.fileName), isFalse);
      expect(manifest.values.whereType<Map<String, dynamic>>().any((entry) =>
          entry['fileName'] == Qwen3VlReference.projector.fileName), isFalse);
    });

    test('paired acquisition never starts projector after cancellation', () async {
      final calls = <Qwen3VlReferenceAsset>[];
      var cancelled = false;
      await expectLater(Qwen3VlReference.downloadPair<int>(
        checkActive: () { if (cancelled) throw StateError('cancelled'); },
        download: (asset) async {
          calls.add(asset);
          cancelled = true;
          return 1;
        },
      ), throwsStateError);
      expect(calls, [Qwen3VlReference.model]);
    });

    test('paired acquisition never publishes a failed projector', () async {
      final calls = <Qwen3VlReferenceAsset>[];
      await expectLater(Qwen3VlReference.downloadPair<int>(
        checkActive: () {},
        download: (asset) async {
          calls.add(asset);
          if (asset == Qwen3VlReference.projector) throw StateError('digest mismatch');
          return 1;
        },
      ), throwsStateError);
      expect(calls, [Qwen3VlReference.model, Qwen3VlReference.projector]);
    });

    test('paired acquisition returns language model only after both assets', () async {
      final calls = <Qwen3VlReferenceAsset>[];
      final result = await Qwen3VlReference.downloadPair<int>(
        checkActive: () {},
        download: (asset) async { calls.add(asset); return calls.length; },
      );
      expect(result, 1);
      expect(calls, [Qwen3VlReference.model, Qwen3VlReference.projector]);
    });

    test('Qwen3 8B points to the current Bartowski Q4_K_M object', () {
      final entry = manifest['qwen3_8b'] as Map<String, dynamic>;

      expect(entry['fileName'], 'Qwen_Qwen3-8B-Q4_K_M.gguf');
      expect(
        entry['downloadUrl'],
        'https://huggingface.co/bartowski/Qwen_Qwen3-8B-GGUF/resolve/main/Qwen_Qwen3-8B-Q4_K_M.gguf',
      );
      expect(entry['sizeBytes'], 5027784224);
    });

    test('Spark-X2.5 4B points to the official Q4_K_M download', () {
      final entry = manifest['spark_x2_5_4b'] as Map<String, dynamic>;

      expect(entry['fileName'], 'Spark-X2.5-4B-Q4_K_M.gguf');
      expect(
        entry['downloadUrl'],
        'https://huggingface.co/XHToken/Spark-X2.5-4B-GGUF/resolve/main/Spark-X2.5-4B-Q4_K_M.gguf',
      );
      expect(entry['sizeBytes'], 2600224352);
      expect(entry['platformTarget'], 'android');
      expect(entry['sizeCategory'], '4B');
    });

    test('DeepSeek Coder points to a live Q4_K_M mirror', () {
      final entry =
          manifest['deepseek_coder_6_7b_instruct'] as Map<String, dynamic>;

      expect(entry['fileName'], 'deepseek-coder-6.7b-instruct-Q4_K_M.gguf');
      expect(
        entry['downloadUrl'],
        'https://huggingface.co/second-state/Deepseek-Coder-6.7B-Instruct-GGUF/resolve/main/deepseek-coder-6.7b-instruct-Q4_K_M.gguf',
      );
      expect(entry['sizeBytes'], 4083016640);
    });

    test('complete DeepSeek V2 Q3 download is not rejected as truncated', () {
      final entry =
          manifest['deepseek_coder_v2_lite_instruct'] as Map<String, dynamic>;
      // Published Hugging Face LFS object size; the former 9.653 GB estimate
      // rejected this complete download at catalogue refresh.
      const downloadedBytes = 8126607168;
      expect(entry['fileName'], 'DeepSeek-Coder-V2-Lite-Instruct-Q3_K_M.gguf');
      expect(entry['sizeBytes'], downloadedBytes);
      expect(
        isClearlyTruncatedModel(downloadedBytes, entry['sizeBytes'] as int),
        isFalse,
      );
      expect(
        isClearlyTruncatedModel(downloadedBytes ~/ 2, entry['sizeBytes'] as int),
        isTrue,
      );
    });

    test('StarCoder2 points to a live Q4_K_M mirror', () {
      final entry = manifest['starcoder2_3b'] as Map<String, dynamic>;

      expect(entry['fileName'], 'starcoder2-3b-Q4_K_M.gguf');
      expect(
        entry['downloadUrl'],
        'https://huggingface.co/second-state/StarCoder2-3B-GGUF/resolve/main/starcoder2-3b-Q4_K_M.gguf',
      );
      expect(entry['sizeBytes'], 1848976448);
    });

    test('legacy workshop Q3 filenames are no longer selected', () {
      final fileNames = manifest.values
          .whereType<Map<String, dynamic>>()
          .map((entry) => entry['fileName'])
          .whereType<String>()
          .toList();

      expect(fileNames, isNot(contains('Qwen3-8B-Q4_K_M.gguf')));
      expect(
        fileNames,
        isNot(contains('deepseek-coder-6.7b-instruct-Q3_K_M.gguf')),
      );
      expect(fileNames, isNot(contains('starcoder2-3b-Q3_K_M.gguf')));
    });
  });
}
