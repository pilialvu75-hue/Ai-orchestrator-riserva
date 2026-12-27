import 'package:flutter/foundation.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_generation_metrics.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_gpu_metrics.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/runtime_state_controller.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/execution_hardware_controller.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/system_indicators_controller.dart';
import 'package:flutter/material.dart';
import 'package:ai_orchestrator/presentation/chat/components/resource_metrics_panel.dart';

class RuntimeMetricsWidget extends StatelessWidget {
  const RuntimeMetricsWidget({
    super.key,
    required this.runtimeState,
    required this.hardwareSnapshot,
    required this.systemIndicators,
    this.additionalMetrics = const <Widget>[],
    this.windowsGeneration,
    this.windowsGpuMetrics,
  });

  final LocalRuntimeState runtimeState;
  final HardwareSnapshot hardwareSnapshot;
  final SystemIndicatorsSnapshot systemIndicators;
  final List<Widget> additionalMetrics;

  /// Windows native generation telemetry, separate from a validation snapshot.
  final WindowsGenerationMetrics? windowsGeneration;
  final WindowsGpuMetrics? windowsGpuMetrics;

  Color _statusColor() {
    switch (runtimeState.status) {
      case LocalRuntimeStatus.inferencing:
      case LocalRuntimeStatus.streaming:
      case LocalRuntimeStatus.ready:
        return const Color(0xFF4ADE80);
      case LocalRuntimeStatus.loading:
      case LocalRuntimeStatus.tokenizing:
        return const Color(0xFFF9A826);
      case LocalRuntimeStatus.failed:
      case LocalRuntimeStatus.ffiMissing:
      case LocalRuntimeStatus.modelMissing:
      case LocalRuntimeStatus.runtimeUnavailable:
        return const Color(0xFFFF8A80);
      case LocalRuntimeStatus.completed:
      case LocalRuntimeStatus.stalled:
      case LocalRuntimeStatus.timedOut:
      case LocalRuntimeStatus.uninitialized:
        return Colors.white38;
    }
  }

