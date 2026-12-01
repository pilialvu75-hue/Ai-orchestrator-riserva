import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class ImageStudioInstallation {
  const ImageStudioInstallation(this.executable, this.model, {this.cpuExecutable});
  final String executable;
  final String model;
  final String? cpuExecutable;
}

/// Optional, explicitly requested Windows x64 bootstrap. No paid endpoints,
/// no uploads, no PATH changes, and no unsigned/unhashed archive extraction.
/// Runtime digest comes from the official GitHub release API.
class ImageStudioSetup {
  ImageStudioSetup({Directory? managedRoot}) : _managedRoot = managedRoot;
  final Directory? _managedRoot;
  static const release = 'master-1163-0915ceb';
  static const asset = 'sd-master-0915ceb-bin-win-cpu-x64.zip';
  static const vulkanAsset = 'sd-master-0915ceb-bin-win-vulkan-x64.zip';
  static const modelName = 'v1-5-pruned-emaonly-fp16.safetensors';
  static const modelHash =
      'e9476a13728cd75d8279f6ec8bad753a66a1957ca375a1464dc63b37db6e3916';
  static const modelUrl =
      'https://huggingface.co/Comfy-Org/stable-diffusion-1.5/resolve/'
      'ce8e3e3657a9b767b33fc0171ff91fb04aed1b2f/$modelName';
  static const _maxArchive = 64 * 1024 * 1024;
  static const _maxModel = 3 * 1024 * 1024 * 1024;
  static bool _installing = false;
  final HttpClient _client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  bool _closed = false;

  static bool get supported => Platform.isWindows &&
      (Platform.environment['PROCESSOR_ARCHITEW6432'] ??
       Platform.environment['PROCESSOR_ARCHITECTURE'] ?? '').toUpperCase() == 'AMD64';

  Future<Directory> _root() async => _managedRoot ?? Directory(p.join(
    (await getApplicationSupportDirectory()).path, 'image_studio', release));

  /// No network: the installer writes the marker only after verification
  /// and extraction. Resolve paths beneath the managed directory.
  Future<ImageStudioInstallation?> discover() async {
    if (!supported) return null;
    final root = await _root();
    final marker = File(p.join(root.path, 'ready.json'));
    if (!await marker.exists()) return null;
    try {
      final data = jsonDecode(await marker.readAsString()) as Map;
      final relative = data['executable'];
      if (relative is! String || !safeArchivePath(relative) ||
          p.posix.basename(relative.replaceAll('\\', '/')).toLowerCase() != 'sd-cli.exe') return null;
      final bin = File(p.join(root.path, 'runtime', relative));
      final model = File(p.join(root.path, modelName));
      if (!await bin.exists() || !await model.exists() ||
          await model.length() != data['modelBytes'] ||
          await bin.length() != data['executableBytes']) return null;
      final gpuRelative = data['gpuExecutable'];
      if (gpuRelative is String && safeArchivePath(gpuRelative) &&
          p.posix.basename(gpuRelative.replaceAll('\\', '/')).toLowerCase() == 'sd-cli.exe' &&
          _vulkanLoaderAvailable) {
        final gpu = File(p.join(root.path, 'vulkan', gpuRelative));
        if (await gpu.exists() && await gpu.length() == data['gpuExecutableBytes']) {
          return ImageStudioInstallation(gpu.path, model.path, cpuExecutable: bin.path);
        }
      }
      return ImageStudioInstallation(bin.path, model.path, cpuExecutable: bin.path);
    } catch (_) {
      return null;
    }
  }

