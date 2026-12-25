import 'dart:io';

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/storage/runtime_model_path_resolver.dart';

enum SttAssetProblem { missing, incomplete, compressedArchive, unreadable }

/// The extracted Nemotron contract, not the size of its download archive.
/// These are the existing runtime minimums, not proof of ONNX compatibility.
const sttAssetMinimumBytes = <String, int>{
  AppConstants.sttEncoderFile: 600 * 1024 * 1024,
  AppConstants.sttDecoderFile: 10 * 1024 * 1024,
  AppConstants.sttJoinerFile: 8 * 1024 * 1024,
  AppConstants.sttTokensFile: 64 * 1024,
};

class SttAssetInspection {
  const SttAssetInspection({
    required this.files,
    required this.bytes,
    required this.problems,
    required this.publicStorage,
  });

  final Map<String, File> files;
  final Map<String, int> bytes;
  final Map<String, SttAssetProblem> problems;
  final bool publicStorage;

  bool get complete => problems.isEmpty;
  // A partial bundle is not an absent bundle: the Live message must not
  // suggest a fresh installation when only companion files are missing.
  bool get allMissing => problems.length == sttAssetMinimumBytes.length &&
      problems.values.every((problem) => problem == SttAssetProblem.missing);
  bool get anyPresent => bytes.values.any((length) => length > 0);
  String get details => problems.entries.map((entry) {
    final reason = switch (entry.value) {
      SttAssetProblem.missing => 'mancante',
      SttAssetProblem.incomplete => 'incompleto',
      SttAssetProblem.compressedArchive => 'archivio compresso, non ONNX',
      SttAssetProblem.unreadable => 'non leggibile',
    };
    return '${entry.key}: $reason';
  }).join('; ');

  static Future<SttAssetInspection> resolve(
    RuntimeModelPathResolver resolver, {
    Map<String, String?> pathHints = const {},
  }) async {
    final files = <String, File>{};
    var publicStorage = false;
    for (final name in sttAssetMinimumBytes.keys) {
      final hint = pathHints[name];
      final resolution = await resolver.resolveForRead(
        fileName: name,
        privateAbsolutePathHint: hint,
      );
      files[name] = hint == null ? resolution.file : File(hint);
      if (hint == null &&
          resolution.location == RuntimeModelStorageLocation.publicDownload) {
        publicStorage = true;
      }
    }
    return inspectFiles(files, publicStorage: publicStorage);
  }

  /// A small header read rejects the old Settings bug which saved the BZip2
  /// archive as encoder.onnx. Never load/hash hundreds of MB on this path.
  static Future<SttAssetInspection> inspectFiles(
    Map<String, File> files, {bool publicStorage = false}
  ) async {
    final bytes = <String, int>{};
    final problems = <String, SttAssetProblem>{};
    for (final entry in sttAssetMinimumBytes.entries) {
      final file = files[entry.key];
      try {
        if (file == null || !await file.exists()) {
          problems[entry.key] = SttAssetProblem.missing;
          continue;
        }
        final size = await file.length();
        bytes[entry.key] = size;
        if (entry.key.endsWith('.onnx') && size >= 3) {
          final input = await file.open();
          try {
            final header = await input.read(3);
            if (header.length == 3 &&
                header[0] == 0x42 && header[1] == 0x5a && header[2] == 0x68) {
              problems[entry.key] = SttAssetProblem.compressedArchive;
              continue;
            }
          } finally {
            await input.close();
          }
        }
        if (size < entry.value) {
          problems[entry.key] = SttAssetProblem.incomplete;
        }
      } on FileSystemException {
        problems[entry.key] = SttAssetProblem.unreadable;
      }
    }
    return SttAssetInspection(
      files: files,
      bytes: bytes,
      problems: problems,
      publicStorage: publicStorage,
    );
  }
}
