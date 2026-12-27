import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartz/dartz.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_orchestrator/core/config/storage/config_repository.dart';
import 'package:ai_orchestrator/core/config/storage/preferences_service.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_provider_adapter.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_service_factory.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/ai/providers/local_ai_repository.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_session_manager.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WorkshopInferenceServiceFactory', () {
    test('resolves the assigned Workshop model without Assistant selection', () async {
      final assistant = _model(
        id: 'phi3_5_mini',
        path: '/models/phi3.gguf',
      );
      final workshop = _model(
        id: 'starcoder_catalogue',
        runtimeModelId: 'starcoder2_3b',
        path: '/models/starcoder2.gguf',
      );

      final repository = _FakeLocalAiRepository(
        <AiModel>[assistant, workshop],
      );

      final resolved =
          await WorkshopInferenceServiceFactory.resolveInstalledModel(
        modelId: 'starcoder2_3b',
        repository: repository,
      );

      expect(resolved, same(workshop));
      expect(resolved, isNot(same(assistant)));
      expect(resolved?.localPath, '/models/starcoder2.gguf');
    });

    test('returns null when the assigned Workshop model is not installed', () async {
      final repository = _FakeLocalAiRepository(
        <AiModel>[
          _model(
            id: 'phi3_5_mini',
            path: '/models/phi3.gguf',
          ),
        ],
      );

      final resolved =
          await WorkshopInferenceServiceFactory.resolveInstalledModel(
        modelId: 'starcoder2_3b',
        repository: repository,
      );

      expect(resolved, isNull);
    });

    test('Workshop inference ignores Assistant runtime settings', () async {
      final sl = GetIt.asNewInstance();
      final workshop = _model(
        id: 'starcoder2_3b',
        path: '/models/starcoder2.gguf',
      );
      final localRuntime = _FakeLocalRuntime();

      sl.registerSingleton<LocalAiRepository>(
        _FakeLocalAiRepository(<AiModel>[workshop]),
      );
      sl.registerSingleton<LocalRuntimeProvider>(localRuntime);
      sl.registerSingleton<CloudRuntimeProvider>(
        CloudRuntimeProvider(
          sendQuery: (_, __) async => throw StateError('Cloud must not run'),
          supportedProviders: () => const <String>[],
          isProviderAvailable: (_) => false,
          providerDisplayName: ([_]) => '',
        ),
      );
      sl.registerSingleton<RuntimeSessionManager>(RuntimeSessionManager());

      // Deliberately no AiRuntimeSettingsService registration: Cantiere must
      // not consult the Assistant Local/Cloud/Hybrid preference.
      final service = WorkshopInferenceServiceFactory.create(
        modelId: 'starcoder2_3b',
        locator: sl,
      );

      await service
          .stream(
            const InferenceRequest(
              sessionId: 'workshop-runtime-isolation',
              prompt: 'test',
              modelId: 'starcoder2_3b',
            ),
          )
          .drain<void>();

      expect(localRuntime.calls, 1);
      await sl.reset();
    });

    test('Windows Workshop role uses the admitted resident, preserves JSON and respects CPU-only', () async {
      final sl = GetIt.asNewInstance();
      final temp = await Directory.systemTemp.createTemp('workshop-resident-route-');
      try {
        Future<File> fixture(String directory) async {
          final file = File(p.join(temp.path, directory, 'llama-server.exe'));
          await file.parent.create();
          return file.writeAsString('fixture');
        }
        final cpu = await fixture('runtime-modern');
        final cuda = await fixture('runtime-cuda');
        final model = await File(p.join(temp.path, 'qwen.gguf'))
            .writeAsBytes(<int>[71, 71, 85, 70]);
        const modelId = 'qwen2_5_3b_instruct';
        final cli = _FakeLocalRuntime();
        final native = _RecordingWorkshopResident();
        var cpuOnly = false;
        var probes = 0;
        var cloudCalls = 0;
        final shared = AssistantResidentLocalRuntimeProvider(
          delegate: cli,
          runtime: native,
          executable: () => cpu.path,
          isWindowsHost: () => true,
          isModernWindowsHost: () => true,
          windowsCpuOnly: () => cpuOnly,
          cudaQaEnabled: () => true,
          gpuDeviceListing: (_) async {
            probes++;
            return 'CUDA0: NVIDIA GeForce RTX 4060 (8192 MiB, 7000 MiB free)';
          },
        );
        sl.registerSingleton<LocalAiRepository>(
          _FakeLocalAiRepository(<AiModel>[_model(id: modelId, path: model.path)]),
        );
        sl.registerSingleton<LocalRuntimeProvider>(cli);
        sl.registerSingleton<AssistantResidentLocalRuntimeProvider>(
          shared, dispose: (provider) => provider.dispose(),
        );
        sl.registerSingleton<CloudRuntimeProvider>(
          CloudRuntimeProvider(
            sendQuery: (_, __) async {
              cloudCalls++;
              throw StateError('Cloud must not run');
            },
            supportedProviders: () => const <String>[],
            isProviderAvailable: (_) => false,
            providerDisplayName: ([_]) => '',
          ),
        );
        sl.registerSingleton<RuntimeSessionManager>(RuntimeSessionManager());

        Future<List<InferenceResponse>> runRole(AppAiRole role) {
          final service = WorkshopInferenceServiceFactory.create(
            modelId: modelId, role: role, locator: sl,
          );
          final adapter = WorkshopInferenceProviderAdapter(
            inferenceService: service, role: role, modelId: modelId,
          );
          return adapter.streamInference(
            request: const InferenceRequest(
              sessionId: 'identical-session',
              prompt: 'Return the fixture JSON exactly.',
              systemPrompt: 'Workshop-only structured contract.',
              modelId: 'phi3_5_mini', // Never inherit the Assistant model.
              modelPath: '/unrelated-assistant-model.gguf',
              isOffline: true,
              maxTokens: 64,
              preserveMaxTokens: true,
            ),
            cancellationToken: CancellationToken(),
          ).toList();
        }

        final architect = await runRole(AppAiRole.architect);
        expect(architect.last.isError, isFalse,
            reason: architect.last.errorMessage);
        expect(architect.last.model, modelId);
        expect(architect.last.text, _RecordingWorkshopResident.fixtureJson);
        expect(jsonDecode(architect.last.text), isA<Map<String, dynamic>>());
        expect(p.normalize(native.lastExecutable!), p.normalize(cuda.path));
        expect(native.lastDevice, 'CUDA0');
        expect(native.lastModelPath, model.path);
        expect(native.sessionIds.single, 'workshop-native:architect:identical-session');
        expect(native.lastPrompt, contains('Workshop-only structured contract.'));
        expect(probes, 1);

        // A second role, even with the same model and caller session, receives
        // a distinct native identity, preventing resident slot/cache reuse.
        final reviewer = await runRole(AppAiRole.reviewer);
        expect(reviewer.last.isError, isFalse,
            reason: reviewer.last.errorMessage);
        expect(native.lastDevice, 'CUDA0');
        expect(native.sessionIds, <String>[
          'workshop-native:architect:identical-session',
          'workshop-native:reviewer:identical-session',
        ]);
        cpuOnly = true;
        final cpuReviewer = await runRole(AppAiRole.reviewer);
        expect(cpuReviewer.last.isError, isFalse,
            reason: cpuReviewer.last.errorMessage);
        expect(cpuReviewer.last.text, _RecordingWorkshopResident.fixtureJson);
        expect(native.lastExecutable, cpu.path);
        expect(native.lastDevice, isNull);
        expect(native.lastGpuLayers, 0);
        expect(native.sessionIds, <String>[
          'workshop-native:architect:identical-session',
          'workshop-native:reviewer:identical-session',
          'workshop-native:reviewer:identical-session',
        ]);
        expect(probes, 1, reason: 'CPU-only must not probe GPU.');

        // The Assistant's existing native session remains unchanged, even
        // when it uses exactly the same caller session and physical model.
        final assistant = await shared.streamInference(
          request: InferenceRequest(
            sessionId: 'identical-session', prompt: 'Assistant fixture.',
            modelId: modelId, modelPath: model.path, maxTokens: 64,
          ),
          cancellationToken: CancellationToken(),
        ).toList();
        expect(assistant.last.isError, isFalse,
            reason: assistant.last.errorMessage);
        expect(native.sessionIds.last, 'identical-session');
        expect(cli.calls, 0);
        expect(cloudCalls, 0);
      } finally {
        await sl.reset();
        await temp.delete(recursive: true);
      }
    });


    test('Windows Workshop merged 7B layout reaches the normal GPU budget without bypassing admission', () async {
      final sl = GetIt.asNewInstance();
      final temp = await Directory.systemTemp.createTemp('workshop-merged-model-route-');
      var availableRam = 2867658752; // The measured ASUS failure.
      var sampleAvailable = true;
      int? availableCommit = 8 * 1024 * 1024 * 1024;
      var gpuListingAvailable = true;
      var executableAvailable = true;
      final resources = ResourceMonitor(sampler: () async => sampleAvailable
          ? <Object?, Object?>{
              'windowsSample': true,
              'availableBytes': availableRam,
              'totalBytes': 16 * 1024 * 1024 * 1024,
              'windowsCommitAvailableBytes': availableCommit,
            }
          : null);
      try {
        Future<File> fixture(String directory) async {
          final file = File(p.join(temp.path, directory, 'llama-server.exe'));
          await file.parent.create();
          return file.writeAsString('fixture');
        }
        final cpu = await fixture('runtime-modern');
        final cuda = await fixture('runtime-cuda');
        final model = File(p.join(temp.path, 'merged-qwen.gguf'));
        await _writeSparseMerged7BFixture(model, splitCount: 0);
        const modelId = 'qwen2_5_coder_7b_instruct';
        final cli = _FakeLocalRuntime();
        final native = _RecordingWorkshopResident(windowsResources: resources);
        var cpuOnly = false;
        var probes = 0;
        var cloudCalls = 0;
        final shared = AssistantResidentLocalRuntimeProvider(
          delegate: cli,
          runtime: native,
          executable: () => executableAvailable ? cpu.path : null,
          isWindowsHost: () => true,
          isModernWindowsHost: () => true,
          windowsCpuOnly: () => cpuOnly,
          cudaQaEnabled: () => true,
          gpuDeviceListing: (_) async {
            probes++;
            return gpuListingAvailable
                ? 'CUDA0: NVIDIA GeForce RTX 4060 (8187 MiB, 7099 MiB free)'
                : null;
          },
          memoryReview: (_, __, ___) async =>
              throw StateError('Workshop must not lower the reserve implicitly'),
        );
        sl.registerSingleton<LocalAiRepository>(
          _FakeLocalAiRepository(<AiModel>[_model(id: modelId, path: model.path)]),
        );
        sl.registerSingleton<LocalRuntimeProvider>(cli);
        sl.registerSingleton<AssistantResidentLocalRuntimeProvider>(
          shared, dispose: (provider) => provider.dispose(),
        );
        sl.registerSingleton<CloudRuntimeProvider>(
          CloudRuntimeProvider(
            sendQuery: (_, __) async {
              cloudCalls++;
              throw StateError('Cloud must not run');
            },
            supportedProviders: () => const <String>[],
            isProviderAvailable: (_) => false,
            providerDisplayName: ([_]) => '',
          ),
        );
        sl.registerSingleton<RuntimeSessionManager>(RuntimeSessionManager());

        Future<List<InferenceResponse>> runRole(String session) {
          const role = AppAiRole.architect;
          final service = WorkshopInferenceServiceFactory.create(
            modelId: modelId, role: role, locator: sl,
          );
          return WorkshopInferenceProviderAdapter(
            inferenceService: service, role: role, modelId: modelId,
          ).streamInference(
            request: InferenceRequest(
              sessionId: session,
              prompt: 'Create a synthetic star-button application.',
              systemPrompt: 'Workshop-only structured contract.',
              isOffline: true, maxTokens: 64, preserveMaxTokens: true,
            ),
            cancellationToken: CancellationToken(),
          ).toList();
        }

        final insufficient = await runRole('insufficient');
        expect(insufficient.last.isError, isTrue);
        expect(insufficient.last.errorMessage, contains('RAM/VRAM'));
        expect(native.sessionIds, isEmpty);
        final measuredLayout = RuntimeEventLog.instance.entries.lastWhere(
          (entry) => entry.tag == 'WINDOWS_MODEL_LAYOUT',
        );
        expect(measuredLayout.message, contains('reason=ok layout_verified=true'));
        expect(measuredLayout.message, contains('blocks=28 block_bytes=3923476480'));

        // Use the existing full 2 GiB reserve and measured non-block bytes;
        // the actual snapshot was ~128 MiB short. No forced GPU admission.
        availableRam = 3002030336 + 512 * 1048576;
        final adequate = await runRole('adequate');
        expect(adequate.last.isError, isFalse, reason: adequate.last.errorMessage);
        expect(adequate.last.model, modelId);
        expect(adequate.last.text, _RecordingWorkshopResident.fixtureJson);
        expect(p.normalize(native.lastExecutable!), p.normalize(cuda.path));
        expect(native.lastDevice, 'CUDA0');
        expect(native.lastGpuLayers, 29);
        expect(native.sessionIds, ['workshop-native:architect:adequate']);

        cpuOnly = true;
        final probesBeforeCpu = probes;
        expect((await runRole('cpu-only')).last.isError, isTrue);
        expect(probes, probesBeforeCpu);
        expect(RuntimeEventLog.instance.entries.lastWhere(
          (entry) => entry.tag == 'WINDOWS_MODEL_ADMISSION',
        ).message, contains('workshop_cpu_only_insufficient_or_unknown_ram'));

        // Explicit Cantiere-only choice bypasses the inherited CPU preference,
        // not the measured layout, VRAM, RAM, or commit admission.
        SharedPreferences.setMockInitialValues({'assistant.windows.cpu_only': true});
        final settings = AiRuntimeSettingsService(
          configRepository: ConfigRepository(PreferencesService(
            await SharedPreferences.getInstance(),
          )),
        );
        sl.registerSingleton<AiRuntimeSettingsService>(settings,
            dispose: (service) => service.dispose());
        await settings.setWorkshopWindowsBackend(WorkshopWindowsBackendPreference.allowGpu);
        native.fixturePid = 42; // A prior same-session resident observation.
        final allowed = await runRole('explicit-gpu');
        expect(allowed.last.isError, isFalse, reason: allowed.last.errorMessage);
        expect(native.lastDevice, 'CUDA0');
        expect(native.lastGpuLayers, 29);
        expect(settings.windowsAssistantCpuOnly, isTrue);
        expect(cpuOnly, isTrue);
        expect(RuntimeEventLog.instance.entries.lastWhere(
          (entry) => entry.tag == 'WINDOWS_BACKEND_POLICY',
        ).message, contains('requested=allowGpu cpu_only=false'));

        // A missing/sticky-unavailable resident must not delegate this
        // protected request to an unbudgeted CLI path.
        executableAvailable = false;
        final unavailable = await runRole('missing-resident');
        expect(unavailable.last.isError, isTrue);
        expect(RuntimeEventLog.instance.entries.lastWhere(
          (entry) => entry.tag == 'WINDOWS_MODEL_ADMISSION',
        ).message, contains('workshop_resident_or_resources_unavailable'));
        expect(cli.calls, 0);
        executableAvailable = true;

        // Missing resource service must not select the small-model route.
        final noResources = _RecordingWorkshopResident();
        final noResourcesProvider = AssistantResidentLocalRuntimeProvider(
          delegate: cli, runtime: noResources,
          executable: () => cpu.path,
          isWindowsHost: () => true, isModernWindowsHost: () => true,
          windowsCpuOnly: () => true,
          cudaQaEnabled: () => true,
        );
        try {
          final noResourcesRole = WorkshopResidentLocalRuntimeProvider(
            resident: noResourcesProvider, role: 'architect',
            windowsBackendPreference: () => WorkshopWindowsBackendPreference.allowGpu,
          );
          final blocked = await noResourcesRole.streamInference(
            request: InferenceRequest(
              sessionId: 'missing-resources', prompt: 'Synthetic QA',
              modelId: modelId, modelPath: model.path, maxTokens: 64,
              isOffline: true,
            ),
            cancellationToken: CancellationToken(),
          ).toList();
          expect(blocked.last.isError, isTrue);
          expect(noResources.sessionIds, isEmpty);
          expect(cli.calls, 0);
        } finally {
          await noResourcesProvider.dispose();
        }

        // Even a same logical session and matching observed PID cannot reuse
        // a plan if startup later becomes cold. Re-admit explicit requests.
        availableCommit = null;
        final generationCount = native.sessionIds.length;
        expect((await runRole('explicit-gpu')).last.isError, isTrue);
        expect(native.sessionIds.length, generationCount);
        expect((await runRole('unknown-commit')).last.isError, isTrue);
        expect(RuntimeEventLog.instance.entries.lastWhere(
          (entry) => entry.tag == 'WINDOWS_MODEL_ADMISSION',
        ).message, contains('workshop_commit_unknown_or_exhausted'));
        availableCommit = 0;
        expect((await runRole('zero-commit')).last.isError, isTrue);
        availableCommit = 8 * 1024 * 1024 * 1024;
        gpuListingAvailable = false;
        final previousRam = availableRam;
        availableRam = 9 * 1024 * 1024 * 1024; // CPU would otherwise fit.
        expect((await runRole('unknown-vram')).last.isError, isTrue);
        availableRam = previousRam;
        gpuListingAvailable = true;

        // Explicit CPU and restored inheritance never probe GPU while the
        // Assistant switch is still on.
        await settings.setWorkshopWindowsBackend(WorkshopWindowsBackendPreference.cpuOnly);
        final beforeExplicitCpu = probes;
        expect((await runRole('explicit-cpu')).last.isError, isTrue);
        expect(probes, beforeExplicitCpu);
        await settings.setWorkshopWindowsBackend(WorkshopWindowsBackendPreference.inherit);
        expect((await runRole('restored-inherit')).last.isError, isTrue);
        expect(probes, beforeExplicitCpu);
        expect(settings.windowsAssistantCpuOnly, isTrue);
        cpuOnly = false;

        sampleAvailable = false;
        expect((await runRole('unknown-ram')).last.isError, isTrue);
        sampleAvailable = true;

        // A real declared shard is still refused, with the same adequate
        // physical RAM and GPU listing. Its own file alone is not a budget.
        await _writeSparseMerged7BFixture(model, splitCount: 2);
        expect((await runRole('shard')).last.isError, isTrue);
        expect(RuntimeEventLog.instance.entries.lastWhere(
          (entry) => entry.tag == 'WINDOWS_MODEL_LAYOUT',
        ).message, contains('reason=split_model layout_verified=false'));
        expect(native.sessionIds, [
          'workshop-native:architect:adequate',
          'workshop-native:architect:explicit-gpu',
        ]);
        expect(cli.calls, 0);
        expect(cloudCalls, 0);
      } finally {
        await sl.reset();
        resources.dispose();
        await temp.delete(recursive: true);
      }
    }, skip: !Platform.isLinux);

    test('Workshop web stack prefers ranked DuckDuckGo Lite results', () async {
      final requestedHosts = <String>[];
      final client = _FakeHttpClient((request) async {
        requestedHosts.add(request.url.host);
        expect(request.method, 'POST');
        expect(request.url.query, isEmpty);
        expect(request, isA<http.Request>());
        expect(
          (request as http.Request).bodyFields['q'],
          'best recipe apps features',
        );

        return http.Response(
          '''
<html><body><table>
<tr>
  <td>1.</td>
  <td><a class="result-link" href="https://example.test/recipe-apps">Best recipe apps</a></td>
</tr>
<tr><td class="result-snippet">Meal planning, shopping lists and dietary filters.</td></tr>
</table></body></html>
''',
          200,
        );
      });

      final tool = WorkshopInferenceServiceFactory.createWorkshopWebSearchTool(
        client: client,
      );
      final result = await tool.execute(
        const <String, dynamic>{'query': 'best recipe apps features'},
      );

      expect(result.success, isTrue);
      expect(requestedHosts, <String>['lite.duckduckgo.com']);
      expect(result.output, contains('Best recipe apps'));
      expect(result.output, contains('Meal planning'));
      expect(result.output, contains('https://example.test/recipe-apps'));
    });
  });
}