  static bool safeArchivePath(String name) {
    final normalized = name.replaceAll('\\', '/');
    final parts = normalized.replaceFirst(RegExp(r'/
    return name.isNotEmpty && !name.startsWith('/') &&
        !name.startsWith('\\') && !name.contains(':') &&
        !parts.any((part) => part.isEmpty || part == '..' || part == '.' ||
            part.endsWith('.') || part.endsWith(' ') ||
            RegExp(r'[<>"|?*\x00-\x1f]').hasMatch(part) ||
            RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
                caseSensitive: false).hasMatch(part));
  }

  static bool allowedHost(Uri url) {
    final host = url.host.toLowerCase();
    return url.scheme == 'https' && url.userInfo.isEmpty &&
        (host == 'api.github.com' || host == 'github.com' ||
         host.endsWith('.githubusercontent.com') ||
         host == 'huggingface.co' || host.endsWith('.huggingface.co') ||
         host.endsWith('.hf.co'));
  }

  Future<HttpClientResponse> _get(Uri url) async {
    for (var i = 0; i < 8; i++) {
      if (_closed) throw StateError('Setup cancelled');
      if (!allowedHost(url)) throw const FormatException('Untrusted download host');
      final req = await _client.getUrl(url);
      req.followRedirects = false;
      req.headers.set('User-Agent', 'AIVEXUS-Image-Studio');
      final response = await req.close().timeout(const Duration(seconds: 30));
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final next = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (next == null) throw StateError('Download redirect missing location');
        url = url.resolve(next);
        continue;
      }
      if (response.statusCode != 200) {
        await response.listen((_) {}).cancel();
        throw StateError('Download HTTP ${response.statusCode}');
      }
      return response;
    }
    throw StateError('Too many download redirects');
  }

