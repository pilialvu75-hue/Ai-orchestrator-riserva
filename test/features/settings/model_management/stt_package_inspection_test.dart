import 'dart:io';
import 'dart:typed_data';

import 'package:ai_orchestrator/core/ai/providers/local_ai_repository.dart';
import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/storage/runtime_model_path_resolver.dart';
import 'package:ai_orchestrator/core/voice/stt_asset_inspection.dart';
import 'package:ai_orchestrator/core/voice/voice_model_downloader.dart';
import 'package:ai_orchestrator/features/settings/model_management/model_management_service.dart';
import 'package:ai_orchestrator/features/settings/model_management/model_runtime_manifest.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _LocalRepo extends Mock implements LocalAiRepository {}
class _Resolver extends Mock implements RuntimeModelPathResolver {}
class _Downloader extends Mock implements VoiceModelDownloader {}
class _Dio extends Mock implements Dio {}
class _File extends Mock implements File {}
class _Handle extends Mock implements RandomAccessFile {}

/// Metadata and a 3-byte header only. No model download or huge fixture.
File _file(String name, int? length, {bool bzip = false}) {
  final file = _File();
  final handle = _Handle();
  when(() => file.path).thenReturn('/models/$name');
  when(() => file.exists()).thenAnswer((_) async => length != null);
  when(() => file.length()).thenAnswer((_) async => length ?? 0);
  when(() => file.open()).thenAnswer((_) async => handle);
  when(() => handle.read(3)).thenAnswer((_) async =>
      Uint8List.fromList(bzip ? [0x42, 0x5a, 0x68] : [0x08, 0x08, 0x12]));
  when(() => handle.close()).thenAnswer((_) async {});
  return file;
}

void main() {
  setUpAll(() => registerFallbackValue((double progress) {}));

  final spec = ModelRuntimeManifest.files.first;
  late _Resolver resolver;
  late _Downloader downloader;
  late _Dio dio;
  late ModelManagementService service;

  void files(Map<String, int?> sizes, {bool bzipEncoder = false}) {
    for (final name in sttAssetMinimumBytes.keys) {
      final length = sizes[name];
      final file = _file(name, length,
          bzip: bzipEncoder && name == AppConstants.sttEncoderFile);
      when(() => resolver.resolveForRead(fileName: name, privateAbsolutePathHint: null))
          .thenAnswer((_) async => RuntimeModelResolution(
              file: file, privateFile: file, publicFile: file,
              location: length == null ? null : RuntimeModelStorageLocation.privateApp));
    }
  }

  setUp(() {
    resolver = _Resolver();
    downloader = _Downloader();
    dio = _Dio();
    service = ModelManagementService(
      localAiRepository: _LocalRepo(),
      dio: dio,
      pathResolver: resolver,
      voiceModelDownloader: downloader,
    );
  });

  test('ASUS 505798 encoder and tokens only is incomplete, not Present', () async {
    files({AppConstants.sttEncoderFile: 657601403,
      AppConstants.sttTokensFile: 131440});
    final inspection = await service.inspect(spec);
    expect(inspection.status, ModelFileIntegrityStatus.incomplete);
    expect(inspection.message, contains('decoder.onnx: mancante'));
    expect(inspection.message, contains('joiner.onnx: mancante'));
    expect(inspection.actualBytes, 657732843);
  });

  test('Live distinguishes absent package from ASUS partial companion loss', () async {
    final partial = await SttAssetInspection.inspectFiles({
      AppConstants.sttEncoderFile: _file(AppConstants.sttEncoderFile, 657601403),
      AppConstants.sttTokensFile: _file(AppConstants.sttTokensFile, 131440),
    });
    expect(partial.complete, isFalse);
    expect(partial.anyPresent, isTrue);
    expect(partial.allMissing, isFalse);
    expect(partial.details, contains('decoder.onnx: mancante'));
    expect(partial.details, contains('joiner.onnx: mancante'));
    final absent = await SttAssetInspection.inspectFiles({});
    expect(absent.allMissing, isTrue);
    final emptyEncoder = await SttAssetInspection.inspectFiles({
      AppConstants.sttEncoderFile: _file(AppConstants.sttEncoderFile, 0),
    });
    expect(emptyEncoder.allMissing, isFalse);
  });

  test('nonempty tiny stale encoder is incomplete', () async {
    files({AppConstants.sttEncoderFile: 7});
    final result = await service.inspect(spec);
    expect(result.status, ModelFileIntegrityStatus.incomplete);
    expect(result.message, contains('encoder.onnx: incompleto'));
  });

  test('compressed archive masquerading as ONNX is corrupt even at valid size', () async {
    files(sttAssetMinimumBytes, bzipEncoder: true);
    final result = await service.inspect(spec);
    expect(result.status, ModelFileIntegrityStatus.corrupted);
    expect(result.message, contains('archivio compresso, non ONNX'));
  });

  test('all four minimum-sized assets are present; native readiness is separate', () async {
    files(sttAssetMinimumBytes);
    final result = await service.inspect(spec);
    expect(result.status, ModelFileIntegrityStatus.presentInternalStorage);
    expect(result.message, contains('verifica operativa'));
  });

  test('absent STT assets are missing, not present', () async {
    files({});
    expect((await service.inspect(spec)).status, ModelFileIntegrityStatus.missing);
  });

  test('Settings repair delegates to extraction pipeline, never raw Dio download', () async {
    files(sttAssetMinimumBytes);
    when(() => downloader.downloadSttModels(onProgress: any(named: 'onProgress')))
        .thenAnswer((_) async {});
    final result = await service.forceDownload(spec, onProgress: (_) {});
    expect(result.status, ModelFileIntegrityStatus.presentInternalStorage);
    verify(() => downloader.downloadSttModels(
        onProgress: any(named: 'onProgress'))).called(1);
    verifyZeroInteractions(dio);
  });
}
