import 'dart:io';

import '../../../image_studio/image_studio_raster_test.dart' as raster_fixture;
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/features/chat/data/datasources/chat_local_datasource.dart';
import 'package:ai_orchestrator/features/chat/data/models/chat_message_model.dart';
import 'package:ai_orchestrator/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:ai_orchestrator/features/chat_memory/conversation_memory_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

final class _MemoryNotNeeded extends Mock implements ConversationMemoryService {}
final class _CloudSettings extends Mock implements AiRuntimeSettingsService {}

final class _RecordingLocalDatasource implements ChatLocalDataSource {
  int insertions = 0;
  int reads = 0;
  final messages = <ChatMessageModel>[];

  @override
  Future<void> insertMessage(ChatMessageModel message) async {
    insertions++;
    messages.add(message);
  }

  @override
  Future<List<ChatMessageModel>> getMessages(String sessionId) async {
    reads++;
    return messages.where((message) => message.sessionId == sessionId).toList();
  }

  @override
  Future<int> deleteOldMessages(DateTime cutoff) async => 0;
  @override
  Future<int> countMessages() async => 0;
  @override
  Future<int> deleteExcessMessages(int max) async => 0;
  @override
  Future<int> clearSession(String sessionId) async => 0;
  @override
  Future<int> deleteMessagesFrom(String sessionId, String messageId) async => 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('local chat mirrors actual pixels and reuses its previous output', () async {
    final root = await Directory.systemTemp.createTemp('chat-image-test-');
    addTearDown(() => root.delete(recursive: true));
    final original = File('${root.path}/original.png');
    await original.writeAsBytes(await raster_fixture.fixture());
    final db = _RecordingLocalDatasource();
    final settings = _CloudSettings();
    when(() => settings.runtimeMode).thenReturn(AiRuntimeMode.hybrid);
    final repository = ChatRepositoryImpl(
      localDataSource: db,
      conversationMemoryService: _MemoryNotNeeded(),
      runtimeSettingsService: settings,
      consentGatedAssistantCloud: true,
      imageOutputDirectory: () async => root,
    );
    final response = await repository.sendMessage(
      sessionId: 'local-image', userPrompt: 'Specchia la foto',
      attachments: [ChatAttachment(
        id: 'source', type: ChatAttachmentType.image, path: original.path,
        name: 'original.png',
      )],
    );
    expect(response.provider, 'image-studio-local');
    expect(response.attachments.single.isImage, isTrue);
    final output = File(response.attachments.single.path);
    expect((await raster_fixture.decode(await output.readAsBytes())).$3,
        [0, 0, 255, 255, 255, 0, 0, 255]);
    final again = await repository.sendMessage(
      sessionId: 'local-image', userPrompt: 'Specchia la foto',
    );
    expect((await raster_fixture.decode(
        await File(again.attachments.single.path).readAsBytes())).$3,
        [255, 0, 0, 255, 0, 0, 255, 255]);
    expect(db.insertions, 4);
    expect((await repository.getMessages('local-image')).length, 4);
    expect((await raster_fixture.decode(await original.readAsBytes())).$3,
        [255, 0, 0, 255, 0, 0, 255, 255]);
  });

  test('Cloud visual creation is rejected before storing or invoking providers', () async {
    final db = _RecordingLocalDatasource();
    final settings = _CloudSettings();
    when(() => settings.runtimeMode).thenReturn(AiRuntimeMode.cloud);
    final repository = ChatRepositoryImpl(
      localDataSource: db,
      conversationMemoryService: _MemoryNotNeeded(),
      runtimeSettingsService: settings,
      consentGatedAssistantCloud: true,
    );
    await expectLater(repository.sendMessage(
      sessionId: 'image-cloud', userPrompt: 'Crea una fotografia di un castello',
    ), throwsA(isA<ServerFailure>()));
    expect(db.insertions, 0);
    expect(db.reads, 0);
  });

  const visualFixtures = <ChatAttachment>[
    ChatAttachment(
      id: 'image', type: ChatAttachmentType.image,
      path: '/synthetic/image.jpg', name: 'image.jpg',
    ),
    ChatAttachment(
      id: 'video', type: ChatAttachmentType.video,
      path: '/synthetic/video.mp4', name: 'video.mp4',
    ),
  ];

  for (final attachment in visualFixtures) {
    test('gated real Chat entry rejects ${attachment.type.name} before storage',
        () async {
      final db = _RecordingLocalDatasource();
      final settings = _CloudSettings();
      when(() => settings.runtimeMode).thenReturn(AiRuntimeMode.cloud);
      final repository = ChatRepositoryImpl(
        localDataSource: db,
        conversationMemoryService: _MemoryNotNeeded(),
        runtimeSettingsService: settings,
        consentGatedAssistantCloud: true,
      );

      await expectLater(
        repository.sendMessage(
          sessionId: 'synthetic-chat',
          userPrompt: 'Analizza il contenuto',
          attachments: <ChatAttachment>[attachment],
        ),
        throwsA(isA<ServerFailure>().having(
          (failure) => failure.message,
          'user notice',
          contains('Nessun file e stato inviato'),
        )),
      );
      expect(db.insertions, 0);
      expect(db.reads, 0);
    });
  }
}