  Future<Map> _releaseAsset(String selectedAsset) async {
    final response = await _get(Uri.parse(
      'https://api.github.com/repos/leejet/stable-diffusion.cpp/releases/tags/$release'));
    final buffer = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 30))) {
      if (buffer.length + chunk.length > 1024 * 1024) {
        throw const FormatException('Release metadata too large');
      }
      buffer.addAll(chunk);
    }
    final data = jsonDecode(utf8.decode(buffer)) as Map;
    if (data['tag_name'] != release || data['draft'] == true) {
      throw const FormatException('Unexpected upstream release');
    }
    final entries = (data['assets'] as List).whereType<Map>()
        .where((a) => a['name'] == selectedAsset).toList();
    if (entries.length != 1) throw StateError('Runtime asset unavailable');
    final entry = entries.single;
    final digest = entry['digest'];
    if (digest is! String || !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('Official runtime checksum unavailable');
    }
    final expectedUrl =
        'https://github.com/leejet/stable-diffusion.cpp/releases/download/$release/$selectedAsset';
    if (entry['browser_download_url'] != expectedUrl) {
      throw const FormatException('Unexpected runtime URL');
    }
    return entry;
  }

  Future<void> _download({
    required Uri url, required File target, required String hash,
    required int maxBytes, required void Function(int, int?) progress,
    int? exactSize,
  }) async {
    final response = await _get(url);
    final total = response.contentLength;
    if (total > maxBytes || (exactSize != null && total >= 0 && total != exactSize)) {
      await response.listen((_) {}).cancel();
      throw const FormatException('Unexpected download size');
    }
    final output = target.openWrite();
    var count = 0;
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 90))) {
        if (_closed) throw StateError('Setup cancelled');
        count += chunk.length;
        if (count > maxBytes) throw const FormatException('Download too large');
        output.add(chunk);
        // Flush periodically to keep the stream bounded.
        await output.flush();
        progress(count, total < 0 ? exactSize : total);
      }
    } finally {
      await output.close();
    }
    if (count == 0 || (total >= 0 && total != count) ||
        (exactSize != null && exactSize != count)) {
      throw const FormatException('Incomplete download');
    }
    final actual = await sha256.bind(target.openRead()).first;
    if (actual.toString() != hash) {
      throw const FormatException('Download SHA-256 mismatch');
    }
  }

  static String extractRuntime(String zipPath, String destination) {
    final input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeBuffer(input);
      final seen = <String>{};
      var bytes = 0;
      final executablePaths = <String>[];
      for (final entry in archive.files) {
        if (!safeArchivePath(entry.name) || entry.isSymbolicLink) {
          throw const FormatException('Unsafe archive entry');
        }
        final name = entry.name.replaceAll('\\', '/').replaceFirst(RegExp(r'/
        if (!seen.add(name.toLowerCase())) {
          throw const FormatException('Duplicate archive entry');
        }
        bytes += entry.size;
        if (bytes > 256 * 1024 * 1024 || archive.files.length > 1000) {
          throw const FormatException('Runtime archive exceeds budget');
        }
        if (entry.isFile && p.posix.basename(name).toLowerCase() == 'sd-cli.exe') {
          executablePaths.add(name);
        }
      }
      if (executablePaths.length != 1) {
        throw const FormatException('Expected exactly one sd-cli.exe');
      }
      for (final entry in archive.files) {
        final name = entry.name.replaceAll('\\', '/');
        final target = p.joinAll([destination, ...name.split('/')]);
        if (!entry.isFile) {
          Directory(target).createSync(recursive: true);
          continue;
        }
        File(target).parent.createSync(recursive: true);
        final output = OutputFileStream(target);
        try {
          entry.writeContent(output);
        } finally {
          output.close();
        }
      }
      return executablePaths.single;
    } finally {
      input.close();
    }
  }

  static bool get _vulkanLoaderAvailable {
    final system = Platform.environment['SystemRoot'];
    return Platform.isWindows && system != null &&
        File(p.join(system, 'System32', 'vulkan-1.dll')).existsSync();
  }

  /// Probe only a checksum-verified upstream executable. No model or prompt is
  /// loaded. A missing loader/device or failed probe keeps the CPU baseline.
  static Future<bool> probeVulkan(String executable) async {
    Process? process;
    try {
      process = await Process.start(executable, ['--list-devices'],
          workingDirectory: File(executable).parent.path, runInShell: false);
      final output = <int>[];
      Future<void> read(Stream<List<int>> stream) async {
        await for (final chunk in stream) {
          if (output.length < 65536) {
            output.addAll(chunk.take(65536 - output.length));
          }
        }
      }
      final streams = Future.wait([read(process.stdout), read(process.stderr)]);
      final code = await process.exitCode.timeout(const Duration(seconds: 15),
        onTimeout: () {
          process?.kill();
          return -1;
        });
      await streams.timeout(const Duration(seconds: 5));
      return code == 0 && RegExp(r'\bvulkan[0-9]+\b', caseSensitive: false)
          .hasMatch(utf8.decode(output, allowMalformed: true));
    } catch (_) {
      return false;
    } finally {
      process?.kill();
    }
  }

  Future<ImageStudioInstallation> install(
    void Function(String phase, int received, int? total) progress, {
    bool preferGpu = true,
  }) async {
    if (!supported) throw StateError('Managed setup currently requires Windows x64');
    if (_installing || _closed) throw StateError('Image setup already running or closed');
    _installing = true;
    Directory? stage;
    try {
      final previous = await discover();
      if (previous != null) return previous;
      final root = await _root();
      if (await root.exists()) {
        throw StateError('Managed directory already exists; repair manually');
      }
      await root.parent.create(recursive: true);
      stage = await root.parent.createTemp('setup-');
      final entry = await _releaseAsset(asset);
      final zip = File(p.join(stage.path, 'runtime.zip'));
      await _download(
        url: Uri.parse(entry['browser_download_url'] as String),
        target: zip, hash: (entry['digest'] as String).substring(7),
        maxBytes: _maxArchive, exactSize: entry['size'] as int,
        progress: (n, total) => progress('runtime', n, total),
      );
      final destination = p.join(stage.path, 'runtime');
      await Directory(destination).create();
      final zipPath = zip.path;
      progress('extract', 0, null);
      final relative = await Isolate.run(() => extractRuntime(zipPath, destination));
      if (_closed) throw StateError('Setup cancelled');
      await zip.delete();
      String? gpuRelative;
      if (preferGpu && _vulkanLoaderAvailable && !_closed) {
        final gpuEntry = await _releaseAsset(vulkanAsset);
        final gpuZip = File(p.join(stage.path, 'vulkan.zip'));
        await _download(
          url: Uri.parse(gpuEntry['browser_download_url'] as String),
          target: gpuZip, hash: (gpuEntry['digest'] as String).substring(7),
          maxBytes: _maxArchive, exactSize: gpuEntry['size'] as int,
          progress: (n, total) => progress('gpu', n, total),
        );
        final gpuDestination = p.join(stage.path, 'vulkan');
        await Directory(gpuDestination).create();
        final gpuZipPath = gpuZip.path;
        progress('extract', 0, null);
        final candidate = await Isolate.run(() => extractRuntime(gpuZipPath, gpuDestination));
        await gpuZip.delete();
        if (await probeVulkan(p.join(gpuDestination, candidate))) {
          gpuRelative = candidate;
        } else {
          await Directory(gpuDestination).delete(recursive: true);
        }
      }
      if (_closed) throw StateError('Setup cancelled');
      final model = File(p.join(stage.path, modelName));
      await _download(url: Uri.parse(modelUrl), target: model, hash: modelHash,
        maxBytes: _maxModel, progress: (n, total) => progress('model', n, total));
      if (_closed) throw StateError('Setup cancelled');
      final exe = File(p.join(destination, relative));
      final marker = File(p.join(stage.path, 'ready.json'));
      await marker.writeAsString(jsonEncode({
        'executable': relative,
        'executableBytes': await exe.length(),
        'modelBytes': await model.length(),
        if (gpuRelative != null) ...{
          'gpuExecutable': gpuRelative,
          'gpuExecutableBytes': await File(p.join(stage.path, 'vulkan', gpuRelative)).length(),
        },
      }), flush: true);
      // Do not replace an existing valid installation or delete user files.
      if (await root.exists()) {
        throw StateError('Managed directory already exists; repair manually');
      }
      await stage.rename(root.path);
      stage = null;
      final cpu = p.join(root.path, 'runtime', relative);
      return ImageStudioInstallation(
        gpuRelative == null ? cpu : p.join(root.path, 'vulkan', gpuRelative),
        p.join(root.path, modelName), cpuExecutable: cpu);
    } finally {
      try {
        if (stage != null && await stage.exists()) await stage.delete(recursive: true);
      } finally {
        _installing = false;
      }
    }
  }

  void close() {
    _closed = true;
    _client.close(force: true);
  }
}
), '').split('/');
    return name.isNotEmpty && !name.startsWith('/') &&
        !name.startsWith('\\') && !name.contains(':') &&
        !parts.any((part) => part == '..' || part == '.' ||
            part.endsWith('.') || part.endsWith(' ') ||
            RegExp(r'[<>"|?*\x00-\x1f]').hasMatch(part) ||
            RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
                caseSensitive: false).hasMatch(part));
  }

  static bool allowedHost(Uri url) {
    final host = url.host.toLowerCase();
    return url.scheme == 'https' && url.userInfo.isEmpty &&
        (host == 'api.github.com' || host == 'github.com' ||
         host.endsWith('.githubusercontent.com') ||
         host == 'huggingface.co' || host.endsWith('.huggingface.co') ||
         host.endsWith('.hf.co'));
  }

  Future<HttpClientResponse> _get(Uri url) async {
    for (var i = 0; i < 8; i++) {
      if (_closed) throw StateError('Setup cancelled');
      if (!allowedHost(url)) throw const FormatException('Untrusted download host');
      final req = await _client.getUrl(url);
      req.followRedirects = false;
      req.headers.set('User-Agent', 'AIVEXUS-Image-Studio');
      final response = await req.close().timeout(const Duration(seconds: 30));
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final next = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (next == null) throw StateError('Download redirect missing location');
        url = url.resolve(next);
        continue;
      }
      if (response.statusCode != 200) {
        await response.listen((_) {}).cancel();
        throw StateError('Download HTTP ${response.statusCode}');
      }
      return response;
    }
    throw StateError('Too many download redirects');
  }

  Future<Map> _releaseAsset() async {
    final response = await _get(Uri.parse(
      'https://api.github.com/repos/leejet/stable-diffusion.cpp/releases/tags/$release'));
    final buffer = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 30))) {
      if (buffer.length + chunk.length > 1024 * 1024) {
        throw const FormatException('Release metadata too large');
      }
      buffer.addAll(chunk);
    }
    final data = jsonDecode(utf8.decode(buffer)) as Map;
    if (data['tag_name'] != release || data['draft'] == true) {
      throw const FormatException('Unexpected upstream release');
    }
    final entries = (data['assets'] as List).whereType<Map>()
        .where((a) => a['name'] == asset).toList();
    if (entries.length != 1) throw StateError('Runtime asset unavailable');
    final entry = entries.single;
    final digest = entry['digest'];
    if (digest is! String || !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('Official runtime checksum unavailable');
    }
    final expectedUrl =
        'https://github.com/leejet/stable-diffusion.cpp/releases/download/$release/$asset';
    if (entry['browser_download_url'] != expectedUrl) {
      throw const FormatException('Unexpected runtime URL');
    }
    return entry;
  }

  Future<void> _download({
    required Uri url, required File target, required String hash,
    required int maxBytes, required void Function(int, int?) progress,
    int? exactSize,
  }) async {
    final response = await _get(url);
    final total = response.contentLength;
    if (total > maxBytes || (exactSize != null && total >= 0 && total != exactSize)) {
      await response.listen((_) {}).cancel();
      throw const FormatException('Unexpected download size');
    }
    final output = target.openWrite();
    var count = 0;
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 90))) {
        if (_closed) throw StateError('Setup cancelled');
        count += chunk.length;
        if (count > maxBytes) throw const FormatException('Download too large');
        output.add(chunk);
        // Flush periodically to keep the stream bounded.
        await output.flush();
        progress(count, total < 0 ? exactSize : total);
      }
    } finally {
      await output.close();
    }
    if (count == 0 || (total >= 0 && total != count) ||
        (exactSize != null && exactSize != count)) {
      throw const FormatException('Incomplete download');
    }
    final actual = await sha256.bind(target.openRead()).first;
    if (actual.toString() != hash) {
      throw const FormatException('Download SHA-256 mismatch');
    }
  }

  static String extractRuntime(String zipPath, String destination) {
    final input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeBuffer(input);
      final seen = <String>{};
      var bytes = 0;
      final executablePaths = <String>[];
      for (final entry in archive.files) {
        if (!safeArchivePath(entry.name) || entry.isSymbolicLink) {
          throw const FormatException('Unsafe archive entry');
        }
        final name = entry.name.replaceAll('\\', '/');
        if (!seen.add(name.toLowerCase())) {
          throw const FormatException('Duplicate archive entry');
        }
        bytes += entry.size;
        if (bytes > 256 * 1024 * 1024 || archive.files.length > 1000) {
          throw const FormatException('Runtime archive exceeds budget');
        }
        if (entry.isFile && p.posix.basename(name).toLowerCase() == 'sd-cli.exe') {
          executablePaths.add(name);
        }
      }
      if (executablePaths.length != 1) {
        throw const FormatException('Expected exactly one sd-cli.exe');
      }
      for (final entry in archive.files) {
        final name = entry.name.replaceAll('\\', '/');
        final target = p.joinAll([destination, ...name.split('/')]);
        if (!entry.isFile) {
          Directory(target).createSync(recursive: true);
          continue;
        }
        File(target).parent.createSync(recursive: true);
        final output = OutputFileStream(target);
        try {
          entry.writeContent(output);
        } finally {
          output.close();
        }
      }
      return executablePaths.single;
    } finally {
      input.close();
    }
  }

  Future<ImageStudioInstallation> install(
    void Function(String phase, int received, int? total) progress,
  ) async {
    if (!supported) throw StateError('Managed setup currently requires Windows x64');
    if (_installing || _closed) throw StateError('Image setup already running or closed');
    _installing = true;
    Directory? stage;
    try {
      final previous = await discover();
      if (previous != null) return previous;
      final root = await _root();
      if (await root.exists()) {
        throw StateError('Managed directory already exists; repair manually');
      }
      await root.parent.create(recursive: true);
      stage = await root.parent.createTemp('setup-');
      final entry = await _releaseAsset();
      final zip = File(p.join(stage.path, 'runtime.zip'));
      await _download(
        url: Uri.parse(entry['browser_download_url'] as String),
        target: zip, hash: (entry['digest'] as String).substring(7),
        maxBytes: _maxArchive, exactSize: entry['size'] as int,
        progress: (n, total) => progress('runtime', n, total),
      );
      final destination = p.join(stage.path, 'runtime');
      await Directory(destination).create();
      final zipPath = zip.path;
      progress('extract', 0, null);
      final relative = await Isolate.run(() => extractRuntime(zipPath, destination));
      if (_closed) throw StateError('Setup cancelled');
      await zip.delete();
      final model = File(p.join(stage.path, modelName));
      await _download(url: Uri.parse(modelUrl), target: model, hash: modelHash,
        maxBytes: _maxModel, progress: (n, total) => progress('model', n, total));
      if (_closed) throw StateError('Setup cancelled');
      final exe = File(p.join(destination, relative));
      final marker = File(p.join(stage.path, 'ready.json'));
      await marker.writeAsString(jsonEncode({
        'executable': relative,
        'executableBytes': await exe.length(),
        'modelBytes': await model.length(),
      }), flush: true);
      // Do not replace an existing valid installation or delete user files.
      if (await root.exists()) {
        throw StateError('Managed directory already exists; repair manually');
      }
      await stage.rename(root.path);
      stage = null;
      return ImageStudioInstallation(
        p.join(root.path, 'runtime', relative), p.join(root.path, modelName));
    } finally {
      try {
        if (stage != null && await stage.exists()) await stage.delete(recursive: true);
      } finally {
        _installing = false;
      }
    }
  }

  void close() {
    _closed = true;
    _client.close(force: true);
  }
}
), '');
        if (!seen.add(name.toLowerCase())) {
          throw const FormatException('Duplicate archive entry');
        }
        bytes += entry.size;
        if (bytes > 256 * 1024 * 1024 || archive.files.length > 1000) {
          throw const FormatException('Runtime archive exceeds budget');
        }
        if (entry.isFile && p.posix.basename(name).toLowerCase() == 'sd-cli.exe') {
          executablePaths.add(name);
        }
      }
      if (executablePaths.length != 1) {
        throw const FormatException('Expected exactly one sd-cli.exe');
      }
      for (final entry in archive.files) {
        final name = entry.name.replaceAll('\\', '/');
        final target = p.joinAll([destination, ...name.split('/')]);
        if (!entry.isFile) {
          Directory(target).createSync(recursive: true);
          continue;
        }
        File(target).parent.createSync(recursive: true);
        final output = OutputFileStream(target);
        try {
          entry.writeContent(output);
        } finally {
          output.close();
        }
      }
      return executablePaths.single;
    } finally {
      input.close();
    }
  }

  Future<ImageStudioInstallation> install(
    void Function(String phase, int received, int? total) progress,
  ) async {
    if (!supported) throw StateError('Managed setup currently requires Windows x64');
    if (_installing || _closed) throw StateError('Image setup already running or closed');
    _installing = true;
    Directory? stage;
    try {
      final previous = await discover();
      if (previous != null) return previous;
      final root = await _root();
      if (await root.exists()) {
        throw StateError('Managed directory already exists; repair manually');
      }
      await root.parent.create(recursive: true);
      stage = await root.parent.createTemp('setup-');
      final entry = await _releaseAsset();
      final zip = File(p.join(stage.path, 'runtime.zip'));
      await _download(
        url: Uri.parse(entry['browser_download_url'] as String),
        target: zip, hash: (entry['digest'] as String).substring(7),
        maxBytes: _maxArchive, exactSize: entry['size'] as int,
        progress: (n, total) => progress('runtime', n, total),
      );
      final destination = p.join(stage.path, 'runtime');
      await Directory(destination).create();
      final zipPath = zip.path;
      progress('extract', 0, null);
      final relative = await Isolate.run(() => extractRuntime(zipPath, destination));
      if (_closed) throw StateError('Setup cancelled');
      await zip.delete();
      final model = File(p.join(stage.path, modelName));
      await _download(url: Uri.parse(modelUrl), target: model, hash: modelHash,
        maxBytes: _maxModel, progress: (n, total) => progress('model', n, total));
      if (_closed) throw StateError('Setup cancelled');
      final exe = File(p.join(destination, relative));
      final marker = File(p.join(stage.path, 'ready.json'));
      await marker.writeAsString(jsonEncode({
        'executable': relative,
        'executableBytes': await exe.length(),
        'modelBytes': await model.length(),
      }), flush: true);
      // Do not replace an existing valid installation or delete user files.
      if (await root.exists()) {
        throw StateError('Managed directory already exists; repair manually');
      }
      await stage.rename(root.path);
      stage = null;
      return ImageStudioInstallation(
        p.join(root.path, 'runtime', relative), p.join(root.path, modelName));
    } finally {
      try {
        if (stage != null && await stage.exists()) await stage.delete(recursive: true);
      } finally {
        _installing = false;
      }
    }
  }

  void close() {
    _closed = true;
    _client.close(force: true);
  }
}
), '').split('/');
    return name.isNotEmpty && !name.startsWith('/') &&
        !name.startsWith('\\') && !name.contains(':') &&
        !parts.any((part) => part == '..' || part == '.' ||
            part.endsWith('.') || part.endsWith(' ') ||
            RegExp(r'[<>"|?*\x00-\x1f]').hasMatch(part) ||
            RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
                caseSensitive: false).hasMatch(part));
  }

  static bool allowedHost(Uri url) {
    final host = url.host.toLowerCase();
    return url.scheme == 'https' && url.userInfo.isEmpty &&
        (host == 'api.github.com' || host == 'github.com' ||
         host.endsWith('.githubusercontent.com') ||
         host == 'huggingface.co' || host.endsWith('.huggingface.co') ||
         host.endsWith('.hf.co'));
  }

  Future<HttpClientResponse> _get(Uri url) async {
    for (var i = 0; i < 8; i++) {
      if (_closed) throw StateError('Setup cancelled');
      if (!allowedHost(url)) throw const FormatException('Untrusted download host');
      final req = await _client.getUrl(url);
      req.followRedirects = false;
      req.headers.set('User-Agent', 'AIVEXUS-Image-Studio');
      final response = await req.close().timeout(const Duration(seconds: 30));
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final next = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (next == null) throw StateError('Download redirect missing location');
        url = url.resolve(next);
        continue;
      }
      if (response.statusCode != 200) {
        await response.listen((_) {}).cancel();
        throw StateError('Download HTTP ${response.statusCode}');
      }
      return response;
    }
    throw StateError('Too many download redirects');
  }

  Future<Map> _releaseAsset() async {
    final response = await _get(Uri.parse(
      'https://api.github.com/repos/leejet/stable-diffusion.cpp/releases/tags/$release'));
    final buffer = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 30))) {
      if (buffer.length + chunk.length > 1024 * 1024) {
        throw const FormatException('Release metadata too large');
      }
      buffer.addAll(chunk);
    }
    final data = jsonDecode(utf8.decode(buffer)) as Map;
    if (data['tag_name'] != release || data['draft'] == true) {
      throw const FormatException('Unexpected upstream release');
    }
    final entries = (data['assets'] as List).whereType<Map>()
        .where((a) => a['name'] == asset).toList();
    if (entries.length != 1) throw StateError('Runtime asset unavailable');
    final entry = entries.single;
    final digest = entry['digest'];
    if (digest is! String || !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest)) {
      throw const FormatException('Official runtime checksum unavailable');
    }
    final expectedUrl =
        'https://github.com/leejet/stable-diffusion.cpp/releases/download/$release/$asset';
    if (entry['browser_download_url'] != expectedUrl) {
      throw const FormatException('Unexpected runtime URL');
    }
    return entry;
  }

  Future<void> _download({
    required Uri url, required File target, required String hash,
    required int maxBytes, required void Function(int, int?) progress,
    int? exactSize,
  }) async {
    final response = await _get(url);
    final total = response.contentLength;
    if (total > maxBytes || (exactSize != null && total >= 0 && total != exactSize)) {
      await response.listen((_) {}).cancel();
      throw const FormatException('Unexpected download size');
    }
    final output = target.openWrite();
    var count = 0;
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 90))) {
        if (_closed) throw StateError('Setup cancelled');
        count += chunk.length;
        if (count > maxBytes) throw const FormatException('Download too large');
        output.add(chunk);
        // Flush periodically to keep the stream bounded.
        await output.flush();
        progress(count, total < 0 ? exactSize : total);
      }
    } finally {
      await output.close();
    }
    if (count == 0 || (total >= 0 && total != count) ||
        (exactSize != null && exactSize != count)) {
      throw const FormatException('Incomplete download');
    }
    final actual = await sha256.bind(target.openRead()).first;
    if (actual.toString() != hash) {
      throw const FormatException('Download SHA-256 mismatch');
    }
  }

  static String extractRuntime(String zipPath, String destination) {
    final input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeBuffer(input);
      final seen = <String>{};
      var bytes = 0;
      final executablePaths = <String>[];
      for (final entry in archive.files) {
        if (!safeArchivePath(entry.name) || entry.isSymbolicLink) {
          throw const FormatException('Unsafe archive entry');
        }
        final name = entry.name.replaceAll('\\', '/');
        if (!seen.add(name.toLowerCase())) {
          throw const FormatException('Duplicate archive entry');
        }
        bytes += entry.size;
        if (bytes > 256 * 1024 * 1024 || archive.files.length > 1000) {
          throw const FormatException('Runtime archive exceeds budget');
        }
        if (entry.isFile && p.posix.basename(name).toLowerCase() == 'sd-cli.exe') {
          executablePaths.add(name);
        }
      }
      if (executablePaths.length != 1) {
        throw const FormatException('Expected exactly one sd-cli.exe');
      }
      for (final entry in archive.files) {
        final name = entry.name.replaceAll('\\', '/');
        final target = p.joinAll([destination, ...name.split('/')]);
        if (!entry.isFile) {
          Directory(target).createSync(recursive: true);
          continue;
        }
        File(target).parent.createSync(recursive: true);
        final output = OutputFileStream(target);
        try {
          entry.writeContent(output);
        } finally {
          output.close();
        }
      }
      return executablePaths.single;
    } finally {
      input.close();
    }
  }

  Future<ImageStudioInstallation> install(
    void Function(String phase, int received, int? total) progress,
  ) async {
    if (!supported) throw StateError('Managed setup currently requires Windows x64');
    if (_installing || _closed) throw StateError('Image setup already running or closed');
    _installing = true;
    Directory? stage;
    try {
      final previous = await discover();
      if (previous != null) return previous;
      final root = await _root();
      if (await root.exists()) {
        throw StateError('Managed directory already exists; repair manually');
      }
      await root.parent.create(recursive: true);
      stage = await root.parent.createTemp('setup-');
      final entry = await _releaseAsset();
      final zip = File(p.join(stage.path, 'runtime.zip'));
      await _download(
        url: Uri.parse(entry['browser_download_url'] as String),
        target: zip, hash: (entry['digest'] as String).substring(7),
        maxBytes: _maxArchive, exactSize: entry['size'] as int,
        progress: (n, total) => progress('runtime', n, total),
      );
      final destination = p.join(stage.path, 'runtime');
      await Directory(destination).create();
      final zipPath = zip.path;
      progress('extract', 0, null);
      final relative = await Isolate.run(() => extractRuntime(zipPath, destination));
      if (_closed) throw StateError('Setup cancelled');
      await zip.delete();
      final model = File(p.join(stage.path, modelName));
      await _download(url: Uri.parse(modelUrl), target: model, hash: modelHash,
        maxBytes: _maxModel, progress: (n, total) => progress('model', n, total));
      if (_closed) throw StateError('Setup cancelled');
      final exe = File(p.join(destination, relative));
      final marker = File(p.join(stage.path, 'ready.json'));
      await marker.writeAsString(jsonEncode({
        'executable': relative,
        'executableBytes': await exe.length(),
        'modelBytes': await model.length(),
      }), flush: true);
      // Do not replace an existing valid installation or delete user files.
      if (await root.exists()) {
        throw StateError('Managed directory already exists; repair manually');
      }
      await stage.rename(root.path);
      stage = null;
      return ImageStudioInstallation(
        p.join(root.path, 'runtime', relative), p.join(root.path, modelName));
    } finally {
      try {
        if (stage != null && await stage.exists()) await stage.delete(recursive: true);
      } finally {
        _installing = false;
      }
    }
  }

  void close() {
    _closed = true;
    _client.close(force: true);
  }
}
