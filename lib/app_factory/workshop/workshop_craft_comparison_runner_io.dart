import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'workshop_craft_audit_intake.dart';
import 'workshop_craft_comparison.dart';

bool get craftComparisonAvailable =>
    Platform.isWindows || Platform.isLinux || Platform.isMacOS;

const _maxOutput = 4 * 1024 * 1024;
bool _running = false;

/// Only invoked by explicit owner action, never by a model or automatic repair.
/// No shell, download, persistent server, or inherited API-key environment.
/// An installed CLI is executable code trusted by the owner, not a sandbox.
Future<WorkshopCraftComparison> runCraftComparison({
  required String executable,
  required String olderPath,
  required String newerPath,
}) async {
  if (!craftComparisonAvailable || _running) {
    throw StateError('Craft comparison unavailable or already running.');
  }
  _running = true;
  Process? process;
  Directory? scratch;
  try {
    final expectedName =
        Platform.isWindows ? 'craft-anything-cli.exe' : 'craft-anything-cli';
    if (!p.isAbsolute(executable) ||
        p.basename(executable).toLowerCase() != expectedName ||
        !await File(executable).exists()) {
      throw const FormatException('Select the installed Craft CLI executable.');
    }
    final temporary = await Directory.systemTemp.createTemp('aivexus-craft-');
    scratch = temporary;
    final snapshots = <String>[];
    for (final path in [olderPath, newerPath]) {
      if (!p.isAbsolute(path) || p.extension(path).toLowerCase() != '.json') {
        throw const FormatException('Select local JSON exports.');
      }
      final file = File(path);
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size > WorkshopCraftAuditIntake.maxBytes) {
        throw const FormatException('Invalid or oversized evidence export.');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.openRead()) {
        if (chunk.length > WorkshopCraftAuditIntake.maxBytes - bytes.length) {
          throw const FormatException('Evidence export exceeds size limit.');
        }
        bytes.add(chunk);
      }
      final data = bytes.takeBytes();
      WorkshopCraftAuditIntake.inspect(data);
      final snapshot = File(p.join(temporary.path, 'bundle-${snapshots.length}.json'));
      await snapshot.writeAsBytes(data, flush: true);
      snapshots.add(snapshot.path);
    }
    final environment = <String, String>{
      for (final key in [
        'SystemRoot', 'WINDIR', 'USERPROFILE', 'HOME', 'APPDATA',
        'LOCALAPPDATA', 'XDG_CONFIG_HOME', 'TEMP', 'TMP', 'TMPDIR',
      ])
        if (Platform.environment.containsKey(key))
          key: Platform.environment[key]!,
    };
    final child = await Process.start(
      executable,
      WorkshopCraftComparison.arguments(snapshots[0], snapshots[1]),
      runInShell: false,
      includeParentEnvironment: false,
      environment: environment,
      workingDirectory: p.dirname(executable),
    );
    process = child;
    final output = BytesBuilder(copy: false);
    var stderrLength = 0;
    var exceeded = false;
    Future<void> readOutput() async {
      await for (final chunk in child.stdout) {
        if (chunk.length > _maxOutput - output.length) {
          exceeded = true;
          child.kill();
        } else if (!exceeded) {
          output.add(chunk);
        }
      }
    }

    Future<void> drainErrors() async {
      await for (final chunk in child.stderr) {
        if (chunk.length > _maxOutput - stderrLength) {
          exceeded = true;
          child.kill();
        } else {
          stderrLength += chunk.length;
        }
      }
    }

    await Future.wait<void>([
      readOutput(),
      drainErrors(),
      child.exitCode.then<void>((code) {
        if (code != 0) throw StateError('Craft comparison failed.');
      }),
    ]).timeout(const Duration(seconds: 45));
    // Keep the result local; never persist stdout or stderr.
    if (exceeded) {
      throw const FormatException('Craft comparison output exceeds limit.');
    }
    return WorkshopCraftComparison.parse(output.takeBytes());
  } finally {
    process?.kill();
    try {
      if (scratch != null) await scratch.delete(recursive: true);
    } on FileSystemException {
      // The CLI might still have an open file on a cancelled Windows run.
      // No source files were modified.
    } finally {
      _running = false;
    }
  }
}
