import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'copilot_official_capability.dart';

/// The native installer/launcher must retain a deny-write/delete handle on
/// the exact installed image from hash check through process creation.
/// Merely checking a path then reopening it is not sufficient.
abstract interface class SealedCopilotMetadataImage {
  Stream<List<int>> get imageBytes;

  /// Launch only the held, fixed helper, with no arguments, closed stdin,
  /// no ambient credentials/PATH, and an isolated working directory. The
  /// native process must belong to a kill-on-close Windows job.
  Future<LocalCopilotMetadataProcess> startReadOnly();
  Future<void> close();
}

abstract interface class LocalCopilotMetadataProcess {
  Stream<List<int>> get stdout;
  Future<int> get exitCode;

  /// Request job shutdown/reap on every outcome; safe after normal exit.
  Future<void> close();
}

/// Windows-only launch boundary for an app-shipped comparator. The digest
/// belongs to the reviewed release package, never to an app setting or picker.
/// No product launcher or digest is registered until such a build is available.
class CopilotWindowsMetadataRunner {
  CopilotWindowsMetadataRunner({
    required this.isWindows,
    required this.releaseSha256,
    this.openSealedImage,
    this.deadline = const Duration(seconds: 8),
  });

  final bool isWindows;
  final String? releaseSha256;
  final Future<SealedCopilotMetadataImage?> Function()? openSealedImage;
  final Duration deadline;
  static const _outputLimit = 512;

  CopilotOfficialCapabilityProbe buildProbe() {
    final pin = releaseSha256;
    final open = openSealedImage;
    if (pin == null ||
        pin.length != 64 ||
        !RegExp(r'^[a-f0-9]+$').hasMatch(pin) ||
        open == null) {
      return CopilotOfficialCapabilityProbe(isWindows: isWindows);
    }
    return CopilotOfficialCapabilityProbe(
      isWindows: isWindows,
      readVerifiedComparatorOutput: () => _read(pin, open),
    );
  }

  Future<List<int>> _read(
    String pin,
    Future<SealedCopilotMetadataImage?> Function() open,
  ) async {
    SealedCopilotMetadataImage? image;
    LocalCopilotMetadataProcess? process;
    var expired = false;

    Future<List<int>> run() async {
      final opened = await open();
      if (opened == null) return const [];
      if (expired) {
        await opened.close();
        return const [];
      }
      image = opened;
      final digest = await sha256.bind(opened.imageBytes).single;
      if (expired || digest.toString() != pin) return const [];
      final child = await opened.startReadOnly();
      if (expired) {
        await child.close();
        return const [];
      }
      process = child;
      final output = BytesBuilder();
      await for (final chunk in child.stdout) {
        if (expired || chunk.length > _outputLimit - output.length) {
          return const [];
        }
        output.add(chunk);
      }
      final bytes = output.takeBytes();
      final exitCode = await child.exitCode;
      // The vetted comparator uses exit code 1 for bounded failure statuses
      // (e.g. not_authenticated); never accept catalog success on code 1.
      if (exitCode == 1) {
        const accepted = <String>[
          '{"status":"not_authenticated"}',
          '{"status":"pinned_sdk_unavailable"}',
        ];
        return accepted.contains(String.fromCharCodes(bytes).trim())
            ? bytes
            : const [];
      }
      return exitCode == 0 ? bytes : const [];
    }

    var result = const <int>[];
    var closed = true;
    try {
      result = await run().timeout(deadline);
    } on Exception {
      // Preserve the probe's closed result. Never expose native errors.
    } finally {
      expired = true;
      final child = process;
      final held = image;
      try {
        if (child != null) await child.close().timeout(deadline);
      } on Exception {
        closed = false;
      }
      try {
        if (held != null) await held.close().timeout(deadline);
      } on Exception {
        closed = false;
      }
    }
    return closed ? result : const [];
  }
}