  @override
  Widget build(BuildContext context) {
    final generation = windowsGeneration;
    final request = generation != null && generation.phase != 'idle'
        ? generation
        : null;
    // Windows validation is refreshed independently of inference. Never use a
    // stale validation snapshot as the status or counters of a real request.
    final validationMessage = runtimeState.message?.trim();
    final runtimeMessage = request != null && validationMessage != null && validationMessage.isNotEmpty
        ? 'Validation message (snapshot): $validationMessage'
        : validationMessage;
    final statusColor = request != null
        ? switch (request.phase) {
            'preparing' => const Color(0xFFF9A826),
            'streaming' || 'completed' => const Color(0xFF4ADE80),
            _ => const Color(0xFFFF8A80),
          }
        : _statusColor();
    final isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final isAndroidValidation = isAndroid &&
        runtimeState.status == LocalRuntimeStatus.ready;
    final isAndroidFailure = isAndroid &&
        runtimeState.status == LocalRuntimeStatus.failed;
    final isRuntimeReady =
        runtimeState.status != LocalRuntimeStatus.ffiMissing &&
            runtimeState.status != LocalRuntimeStatus.modelMissing &&
            runtimeState.status != LocalRuntimeStatus.runtimeUnavailable &&
            !isAndroidFailure;

    final runtimeLabel = request != null
        ? switch (request.phase) {
            'preparing' => 'preparing',
            'streaming' => 'active',
            'completed' => 'last inference successful',
            _ => 'last inference interrupted',
          }
        : generation != null
            ? 'validation: ${runtimeState.status.name}'
            : isAndroidValidation
                ? 'modello verificato; RAM controllata alla richiesta'
                : isAndroidFailure
                    ? 'errore; richiesta non completata'
                    : (isRuntimeReady ? 'ON' : 'OFF');
    final statusLabel = request != null
        ? '${request.phase.toUpperCase()} • ${request.phase == 'preparing' || request.phase == 'streaming' ? 'LOCAL inference' : 'last LOCAL inference'}'
        : '${isAndroidValidation ? 'MODELLO VERIFICATO' : runtimeState.status.name.toUpperCase()} • ${systemIndicators.runtimeModeName}';
    final tokenLabel = generation != null
        ? 'Tokens generated: ${request?.terminal?.generatedTokens ?? 'n/d'} (native)'
        : 'Tokens generated: ${runtimeState.tokensGenerated}';
    final elapsedMs = request?.elapsedMs;
    final elapsedLabel = generation != null
        ? 'Elapsed: ${elapsedMs == null ? 'n/d' : '$elapsedMs ms'}'
        : 'Elapsed: ${runtimeState.elapsed.inSeconds}s';

    return Material(
      color: Colors.transparent,
      child: Container(
        width: 240,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xFF090D14).withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white24),
          boxShadow: const <BoxShadow>[
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 10,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'RUNTIME METRICS',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.24),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                statusLabel,
                style: TextStyle(
                  color: isAndroidValidation ? const Color(0xFFF9A826) : statusColor,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              tokenLabel,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            Text(
              elapsedLabel,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const Divider(height: 16, thickness: 0.5),
            Text(
              'Local Runtime: $runtimeLabel',
              style: TextStyle(
                color: generation != null || isAndroidValidation || isAndroidFailure
                    ? (isAndroidValidation ? const Color(0xFFF9A826) : statusColor)
                    : isRuntimeReady
                        ? const Color(0xFF4ADE80)
                        : const Color(0xFFFF8A80),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              'Voice Engine: ${systemIndicators.voiceEngineActive ? 'ON' : 'OFF'}',
              style: TextStyle(
                color: systemIndicators.voiceEngineActive
                    ? const Color(0xFF4ADE80)
                    : const Color(0xFFFF8A80),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              'Backend compilato: ${hardwareSnapshot.gpuBackend.toUpperCase()}',
              style: const TextStyle(
                color: Colors.white54,
                fontSize: 11,
              ),
            ),
            if (request != null) ...[
              Text('Selected mode: ${systemIndicators.runtimeModeName}',
                  style: const TextStyle(color: Colors.white54, fontSize: 10)),
              Text('Route: ${request.route ?? 'n/d'}',
                  style: const TextStyle(color: Colors.white70, fontSize: 11)),
              Text('Validation snapshot (not live): ${runtimeState.status.name}',
                  style: const TextStyle(color: Colors.white54, fontSize: 10)),
            ],
            ResourceMetricsPanel(windowsGeneration: generation,
                windowsGpuMetrics: windowsGpuMetrics),
            if (runtimeMessage != null && runtimeMessage.isNotEmpty) ...[
              const Divider(height: 16, thickness: 0.5),
              Text(
                runtimeMessage,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white54, fontSize: 10),
              ),
            ],
            if (additionalMetrics.isNotEmpty) ...[
              const Divider(height: 16, thickness: 0.5),
              ...additionalMetrics,
            ],
          ],
        ),
      ),
    );
  }
}

/// Popup routes must subscribe to controllers, not capture their opening state.
class LiveRuntimeMetricsWidget extends StatelessWidget {
  const LiveRuntimeMetricsWidget({
    super.key,
    required this.runtime,
    required this.hardware,
    required this.system,
    this.windowsGeneration,
    this.windowsGpuMetrics,
  });
  final ValueListenable<ChatRuntimeSnapshot> runtime;
  final ValueListenable<HardwareSnapshot> hardware;
  final ValueListenable<SystemIndicatorsSnapshot> system;

  /// Optional injection for deterministic widget tests.
  final WindowsGenerationMetrics? windowsGeneration;
  final WindowsGpuMetrics? windowsGpuMetrics;

  @override
  Widget build(BuildContext context) {
    final generation = !kIsWeb && defaultTargetPlatform == TargetPlatform.windows
        ? windowsGeneration ?? WindowsGenerationMetrics.instance
        : null;
    return ListenableBuilder(
        listenable: Listenable.merge([
          runtime, hardware, system,
          if (generation != null) ...[generation, ResourceMonitor.instance],
        ]),
        builder: (context, _) => RuntimeMetricsWidget(
          runtimeState: runtime.value.state,
          hardwareSnapshot: hardware.value,
          systemIndicators: system.value,
          windowsGeneration: generation,
          windowsGpuMetrics: windowsGpuMetrics,
        ),
      );
  }
}
