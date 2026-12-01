import 'dart:convert';
import 'dart:io';
import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/database/generated_chat_image_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  const id = '12345678-1234-4234-8234-123456789abc';

  Map<String, Object?> row(String path, {String role = 'assistant'}) => {
    AppConstants.colId: id,
    AppConstants.colRole: role,
    AppConstants.colProvider: 'image-studio-local',
    AppConstants.colAttachments: jsonEncode([
      {'id': id, 'type': 'image', 'path': path, 'thumbnail_path': path},
    ]),
  };

  test('cleanup removes generated output but never an original outside managed storage', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute('CREATE TABLE ${AppConstants.tableChatHistory} '
        '(${AppConstants.colAttachments} TEXT)');
    final temp = await Directory.systemTemp.createTemp('image-cleanup-');
    addTearDown(() => temp.delete(recursive: true));
    final root = await Directory(p.join(temp.path, 'managed')).create();
    final image = await File(p.join(root.path, '$id.png')).writeAsBytes([1]);
    final original = await File(p.join(temp.path, '$id.png')).writeAsBytes([2]);
    final paths = GeneratedChatImageCleanup.candidates([
      row(image.path), row(original.path), row(image.path, role: 'user'),
    ]);
    await GeneratedChatImageCleanup.removeUnreferenced(db, paths, managedRoot: root);
    expect(await image.exists(), isFalse);
    expect(await original.exists(), isTrue);
    expect(GeneratedChatImageCleanup.candidates([row(original.path, role: 'user')]), isEmpty);
  });

  test('cleanup preserves a result referenced by another saved message', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute('CREATE TABLE ${AppConstants.tableChatHistory} '
        '(${AppConstants.colAttachments} TEXT)');
    final root = await Directory.systemTemp.createTemp('image-retain-');
    addTearDown(() => root.delete(recursive: true));
    final image = await File(p.join(root.path, '$id.png')).writeAsBytes([1]);
    await db.insert(AppConstants.tableChatHistory, {
      AppConstants.colAttachments: row(image.path)[AppConstants.colAttachments],
    });
    final paths = GeneratedChatImageCleanup.candidates([row(image.path)]);
    await GeneratedChatImageCleanup.removeUnreferenced(db, paths, managedRoot: root);
    expect(await image.exists(), isTrue);
    await db.delete(AppConstants.tableChatHistory);
    await GeneratedChatImageCleanup.removeUnreferenced(db, paths, managedRoot: root);
    expect(await image.exists(), isFalse);
  });
}
