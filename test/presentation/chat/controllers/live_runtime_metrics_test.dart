import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_generation_metrics.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_gpu_metrics.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:ai_orchestrator/presentation/chat/components/runtime_metrics_widget.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/runtime_state_controller.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/execution_hardware_controller.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/system_indicators_controller.dart';

void main() {
  testWidgets(
      'open metrics follows runtime, hardware and mode without reopening',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const channel = MethodChannel('com.aiorchestrator/resources');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => <String, Object>{
        'availableBytes': 3 << 30,
        'totalBytes': 8 << 30,
        'thresholdBytes': 256 << 20,
        'lowMemory': false,
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    final runtime = ValueNotifier(const ChatRuntimeSnapshot());
    final hardware = ValueNotifier(const HardwareSnapshot());
    final system =
        ValueNotifier(const SystemIndicatorsSnapshot(runtimeModeName: 'local'));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Align(
      alignment: Alignment.topLeft,
      child: LiveRuntimeMetricsWidget(
          runtime: runtime, hardware: hardware, system: system),
    ))));
    expect(find.text('Tokens generated: 0'), findsOneWidget);
    runtime.value = const ChatRuntimeSnapshot(
        state: LocalRuntimeState(status: LocalRuntimeStatus.ready,
            message: 'Qwen3 4B ready.'));
    await tester.pump();
    expect(find.text('MODELLO VERIFICATO • local'), findsOneWidget);
    expect(find.text('Local Runtime: modello verificato; RAM controllata alla richiesta'), findsOneWidget);
    expect(find.text('Local Runtime: ON'), findsNothing);
    const refusal = 'Memoria insufficiente per avviare Vulkan: '
        '1414 MiB disponibili, stima prudenziale minima 3284 MiB. '
        'Libera memoria o scegli un modello più leggero.';
    runtime.value = const ChatRuntimeSnapshot(
        state: LocalRuntimeState(status: LocalRuntimeStatus.failed,
            message: refusal));
    await tester.pump();
    expect(find.text('FAILED • local'), findsOneWidget);
    expect(find.text('Local Runtime: errore; richiesta non completata'), findsOneWidget);
    expect(find.text('Local Runtime: ON'), findsNothing);
    runtime.value = const ChatRuntimeSnapshot(
        state: LocalRuntimeState(
      status: LocalRuntimeStatus.streaming,
      tokensGenerated: 7,
      elapsed: Duration(seconds: 9),
    ));
    hardware.value = const HardwareSnapshot(gpuBackend: 'vulkan');
    system.value = const SystemIndicatorsSnapshot(runtimeModeName: 'cloud');
    await tester.pump();
    expect(find.text('Tokens generated: 7'), findsOneWidget);
    expect(find.text('Elapsed: 9s'), findsOneWidget);
    expect(find.text('STREAMING • cloud'), findsOneWidget);
    expect(find.text('Backend compilato: VULKAN'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    // Let the last bounded sensor request finish after the panel releases its lease.
    await tester.pump(const Duration(seconds: 1));
    runtime.dispose();
    hardware.dispose();
    system.dispose();
    expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Windows popup follows actual LOCAL engine, not stale validation',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const channel = MethodChannel('com.aiorchestrator/resources');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => <String, Object>{
        'availableBytes': 3 << 30,
        'totalBytes': 16 << 30,
        'windowsCommitAvailableBytes': 10 << 30,
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    final runtime = ValueNotifier(const ChatRuntimeSnapshot(
        state: LocalRuntimeState(status: LocalRuntimeStatus.runtimeUnavailable,
            message: 'Old validation result')));
    final hardware = ValueNotifier(const HardwareSnapshot(gpuBackend: 'vulkan'));
    final system = ValueNotifier(
        const SystemIndicatorsSnapshot(runtimeModeName: 'local'));
    final generation = WindowsGenerationMetrics();
    final gpu = WindowsGpuMetrics(sampler: () async => const []);

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Align(
      alignment: Alignment.topLeft,
      child: LiveRuntimeMetricsWidget(
          runtime: runtime, hardware: hardware, system: system,
          windowsGeneration: generation, windowsGpuMetrics: gpu),
    ))));
    expect(find.text('Local Runtime: validation: runtimeUnavailable'), findsOneWidget);
    expect(find.text('Tokens generated: n/d (native)'), findsOneWidget);

    final id = generation.begin()!;
    generation.selectRoute(id, 'cuda');
    await tester.pump();
    expect(find.text('PREPARING • LOCAL inference'), findsOneWidget);
    expect(find.text('Route: cuda'), findsOneWidget);
    expect(find.text('Local Runtime: preparing'), findsOneWidget);
    expect(find.text('Old validation result'), findsNothing);
    generation.firstText(id);
    await tester.pump();
    expect(find.text('STREAMING • LOCAL inference'), findsOneWidget);
    expect(find.text('Local Runtime: active'), findsOneWidget);

    generation.finish(id, success: true,
        stats: const ResidentGenerationMetrics(generatedTokens: 12, tokensPerSecond: 41.63));
    await tester.pump();
    expect(find.text('COMPLETED • last LOCAL inference'), findsOneWidget);
    expect(find.text('Local Runtime: last inference successful'), findsOneWidget);
    expect(find.text('Tokens generated: 12 (native)'), findsOneWidget);
    expect(find.text('Token nativi: 12'), findsOneWidget);
    expect(find.text('Token/s nativi: 41.63'), findsOneWidget);
    expect(find.text('Elapsed: ${generation.elapsedMs} ms'), findsOneWidget);

    // Mode switches and validation refreshes are distinct from the last
    // completed native LOCAL request.
    system.value = const SystemIndicatorsSnapshot(runtimeModeName: 'cloud');
    runtime.value = const ChatRuntimeSnapshot(
        state: LocalRuntimeState(status: LocalRuntimeStatus.ready));
    await tester.pump();
    expect(find.text('COMPLETED • last LOCAL inference'), findsOneWidget);
    expect(find.text('Selected mode: cloud'), findsOneWidget);

    final next = generation.begin()!;
    generation.selectRoute(next, 'process_cli');
    await tester.pump();
    expect(find.text('Tokens generated: n/d (native)'), findsOneWidget);
    expect(find.text('Route: process_cli'), findsOneWidget);
    generation.finish(next, success: true);
    await tester.pump();
    expect(find.text('Tokens generated: n/d (native)'), findsOneWidget);
    final stop = generation.begin()!;
    generation.finish(stop, success: false);
    await tester.pump();
    expect(find.text('INTERRUPTED • last LOCAL inference'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    generation.dispose();
    gpu.dispose();
    runtime.dispose();
    hardware.dispose();
    system.dispose();
    expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
