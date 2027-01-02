import 'dart:io';

import 'package:ai_orchestrator/core/runtime/inference/qwen3_vl_reference.dart';
import 'package:ai_orchestrator/features/local_ai/data/repositories/local_ai_repository_impl.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/bundled_model_registry_service.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/model_download_service.dart';
import 'package:ai_orchestrator/features/local_ai/domain/entities/ai_model.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeFilePicker extends Mock implements FilePicker {}

class _Catalog extends BundledModelRegistryService {
  _Catalog(this.entries);
  List<Map<String, dynamic>> entries;
  int loads = 0;

  @override
  Future<List<Map<String, dynamic>>> loadCatalog() async {
    loads++;
    return entries;
  }
}

class _DocumentsPath extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _DocumentsPath(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path + '/cache';
}

Map<String, dynamic> _entry(String id, String fileName) => <String, dynamic>{
      'id': id,
      'displayName': id,
      'fileName': fileName,
      'downloadUrl': '',
      'version': 'test',
      'sizeBytes': 8,
      'description': 'fixture',
    };

AiModel _stored(String id, String path, {required String source}) => AiModel(
      id: id,
      displayName: source,
      fileName: p.basename(path),
      downloadUrl: '',
      version: 'test',
      sizeBytes: 8,
      description: 'fixture',
      isDownloaded: true,
      localPath: path,
      source: source,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform originalProvider;
  late _Catalog catalog;
  late ModelDownloadService service;
  late _FakeFilePicker picker;
  late LocalAiRepositoryImpl repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = await Directory.systemTemp.createTemp('aivexus-selected-model-');
    originalProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _DocumentsPath(root.path);
    catalog = _Catalog([_entry('chosen', 'chosen.gguf')]);
    picker = _FakeFilePicker();
    service = ModelDownloadService(
      filePicker: picker,
      bundledModelRegistryService: catalog,
    );
    repository = LocalAiRepositoryImpl(downloadService: service);
  });

  tearDown(() async {
    PathProviderPlatform.instance = originalProvider;
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<File> fixture(String relativePath, {bool valid = true}) async {
    final file = File(root.path + '/' + relativePath);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      valid ? [0x47, 0x47, 0x55, 0x46, 1, 2, 3, 4] : List<int>.filled(8, 0),
    );
    return file;
  }

  Future<AiModel?> selected() async {
    return (await repository.getSelectedModel()).fold(
      (failure) => throw StateError('Unexpected selection failure: $failure'),
      (model) => model,
    );
  }

  test('selected lookup never validates an unrelated row', () async {
    final file = await fixture('models/chosen.gguf');
    // This sentinel would throw if its file metadata were evaluated. Selection
    // must resolve the chosen entry without traversing unrelated I/O.
    catalog.entries.insert(0, <String, dynamic>{'id': 'unrelated'});
    await service.saveSelectedModel('chosen');

    final result = await selected();

    expect(result?.id, 'chosen');
    expect(result?.localPath, file.path);
    expect(result?.validationStatus, ModelValidationStatus.validatedOk);
    expect(result?.isDownloaded, isTrue);
    // The full catalogue remains independent and still resolves every row.
    await expectLater(service.getAvailableModels(), throwsA(anything));
  });

  test('selected file is revalidated and missing is not ready', () async {
    final file = await fixture('models/chosen.gguf');
    await service.saveSelectedModel('chosen');
    expect((await selected())?.validationStatus, ModelValidationStatus.validatedOk);
    await file.writeAsBytes(List<int>.filled(8, 0));
    expect((await selected())?.validationStatus, ModelValidationStatus.invalidModel);
    await file.delete();
    final missing = await selected();
    expect(missing?.validationStatus, ModelValidationStatus.notDownloaded);
    expect(missing?.isDownloaded, isFalse);
  });

  test('selected pinned reference cannot bypass size or digest validation', () async {
    final asset = Qwen3VlReference.model;
    catalog.entries = [_entry(Qwen3VlReference.modelId, asset.fileName)];
    await fixture('models/' + asset.fileName);
    await service.saveSelectedModel(Qwen3VlReference.modelId);

    final result = await selected();

    expect(result?.id, Qwen3VlReference.modelId);
    expect(result?.validationStatus, ModelValidationStatus.invalidModel);
    expect(result?.isDownloaded, isFalse);
  });

  test('missing selection does not load the catalogue', () async {
    expect(await selected(), isNull);
    expect(catalog.loads, 0);
    catalog.entries.insert(0, <String, dynamic>{'id': 'unrelated'});
    await service.saveSelectedModel('not-registered');
    expect(await selected(), isNull);
  });

  test('built-in, custom and imported precedence matches full list', () async {
    await fixture('models/chosen.gguf');
    final custom = await fixture('models/custom.gguf');
    final imported = await fixture('external/imported.gguf');
    await service.saveCustomModelEntry(_stored('chosen', custom.path, source: 'custom_url'));
    await service.saveCustomModelEntry(_stored('duplicate', custom.path, source: 'custom_url'));
    await service.saveImportedModelEntry(_stored('duplicate', imported.path, source: 'local_import'));
    await service.saveImportedModelEntry(_stored('import-only', imported.path, source: 'local_import'));

    await service.saveSelectedModel('chosen');
    expect((await selected())?.fileName, 'chosen.gguf');
    await service.saveSelectedModel('duplicate');
    expect((await selected())?.source, 'custom_url');
    expect((await selected())?.validationStatus, ModelValidationStatus.validatedOk);
    await service.saveSelectedModel('import-only');
    expect((await selected())?.source, 'local_import');
    expect((await selected())?.validationStatus, ModelValidationStatus.validatedOk);
    await imported.delete();
    expect((await selected())?.validationStatus, ModelValidationStatus.missingFile);
  });

  test('full catalogue still returns and validates every entry', () async {
    catalog.entries.add(_entry('other', 'other.gguf'));
    await fixture('models/chosen.gguf');
    await fixture('models/other.gguf', valid: false);
    final list = await service.getAvailableModels();
    expect(list.map((m) => m.id), ['chosen', 'other']);
    expect(list.map((m) => m.validationStatus), [
      ModelValidationStatus.validatedOk,
      ModelValidationStatus.invalidModel,
    ]);
  });

  test('GGUF filename claims preserve compatibility alias and import identity', () async {
    // These are tiny synthetic magic-header files, not runnable GGUF models.
    const expected = <String, (String?, String)>{
      'chimera1-pilot-qwen3-0.6b-q4_k_m.gguf': ('qwen3_1_7b', '0.6B'),
      'chimera1-pilot-qwen3-0_6b-q4_k_m.gguf': ('qwen3_1_7b', '0.6B'),
      'Qwen3-1.7B-Q4_K_M.gguf': ('qwen3_1_7b', '1.7B'),
      'Qwen3-4B-Q4_K_M.gguf': ('qwen3_4b', '4B'),
      // Keep old tier fallback for 8B with this deliberately tiny fixture.
      'Qwen3-8B-Q4_K_M.gguf': ('qwen3_8b', '2B'),
      'renamed.gguf': (null, '1B'),
      'Qwen3-0.6billion.gguf': ('qwen3_1_7b', '1.7B'),
      'Qwen3-10.6B.gguf': ('qwen3_1_7b', '1.7B'),
    };
    final ids = <String>{};
    for (final entry in expected.entries) {
      final file = await fixture('external/${entry.key}');
      when(() => picker.pickFiles(allowMultiple: false, withData: false,
        type: FileType.custom, allowedExtensions: const ['gguf']))
          .thenAnswer((_) async => FilePickerResult([PlatformFile(
            name: entry.key, size: 8, path: file.path,
          )]));
      final model = (await service.importLocalModel())!;
      expect(model.id, startsWith('local_import_'));
      expect(ids.add(model.id), isTrue);
      expect(model.localPath, await file.resolveSymbolicLinks());
      expect(model.runtimeModelId, entry.value.$1, reason: entry.key);
      expect(model.sizeCategory, entry.value.$2, reason: entry.key);
      expect(model.sizeBytes, 8);
      await service.saveSelectedModel(model.id);
      final read = (await selected())!;
      expect(read.id, model.id);
      expect(read.runtimeModelId, model.runtimeModelId);
      expect(read.sizeCategory, model.sizeCategory);
      expect(read.localPath, model.localPath);
    }
  });

  test('existing same import with stale 1.7B label is projected correctly without rewriting selection', () async {
    final file = await fixture('external/chimera1-pilot-qwen3-0.6b-q4_k_m.gguf');
    final old = _stored('local_import_chimera', await file.resolveSymbolicLinks(),
      source: 'local_import').copyWith(runtimeModelId: 'qwen3_1_7b',
      detectedFamily: 'qwen', sizeCategory: '1.7B');
    await service.saveImportedModelEntry(old);
    await service.saveSelectedModel(old.id);
    final read = (await selected())!;
    expect(read, old.copyWith(sizeCategory: '0.6B', validationStatus: ModelValidationStatus.validatedOk));
    expect(await service.loadSelectedModelId(), old.id);
    expect((await service.getAvailableModels()).singleWhere((m)=>m.id==old.id).sizeCategory, '0.6B');
    expect((await service.loadImportedModelEntries()).single, old);
    expect(await file.readAsBytes(), [0x47,0x47,0x55,0x46,1,2,3,4]);
  });

  test('do not relabel custom URL or mismatching original basename', () async {
    final urlFile = await fixture('external/qwen3-0.6b.gguf');
    final url = _stored('custom', urlFile.path, source:'custom_url')
      .copyWith(runtimeModelId:'qwen3_1_7b',sizeCategory:'1.7B',detectedFamily:'qwen');
    await service.saveCustomModelEntry(url);
    final renamed = await fixture('external/renamed.gguf');
    final imported = _stored('local_import_mismatch', renamed.path, source:'local_import')
      .copyWith(fileName:'qwen3-0.6b.gguf',runtimeModelId:'qwen3_1_7b',
        sizeCategory:'1.7B',detectedFamily:'qwen');
    await service.saveImportedModelEntry(imported);
    expect((await service.getModelById(url.id))?.sizeCategory,'1.7B');
    expect((await service.getModelById(imported.id))?.sizeCategory,'1.7B');
  });
}
