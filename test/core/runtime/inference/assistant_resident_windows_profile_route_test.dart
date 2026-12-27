import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_web_continuation_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/live_resident_session_scope.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_memory_guard.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingCli extends LocalRuntimeProvider {
  int calls = 0;

  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) async* {
    calls++;
    yield InferenceResponse.token(text: 'CLI', model: request.modelId);
    yield InferenceResponse.finalChunk(
      text: 'CLI', tokensGenerated: 1, model: request.modelId,
    );
  }
}

class _RecordingResident extends ResidentCompletionRuntime {
  _RecordingResident({super.windowsResources});
  final routes = <String>[];
  final freshCpuAdmissions = <bool>[];
  bool failOnVulkan = false;
  bool failOnCpu = false;
  int calls = 0;
  String? lastExecutable;
  String? lastDevice;
  int? lastGpuLayers;
  int? lastBatchSize;
  int? lastUbatchSize;
  bool lastFlashAttention = false;
  bool? lastRejectTokenLimit;
  bool failOnCuda = false;
  bool partialCuda = false;
  Object? cudaFailure;
  void Function()? beforeCudaFailure;
  final preparedDevices = <String?>[];

  @override
  Future<void> prepare({required String executable, required String modelPath,
      required String sessionId, required int threads, String? device,
      int? batchSize, int? ubatchSize, bool flashAttention = false}) async {
    preparedDevices.add(device);
  }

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
    calls++;
    routes.add(device ?? p.basename(p.dirname(executable)));
    freshCpuAdmissions.add(requireFreshCpuAdmission);
    lastExecutable = executable;
    lastDevice = device;
    lastGpuLayers = gpuLayers;
    lastBatchSize = batchSize;
    lastUbatchSize = ubatchSize;
    lastFlashAttention = flashAttention;
    lastRejectTokenLimit = rejectTokenLimit;
    if (failOnCuda && device?.startsWith('CUDA') == true) {
      if (partialCuda) yield 'VISIBLE PARTIAL';
      beforeCudaFailure?.call();
      throw cudaFailure ?? StateError('simulated CUDA startup failure');
    }
    if (failOnVulkan && device?.startsWith('Vulkan') == true) {
      throw StateError('simulated Vulkan startup failure');
    }
    if (failOnCpu && device == null) {
      throw StateError('simulated CPU startup failure');
    }
    yield 'RESIDENT';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('strict Windows Live GPU ordering, CPU-only, and no legacy retry', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-live-strict-');
    try {
      final model = File(p.join(temp.path, 'model.gguf'));
      await model.writeAsBytes([71, 71, 85, 70]);
      for (final backend in ['modern', 'cuda', 'vulkan']) {
        final file = File(p.join(temp.path, 'runtime-$backend', 'llama-server.exe'));
        await file.parent.create();
        await file.writeAsString('fixture');
      }
      final cpu = p.join(temp.path, 'runtime-modern', 'llama-server.exe');
      final cuda = p.join(temp.path, 'runtime-cuda', 'llama-server.exe');
      final monitor = ResourceMonitor(sampler: () async => {
        'windowsSample': true, 'totalBytes': 16 << 30,
        'availableBytes': 8 << 30, 'windowsCommitAvailableBytes': 8 << 30,
      }, logger: (_) {});
      addTearDown(monitor.dispose);
      for (final scenario in ['gpu', 'cudaQaOff', 'vulkan', 'cpu', 'onlyCpu',
          'cpuFailure', 'cudaOnlyNoGpu', 'cudaOnlyEligible', 'noRuntime',
          'noResources']) {
        final resident = _RecordingResident(windowsResources:
            scenario == 'noResources' ? null : monitor)
          ..failOnCuda = ['vulkan', 'cpu', 'cpuFailure'].contains(scenario)
          ..failOnVulkan = ['cpu', 'cpuFailure'].contains(scenario)
          ..failOnCpu = scenario == 'cpuFailure';
        final cli = _RecordingCli();
        final provider = AssistantResidentLocalRuntimeProvider(
          delegate: cli, runtime: resident,
          executable: () => scenario == 'noRuntime' ? null :
            scenario.startsWith('cudaOnly') ? cuda : cpu,
          isWindowsHost: () => true, isModernWindowsHost: () => true,
          cudaQaEnabled: () => scenario != 'cudaQaOff',
          windowsCpuOnly: () => scenario == 'onlyCpu',
          gpuDeviceListing: (executable) async {
            if (scenario == 'cudaOnlyNoGpu') return '';
            return executable.contains('runtime-cuda')
              ? 'CUDA0: NVIDIA GPU (8192 MiB, 7000 MiB free)'
              : 'Vulkan0: NVIDIA GPU (8192 MiB, 7000 MiB free)';
          },
        );
        try {
          final result = await provider.streamWindowsLiveInference(
            request: InferenceRequest(sessionId: 'live-$scenario',
              prompt: 'Rispondi OK', modelId: 'qwen2_5_3b_instruct',
              modelPath: model.path, maxTokens: 16, isOffline: true),
            cancellationToken: CancellationToken(),
          ).toList();
          expect(cli.calls, 0, reason: scenario);
          final expected = switch (scenario) {
            'gpu' || 'cudaOnlyEligible' => ['CUDA0'],
            'vulkan' => ['CUDA0', 'Vulkan0'],
            'cudaQaOff' => ['Vulkan0'],
            'cpu' || 'cpuFailure' => ['CUDA0', 'Vulkan0', 'runtime-modern'],
            'onlyCpu' => ['runtime-modern'],
            _ => <String>[],
          };
          expect(resident.routes, expected, reason: scenario);
          expect(resident.freshCpuAdmissions,
            expected.map((route) => route == 'runtime-modern').toList(), reason: scenario);
          expect(result.last.isError,
            ['cpuFailure', 'cudaOnlyNoGpu', 'noRuntime', 'noResources'].contains(scenario),
            reason: scenario);
        } finally { await provider.dispose(); }
      }
    } finally { await temp.delete(recursive: true); }
  });

  test('strict Live fallback quarantine is request-local, not shared', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-live-quarantine-');
    try {
      final model = File(p.join(temp.path, 'model.gguf'));
      await model.writeAsBytes([71, 71, 85, 70]);
      for (final backend in ['modern', 'cuda', 'vulkan']) {
        final file = File(p.join(temp.path, 'runtime-$backend', 'llama-server.exe'));
        await file.parent.create();
        await file.writeAsString('fixture');
      }
      final cpu = p.join(temp.path, 'runtime-modern', 'llama-server.exe');
      final monitor = ResourceMonitor(sampler: () async => {
        'windowsSample': true, 'totalBytes': 16 << 30,
        'availableBytes': 8 << 30, 'windowsCommitAvailableBytes': 8 << 30,
      }, logger: (_) {});
      addTearDown(monitor.dispose);
      for (final scenario in ['liveVulkan', 'liveCpu', 'liveCancelled',
          'liveRevoked', 'livePartial', 'liveMemoryPressure', 'sharedFailure']) {
        final resident = _RecordingResident(windowsResources: monitor)
          ..failOnCuda = true
          ..failOnVulkan = ['liveCpu', 'sharedFailure'].contains(scenario)
          ..partialCuda = scenario == 'livePartial'
          ..cudaFailure = scenario == 'liveMemoryPressure'
              ? const WindowsMemoryPressure() : null;
        final cli = _RecordingCli();
        final cancel = CancellationToken();
        var cudaQaEligible = true;
        final scope = LiveResidentSessionScope.forChat('fixture');
        final provider = AssistantResidentLocalRuntimeProvider(
          delegate: cli, runtime: resident, executable: () => cpu,
          isWindowsHost: () => true, isModernWindowsHost: () => true,
          cudaQaEnabled: () => cudaQaEligible,
          gpuDeviceListing: (executable) async =>
              executable.contains('runtime-cuda')
                ? 'CUDA0: NVIDIA GPU (8192 MiB, 7000 MiB free)'
                : 'Vulkan0: NVIDIA GPU (8192 MiB, 7000 MiB free)',
        );
        InferenceRequest request(String sessionId, {bool live = false}) =>
            InferenceRequest(sessionId: sessionId, prompt: 'Rispondi OK',
              modelId: 'qwen2_5_3b_instruct', modelPath: model.path,
              maxTokens: 16, isOffline: true,
              liveResidentSessionKey: live
                ? scope.keyForModel('qwen2_5_3b_instruct', model.path) : null);
        try {
          if (scenario == 'liveCancelled') resident.beforeCudaFailure = cancel.cancel;
          if (scenario == 'liveRevoked') resident.beforeCudaFailure = scope.close;
          final first = await (scenario == 'sharedFailure'
            ? provider.streamInference(request: request('chat-first'), cancellationToken: cancel)
            : provider.streamWindowsLiveInference(
                request: request('voice_loop_first', live: true), cancellationToken: cancel)
          ).toList();
          final firstRoutes = switch (scenario) {
            'liveVulkan' => ['CUDA0', 'Vulkan0'],
            'liveCpu' || 'sharedFailure' => ['CUDA0', 'Vulkan0', 'runtime-modern'],
            _ => ['CUDA0'],
          };
          expect(resident.routes, firstRoutes, reason: scenario);
          expect(first.last.isError, !['liveVulkan', 'liveCpu', 'sharedFailure'].contains(scenario),
            reason: scenario);
          expect(resident.freshCpuAdmissions, firstRoutes.map((route) =>
            scenario == 'liveCpu' && route == 'runtime-modern').toList(), reason: scenario);
          if (scenario == 'liveCancelled' || scenario == 'liveRevoked') {
            expect(first.last.terminalState, InferenceTerminalState.cancelled, reason: scenario);
          }
          if (scenario == 'livePartial') {
            expect(first.any((response) => response.text.contains('VISIBLE PARTIAL')), isTrue);
          }
          resident
            ..failOnCuda = false
            ..failOnVulkan = false
            ..partialCuda = false
            ..cudaFailure = null
            ..beforeCudaFailure = null;
          resident.routes.clear();
          resident.freshCpuAdmissions.clear();
          // A new Chat and a Cantiere role use the same singleton instance.
          final chat = await provider.streamInference(request: request('chat-next'),
              cancellationToken: CancellationToken()).toList();
          final workshop = WorkshopResidentLocalRuntimeProvider(resident: provider, role: 'engineer',
            windowsBackendPreference: () => WorkshopWindowsBackendPreference.allowGpu);
          final build = await workshop.streamInference(request: request('workshop-next'),
              cancellationToken: CancellationToken()).toList();
          expect(chat.last.isError, isFalse, reason: scenario);
          expect(build.last.isError, isFalse, reason: scenario);
          expect(resident.routes, scenario == 'sharedFailure'
              ? ['runtime-modern', 'runtime-modern'] : ['CUDA0', 'CUDA0'], reason: scenario);
          expect(resident.freshCpuAdmissions, [false, false], reason: scenario);
          // When CUDA is not an eligible QA route, the ordinary Chat must
          // also retain Vulkan eligibility after strict Live fell back to CPU.
          cudaQaEligible = false;
          resident.routes.clear();
          final vulkanChat = await provider.streamInference(request: request('chat-vulkan'),
              cancellationToken: CancellationToken()).toList();
          expect(vulkanChat.last.isError, isFalse, reason: scenario);
          expect(resident.routes, scenario == 'sharedFailure'
              ? ['runtime-modern'] : ['Vulkan0'], reason: scenario);
          cudaQaEligible = true;
          // Ordinary selected-model preparation must likewise not inherit
          // an ephemeral Live backend failure. Preserve old shared quarantine.
          await provider.prepareSelectedModel(AiModel(
            id: 'phi3_5_mini', runtimeModelId: 'phi3_5_mini',
            displayName: 'Qwen fixture', fileName: 'model.gguf',
            downloadUrl: 'https://example.invalid/model.gguf', version: '1.0.0',
            sizeBytes: 4, description: 'fixture', isDownloaded: true,
            localPath: model.path, validationStatus: ModelValidationStatus.validatedOk,
          ));
          expect(resident.preparedDevices, scenario == 'sharedFailure' ? [] : ['CUDA0'],
              reason: scenario);
          expect(cli.calls, 0, reason: scenario);
        } finally {
          scope.close();
          await provider.dispose();
        }
      }
    } finally { await temp.delete(recursive: true); }
  });

  test('Windows Qwen2.5 3B uses resident inference instead of forced CLI', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-qwen-resident-');
    final model = File(p.join(temp.path, 'qwen.gguf'));
    await model.writeAsBytes(<int>[71, 71, 85, 70], flush: true);
    final cli = _RecordingCli();
    final resident = _RecordingResident();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: cli,
      runtime: resident,
      executable: () => 'fake-llama-server',
      isWindowsHost: () => true,
    );
    try {
      final responses = await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'windows-qwen',
          prompt: 'Rispondi OK',
          modelId: 'qwen2_5_3b_instruct',
          modelPath: model.path,
          maxTokens: 16,
          temperature: 0,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(cli.calls, 0);
      expect(resident.calls, 1);
      expect(responses.last.isFinal, isTrue);
      expect(responses.last.isError, isFalse);
      expect(responses.last.text, 'RESIDENT');
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });

  test('synthetic verification observes native completion on selected CUDA route', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-cuda-verification-');
    try {
      final cpu = File(p.join(temp.path, 'runtime-modern', 'llama-server.exe'));
      final cuda = File(p.join(temp.path, 'runtime-cuda', 'llama-server.exe'));
      await cpu.parent.create(recursive: true);
      await cuda.parent.create(recursive: true);
      await cpu.writeAsString('fixture');
      await cuda.writeAsString('fixture');
      final model = File(p.join(temp.path, 'model.gguf'));
      await model.writeAsBytes([71, 71, 85, 70]);
      final resident = _RecordingResident();
      final cli = _RecordingCli();
      final provider = AssistantResidentLocalRuntimeProvider(
        delegate: cli, runtime: resident, executable: () => cpu.path,
        isWindowsHost: () => true, isModernWindowsHost: () => true,
        cudaQaEnabled: () => true,
        gpuDeviceListing: (_) async => 'CUDA0: NVIDIA GPU (8192 MiB, 7000 MiB free)',
      );
      try {
        final chunks = await provider.streamVerificationInference(
          request: InferenceRequest(sessionId: 'runtime_self_test',
            prompt: 'Reply with the single word: OK', modelId: 'deepseek_r1_7b',
            modelPath: model.path, maxTokens: 4),
          cancellationToken: CancellationToken(),
        ).toList();
        expect(resident.lastDevice, 'CUDA0');
        expect(resident.lastRejectTokenLimit, isFalse);
        expect(cli.calls, 0);
        expect(chunks.last.terminalState, InferenceTerminalState.success);
      } finally { await provider.dispose(); }
    } finally { await temp.delete(recursive: true); }
  });

  test('Assistant chat decorator preserves resident Qwen completion',
      () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-chat-resident-');
    final model = File(p.join(temp.path, 'qwen.gguf'));
    await model.writeAsBytes(<int>[71, 71, 85, 70], flush: true);
    final cli = _RecordingCli();
    final resident = _RecordingResident();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: cli,
      runtime: resident,
      executable: () => 'fake-llama-server',
      isWindowsHost: () => true,
    );
    final assistant = AssistantWebContinuationLocalRuntimeProvider(delegate: provider);
    try {
      final responses = await assistant.streamInference(
        request: InferenceRequest(
          sessionId: 'chat-route',
          prompt: 'ciao',
          modelId: 'qwen2_5_3b_instruct',
          modelPath: model.path,
          maxTokens: 16,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(cli.calls, 0);
      expect(resident.calls, 1);
      expect(responses.last.isFinal, isTrue);
      expect(responses.last.isError, isFalse);
      expect(responses.last.text, 'RESIDENT');
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });

  test('unsigned CUDA QA bundle boots resident without runtime-modern', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-cuda-bootstrap-');
    try {
      final cudaDir = Directory(p.join(temp.path, 'runtime-cuda'));
      await cudaDir.create();
      final cudaServer = File(p.join(cudaDir.path, 'llama-server.exe'));
      await cudaServer.writeAsString('bundled CUDA executable fixture');

      final qa = AssistantResidentLocalRuntimeProvider.bundledWindowsServerFor(
        temp.path, modernWindows: true, cudaQaEnabled: true,
      );
      expect(p.normalize(qa!), p.normalize(cudaServer.path));

      // Stable and legacy Windows must not auto-open an old CUDA QA bundle.
      expect(AssistantResidentLocalRuntimeProvider.bundledWindowsServerFor(
        temp.path, modernWindows: true, cudaQaEnabled: false,
      ), isNull);
      expect(AssistantResidentLocalRuntimeProvider.bundledWindowsServerFor(
        temp.path, modernWindows: false, cudaQaEnabled: true,
      ), isNull);

      // When the official modern server exists, it remains preferred.
      final modernDir = Directory(p.join(temp.path, 'runtime-modern'));
      await modernDir.create();
      final modernServer = File(p.join(modernDir.path, 'llama-server.exe'));
      await modernServer.writeAsString('modern server fixture');
      expect(
        p.normalize(AssistantResidentLocalRuntimeProvider.bundledWindowsServerFor(
          temp.path, modernWindows: true, cudaQaEnabled: true,
        )!),
        p.normalize(modernServer.path),
      );
    } finally {
      await temp.delete(recursive: true);
    }
  });

  for (final selectedId in ['phi3_5_mini', 'qwen3_8b', 'custom-model.gguf']) {
  test('ASUS Windows selects CUDA for $selectedId with sufficient VRAM', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-cuda-route-');
    final runtimeModern = Directory('${temp.path}${Platform.pathSeparator}runtime-modern');
    final runtimeCuda = Directory('${temp.path}${Platform.pathSeparator}runtime-cuda');
    final runtimeVulkan = Directory('${temp.path}${Platform.pathSeparator}runtime-vulkan');
    await runtimeModern.create();
    await runtimeCuda.create();
    await runtimeVulkan.create();
    final cpuServer = File('${runtimeModern.path}${Platform.pathSeparator}llama-server.exe');
    final cudaServer = File('${runtimeCuda.path}${Platform.pathSeparator}llama-server.exe');
    final vulkanServer = File('${runtimeVulkan.path}${Platform.pathSeparator}llama-server.exe');
    await cpuServer.writeAsString('stub');
    await cudaServer.writeAsString('stub');
    await vulkanServer.writeAsString('stub');
    final model = File('${temp.path}${Platform.pathSeparator}model.gguf');
    await model.writeAsBytes(<int>[71, 71, 85, 70], flush: true);
    final cli = _RecordingCli();
    final resident = _RecordingResident();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: cli,
      runtime: resident,
      executable: () => cpuServer.path,
      isWindowsHost: () => true,
      isModernWindowsHost: () => true,
      cudaQaEnabled: () => true,
      gpuDeviceListing: (executable) async => p.normalize(executable) == p.normalize(cudaServer.path)
          ? 'CUDA0: NVIDIA GeForce RTX 4060 Laptop GPU (8192 MiB, 7000 MiB free)'
          : 'Vulkan0: NVIDIA GeForce RTX 4060 Laptop GPU (8192 MiB, 7000 MiB free)',
    );
    try {
      final responses = await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'asus-cuda-route',
          prompt: 'Reply OK',
          modelId: selectedId,
          modelPath: model.path,
          maxTokens: 16,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(cli.calls, 0);
      expect(resident.calls, 1);
      expect(p.normalize(resident.lastExecutable!), p.normalize(cudaServer.path));
      expect(resident.lastDevice, 'CUDA0');
      expect(resident.lastBatchSize, 512);
      expect(resident.lastUbatchSize, 256);
      expect(resident.lastFlashAttention, isTrue);
      expect(responses.last.text, 'RESIDENT');
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });

  }

  test('CPU-only mode bypasses GPU probes and applies to the next request', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-cpu-only-');
    try {
      Future<File> fixture(String dir) async {
        final file = File(p.join(temp.path, dir, 'llama-server.exe'));
        await file.parent.create();
        return file.writeAsString('fixture');
      }
      final cpu = await fixture('runtime-modern');
      final cuda = await fixture('runtime-cuda');
      await fixture('runtime-vulkan');
      final model = await File(p.join(temp.path, 'model.gguf'))
          .writeAsBytes([71, 71, 85, 70]);
      final resident = _RecordingResident();
      final cli = _RecordingCli();
      var cpuOnly = true;
      var probes = 0;
      final provider = AssistantResidentLocalRuntimeProvider(
        delegate: cli,
        runtime: resident,
        executable: () => cpu.path,
        isWindowsHost: () => true,
        isModernWindowsHost: () => true,
        windowsCpuOnly: () => cpuOnly,
        cudaQaEnabled: () => true,
        gpuDeviceListing: (_) async {
          probes++;
          return 'CUDA0: NVIDIA GPU (8192 MiB, 7000 MiB free)';
        },
      );
      try {
        Future<List<InferenceResponse>> reply() => provider.streamInference(
          request: InferenceRequest(sessionId: 'cpu-only', prompt: 'Reply OK',
            modelId: 'qwen2_5_3b_instruct', modelPath: model.path, maxTokens: 16),
          cancellationToken: CancellationToken(),
        ).toList();
        expect((await reply()).last.isError, isFalse);
        expect(probes, 0);
        expect(resident.lastExecutable, cpu.path);
        expect(resident.lastDevice, isNull);
        expect(resident.lastGpuLayers, 0);
        cpuOnly = false;
        expect((await reply()).last.isError, isFalse);
        expect(probes, 1);
        expect(p.normalize(resident.lastExecutable!), p.normalize(cuda.path));
        expect(resident.lastDevice, 'CUDA0');
        expect(cli.calls, 0);
      } finally {
        await provider.dispose();
      }
    } finally {
      await temp.delete(recursive: true);
    }
  });

  test('CUDA resident startup failure falls back to Vulkan without CLI', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-cuda-fallback-');
    final runtimeModern = Directory('${temp.path}${Platform.pathSeparator}runtime-modern');
    final runtimeCuda = Directory('${temp.path}${Platform.pathSeparator}runtime-cuda');
    final runtimeVulkan = Directory('${temp.path}${Platform.pathSeparator}runtime-vulkan');
    await runtimeModern.create();
    await runtimeCuda.create();
    await runtimeVulkan.create();
    final cpuServer = File('${runtimeModern.path}${Platform.pathSeparator}llama-server.exe');
    final cudaServer = File('${runtimeCuda.path}${Platform.pathSeparator}llama-server.exe');
    final vulkanServer = File('${runtimeVulkan.path}${Platform.pathSeparator}llama-server.exe');
    await cpuServer.writeAsString('stub');
    await cudaServer.writeAsString('stub');
    await vulkanServer.writeAsString('stub');
    final model = File('${temp.path}${Platform.pathSeparator}model.gguf');
    await model.writeAsBytes(<int>[71, 71, 85, 70], flush: true);
    final cli = _RecordingCli();
    final resident = _RecordingResident()..failOnCuda = true;
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: cli,
      runtime: resident,
      executable: () => cpuServer.path,
      isWindowsHost: () => true,
      isModernWindowsHost: () => true,
      cudaQaEnabled: () => true,
      gpuDeviceListing: (executable) async => p.normalize(executable) == p.normalize(cudaServer.path)
          ? 'CUDA0: NVIDIA GeForce RTX 4060 Laptop GPU (8192 MiB, 7000 MiB free)'
          : 'Vulkan0: NVIDIA GeForce RTX 4060 Laptop GPU (8192 MiB, 7000 MiB free)',
    );
    try {
      final responses = await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'asus-cuda-fallback',
          prompt: 'Reply OK',
          modelId: 'phi3_5_mini',
          modelPath: model.path,
          maxTokens: 16,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(cli.calls, 0);
      expect(resident.calls, 2);
      expect(p.normalize(resident.lastExecutable!), p.normalize(vulkanServer.path));
      expect(resident.lastDevice, 'Vulkan0');
      expect(responses.last.isError, isFalse);
      expect(responses.last.text, 'RESIDENT');
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });

  test('Windows measured resident model retains its existing path', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-resident-');
    final model = File('${temp.path}${Platform.pathSeparator}model.gguf');
    await model.writeAsBytes(<int>[71, 71, 85, 70], flush: true);
    final cli = _RecordingCli();
    final resident = _RecordingResident();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: cli,
      runtime: resident,
      executable: () => 'fake-llama-server',
      isWindowsHost: () => true,
    );
    try {
      final responses = await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'windows-measured',
          prompt: 'Reply OK',
          modelId: 'phi3_5_mini',
          modelPath: model.path,
          maxTokens: 16,
          temperature: 0,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(cli.calls, 0);
      expect(resident.calls, 1);
      expect(responses.last.isFinal, isTrue);
      expect(responses.last.text, 'RESIDENT');
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });

  test('Windows TinyLlama still exercises the resident server', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-tiny-resident-');
    final model = File('${temp.path}${Platform.pathSeparator}model.gguf');
    await model.writeAsBytes(<int>[71, 71, 85, 70], flush: true);
    final cli = _RecordingCli();
    final resident = _RecordingResident();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: cli,
      runtime: resident,
      executable: () => 'fake-llama-server',
      isWindowsHost: () => true,
    );
    try {
      final responses = await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'tinyllama-smoke',
          prompt: 'Reply OK',
          modelId: 'tinyllama',
          modelPath: model.path,
          maxTokens: 16,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(cli.calls, 0);
      expect(resident.calls, 1);
      expect(responses.last.isFinal, isTrue);
      expect(responses.last.text, 'RESIDENT');
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });

  test('Windows imported Qwen2.5 GGUF also uses resident engine', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-qwen-import-');
    final model = File(p.join(temp.path, 'qwen-import.gguf'));
    await model.writeAsBytes(<int>[71, 71, 85, 70], flush: true);
    final cli = _RecordingCli();
    final resident = _RecordingResident();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: cli,
      runtime: resident,
      executable: () => 'fake-llama-server',
      isWindowsHost: () => true,
    );
    try {
      final responses = await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'windows-qwen-import',
          prompt: 'ciao',
          modelId: 'qwen2.5-3b-instruct-q4_k_m.gguf',
          modelPath: model.path,
          maxTokens: 16,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(cli.calls, 0);
      expect(resident.calls, 1);
      expect(responses.last.isFinal, isTrue);
      expect(responses.last.text, 'RESIDENT');
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });

  test('non-Windows Qwen retains the previous resident route', () async {
    final temp = await Directory.systemTemp.createTemp('aivexus-resident-');
    final model = File('${temp.path}${Platform.pathSeparator}model.gguf');
    await model.writeAsBytes(<int>[71, 71, 85, 70], flush: true);
    final cli = _RecordingCli();
    final resident = _RecordingResident();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: cli,
      runtime: resident,
      executable: () => 'fake-llama-server',
      isWindowsHost: () => false,
    );
    try {
      final responses = await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'non-windows-qwen',
          prompt: 'Reply OK',
          modelId: 'qwen2_5_3b_instruct',
          modelPath: model.path,
          maxTokens: 16,
          temperature: 0,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(cli.calls, 0);
      expect(resident.calls, 1);
      expect(responses.last.isFinal, isTrue);
      expect(responses.last.text, 'RESIDENT');
    } finally {
      await provider.dispose();
      await temp.delete(recursive: true);
    }
  });
}