// POSIX sparse file: real GGUF metadata/offsets and measured logical file
// length, no shipped weights, no native inference, no network. Run only on
// Linux CI so this test never creates a 4+ GiB allocated file on Windows.
// Header tensor count and block-byte vector match the owner measurement;
// synthetic tensor names/shapes are sufficient to test conservative storage.
Future<void> _writeSparseMerged7BFixture(File file, {required int splitCount}) async {
  const blockBytes = <int>[
    149112832, 149112832, 149112832, 131135488, 131135488, 149112832,
    131135488, 148639744, 131135488, 131608576, 131135488, 131608576,
    148639744, 131135488, 149112832, 131135488, 131135488, 149112832,
    131135488, 131135488, 149112832, 131135488, 131135488, 149112832,
    149112832, 149112832, 149112832, 149112832,
  ];
  const tensors = 339;
  final b = BytesBuilder();
  void u16(int n) => b.add((ByteData(2)..setUint16(0, n, Endian.little)).buffer.asUint8List());
  void u32(int n) => b.add((ByteData(4)..setUint32(0, n, Endian.little)).buffer.asUint8List());
  void i32(int n) => b.add((ByteData(4)..setInt32(0, n, Endian.little)).buffer.asUint8List());
  void u64(int n) => b.add((ByteData(8)..setUint64(0, n, Endian.little)).buffer.asUint8List());
  void string(String value) {
    final bytes = utf8.encode(value);
    u64(bytes.length);
    b.add(bytes);
  }
  b.add(ascii.encode('GGUF'));
  u32(3); u64(tensors); u64(5);
  string('general.architecture'); u32(8); string('qwen2');
  string('qwen2.block_count'); u32(4); u32(blockBytes.length);
  string('split.no'); u32(2); u16(0);
  string('split.count'); u32(2); u16(splitCount);
  string('split.tensors.count'); u32(5); i32(tensors);
  var offset = 0;
  void tensor(String name, int bytes) {
    string(name); u32(1); u64(bytes ~/ 4); u32(0); u64(offset);
    offset += ((bytes + 31) ~/ 32) * 32;
  }
  for (var i = 0; i < blockBytes.length; i++) {
    tensor('blk.$i.weight', blockBytes[i]);
  }
  for (var i = blockBytes.length; i < tensors; i++) {
    tensor('synthetic.$i.weight', 32);
  }
  b.add(Uint8List((32 - b.length % 32) % 32));
  final handle = await file.open(mode: FileMode.write);
  try {
    await handle.writeFrom(b.takeBytes());
    await handle.truncate(4683073536);
  } finally {
    await handle.close();
  }
}

