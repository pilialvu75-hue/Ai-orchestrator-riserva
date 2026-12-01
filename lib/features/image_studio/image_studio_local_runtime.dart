import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_orchestrator/features/image_studio/image_studio_engine.dart';
import 'package:path/path.dart' as p;

/// Optional desktop runtime. Invokes a user-selected upstream sd-cli binary
/// directly, with no shell, HTTP server or network request by the adapter.
class ImageStudioLocalRuntime {
  static bool _running = false;
  Process? _process;
  bool _closed = false;

  static bool get supported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  static List<String> arguments({
    required String model,
    required String output,
    required String prompt,
    required String negativePrompt,
    required int width,
    required int height,
    required double strength,
    String? source,
    String? mask,
    int seed = -1,
    int steps = 20,
  }) {
    if (prompt.trim().isEmpty || width < 64 || height < 64 ||
        width > 2048 || height > 2048 || width % 8 != 0 ||
        height % 8 != 0 || !strength.isFinite || strength < 0 ||
        strength > 1 || steps < 1 || steps > 100 || (mask != null && source == null)) {
      throw const FormatException('Invalid local image parameters');
    }
    return [
      '-m', model, '-p', prompt, '-n', negativePrompt,
      '-W', '$width', '-H', '$height', '--steps', '$steps',
      '--seed', '$seed', '-o', output,
      if (source != null) ...['-i', source, '--strength', '$strength'],
      if (mask != null) ...['--mask', mask],
    ];
  }

  Future<Uint8List> generate({
    required String executable,
    required String model,
    required String prompt,
    required String negativePrompt,
    required bool photographic,
    required int width,
    required int height,
    required double strength,
    Uint8List? source,
    Uint8List? mask,
    int seed = -1,
    int steps = 20,
  }) async {
    if (!supported || _closed) throw StateError('Desktop runtime unavailable');
    if (_running) throw StateError('Another local image job is running');
    _running = true;
    Directory? workspace;
    try {
      final bin = File(executable);
      final modelFile = File(model);
      if (!p.isAbsolute(executable) || !p.isAbsolute(model) ||
          !['sd-cli', 'sd-cli.exe'].contains(p.basename(executable).toLowerCase()) ||
          !['.safetensors', '.gguf'].contains(p.extension(model).toLowerCase()) ||
          !await bin.exists() || !await modelFile.exists()) {
        throw StateError('Select a trusted sd-cli executable and a compatible full model');
      }
      workspace = await Directory.systemTemp.createTemp('aivexus_image_');
      Future<String?> materialize(Uint8List? bytes, String name) async {
        if (bytes == null) return null;
        if (bytes.length > ImageStudioEngine.maxImageBytes) {
          throw const FormatException('Image exceeds memory budget');
        }
        final ext = ImageStudioEngine.extension(bytes);
        final file = File(p.join(workspace!.path, '$name.$ext'));
        await file.writeAsBytes(bytes, flush: true);
        return file.path;
      }

      final input = await materialize(source, 'source');
      final selection = await materialize(mask, 'mask');
      final output = File(p.join(workspace.path, 'result.png'));
      final args = arguments(
        model: model, output: output.path,
        prompt: photographic ? ImageStudioPhotoProfile.positive(
            prompt, editing: source != null) : prompt,
        negativePrompt: photographic
            ? ImageStudioPhotoProfile.negative(negativePrompt) : negativePrompt,
        width: width, height: height, strength: strength,
        source: input, mask: selection, seed: seed, steps: steps,
      );
      if (_closed) throw StateError('Image operation cancelled');
      final process = await Process.start(executable, args,
          workingDirectory: bin.parent.path, runInShell: false);
      _process = process;
      if (_closed) process.kill();
      // Drain both streams without storing prompts or native logs.
      final stdout = process.stdout.drain<void>();
      final stderr = process.stderr.drain<void>();
      final code = await process.exitCode.timeout(const Duration(minutes: 15),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          throw TimeoutException('Local image generation timed out');
        });
      await Future.wait([stdout, stderr]);
      if (code != 0 || !await output.exists()) {
        throw StateError('Local image runtime exited with code $code');
      }
      if (await output.length() > ImageStudioEngine.maxImageBytes) {
        throw const FormatException('Image exceeds memory budget');
      }
      final bytes = await output.readAsBytes();
      ImageStudioEngine.extension(bytes);
      return bytes;
    } finally {
      final process = _process;
      if (process != null) {
        process.kill();
        await process.exitCode.timeout(const Duration(seconds: 5),
            onTimeout: () => -1);
      }
      _process = null;
      if (workspace != null) {
        try {
          await workspace.delete(recursive: true);
        } on FileSystemException {
          // A crashed native runtime may still hold a file open.
        }
      }
      _running = false;
    }
  }

  void close() {
    _closed = true;
    _process?.kill();
  }
}
