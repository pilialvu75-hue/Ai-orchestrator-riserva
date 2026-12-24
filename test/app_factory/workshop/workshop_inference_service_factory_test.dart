import 'dart:convert';
import 'dart:io';

import 'package:dartz/dartz.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_provider_adapter.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_service_factory.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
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
  static const fixtureJson = '{"summary":"literal <think> tag","changes":[]}';
  final sessionIds = <String>[];
  String? lastExecutable;
  String? lastDevice;
  String? lastModelPath;
  String? lastPrompt;
  int? lastGpuLayers;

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