AiModel _model({
  required String id,
  required String path,
  String? runtimeModelId,
}) {
  return AiModel(
    id: id,
    displayName: id,
    fileName: '$id.gguf',
    downloadUrl: 'https://example.invalid/$id.gguf',
    version: '1.0.0',
    sizeBytes: 1024,
    description: 'test model',
    isDownloaded: true,
    localPath: path,
    validationStatus: ModelValidationStatus.validatedOk,
    runtimeModelId: runtimeModelId,
  );
}

final class _FakeHttpClient extends http.BaseClient {
  _FakeHttpClient(this._handler);

  final Future<http.Response> Function(http.BaseRequest request) _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(response.body)),
      response.statusCode,
      headers: response.headers,
      request: request,
    );
  }
}

final class _FakeLocalRuntime extends LocalRuntimeProvider {
  int calls = 0;

  @override
  bool supportsModel(AiModel model) => true;

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) async* {
    calls += 1;
  }
}

final class _FakeLocalAiRepository implements LocalAiRepository {
  _FakeLocalAiRepository(this.models);

  final List<AiModel> models;

  @override
  Future<Either<Failure, List<AiModel>>> getAvailableModels() async =>
      Right<Failure, List<AiModel>>(models);

  @override
  Future<Either<Failure, AiModel>> downloadModel(
    AiModel model, {
    void Function(double progress)? onProgress,
  }) =>
      throw UnimplementedError();

