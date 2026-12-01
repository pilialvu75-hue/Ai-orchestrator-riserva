import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common/sqlite_api.dart';

/// Delete only files produced by Image Studio and owned by deleted chat rows.
/// Never delete a user-imported original or follow a symbolic link.
class GeneratedChatImageCleanup {
  static List<String> candidates(Iterable<Map<String, Object?>> rows) {
    final result = <String>{};
    for (final row in rows) {
      if (row[AppConstants.colRole] != 'assistant' ||
          row[AppConstants.colProvider] != 'image-studio-local') continue;
      final id = row[AppConstants.colId];
      if (id is! String || !RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      ).hasMatch(id)) continue;
      for (final item in _attachments(row[AppConstants.colAttachments])) {
        final path = item['path'];
        if (item['id'] == id && item['type'] == 'image' && path is String &&
            p.isAbsolute(path) &&
            const ['.png', '.jpg', '.webp'].contains(p.extension(path)) &&
            p.basenameWithoutExtension(path) == id) {
          result.add(p.normalize(path));
        }
      }
    }
    return result.toList(growable: false);
  }

  static Iterable<Map> _attachments(Object? raw) sync* {
    if (raw is! String) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) yield* decoded.whereType<Map>();
    } on FormatException {
      // Old or invalid attachment records are not trusted deletion inputs.
    }
  }

  /// Call only after a successful SQLite deletion, never inside a transaction
  /// that may roll back. Retain any output referenced by another saved message.
  static Future<void> removeUnreferenced(Database db, List<String> paths,
      {Directory? managedRoot}) async {
    if (paths.isEmpty) return;
    final root = managedRoot ?? Directory(p.join(
      (await getApplicationSupportDirectory()).path, 'chat-generated-images',
    ));
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) return;
    final resolvedRoot = p.normalize(await root.resolveSymbolicLinks());
    final rows = await db.query(AppConstants.tableChatHistory,
        columns: [AppConstants.colAttachments]);
    final retained = <String>{};
    for (final row in rows) {
      for (final item in _attachments(row[AppConstants.colAttachments])) {
        for (final key in ['path', 'thumbnail_path']) {
          final value = item[key];
          if (value is String) retained.add(p.normalize(value));
        }
      }
    }
    for (final path in paths) {
      if (retained.contains(path) ||
          !p.equals(p.dirname(path), p.normalize(root.path))) continue;
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) continue;
      final file = File(path);
      final resolved = p.normalize(await file.resolveSymbolicLinks());
      if (!p.equals(p.dirname(resolved), resolvedRoot)) continue;
      await file.delete();
    }
  }
}