  @override
  Future<Either<Failure, AiModel>> downloadModelFromUrl(
    String url, {
    required String modelId,
    required String displayName,
    required String fileName,
    void Function(double progress)? onProgress,
  }) =>
      throw UnimplementedError();

  @override
  Future<Either<Failure, AiModel?>> importLocalModel({
    String? existingModelId,
  }) =>
      throw UnimplementedError();

  @override
  Future<Either<Failure, void>> cancelDownload(String modelId) =>
      throw UnimplementedError();

  @override
  Future<Either<Failure, void>> deleteModel(String modelId) =>
      throw UnimplementedError();

  @override
  Future<Either<Failure, List<AiModel>>> checkForUpdates() =>
      throw UnimplementedError();

  @override
  Future<Either<Failure, AiModel?>> getSelectedModel() =>
      throw UnimplementedError();

  @override
  Future<Either<Failure, void>> selectModel(String modelId) =>
      throw UnimplementedError();
}

final class _RecordingWorkshopResident extends ResidentCompletionRuntime {
  _RecordingWorkshopResident({super.windowsResources});
  static const fixtureJson = '{"summary":"literal <think> tag","changes":[]}';
  final sessionIds = <String>[];
  String? lastExecutable;
  String? lastDevice;
  String? lastModelPath;
  String? lastPrompt;
  int? lastGpuLayers;
  int? fixturePid;

  @override
  int? get processId => fixturePid;

  @override
  Stream<String> generate({
    required String executable,
    required String modelPath,
    required String sessionId,
    required String prompt,
    required int maxTokens,
    required double temperature,
    required double topP,
    required double repeatPenalty,
    required int threads,
    int? batchSize,
    int? ubatchSize,
    bool flashAttention = false,
    String? device,
    int? gpuLayers,
    required CancellationToken cancellation,
    void Function(int cached, int evaluated)? onPromptUsage,
    bool rejectTokenLimit = false,
    bool requireFreshCpuAdmission = false,
  }) async* {
    sessionIds.add(sessionId);
    lastExecutable = executable;
    lastDevice = device;
    lastModelPath = modelPath;
    lastPrompt = prompt;
    lastGpuLayers = gpuLayers;
    yield fixtureJson;
  }
}
