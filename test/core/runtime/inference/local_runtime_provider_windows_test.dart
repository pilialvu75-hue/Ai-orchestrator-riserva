import 'dart:async';
import 'dart:io';

import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_memory_guard.dart';
import 'package:flutter_test/flutter_test.dart';

class _ProcessProvider extends LocalRuntimeProvider {
  _ProcessProvider(this.script, {ResourceMonitor? resources})
      : super(windowsResources: resources ?? _healthyResources());

  static ResourceMonitor _healthyResources() {
    final monitor = ResourceMonitor(sampler: () async => <Object?, Object?>{
      'windowsSample': true, 'totalBytes': 16 * 1073741824,
      'availableBytes': 8 * 1073741824, 'windowsCommitAvailableBytes': 8 * 1073741824,
    }, logger: (_) {});
    addTearDown(monitor.dispose);
    return monitor;
  }
  final String script;
  late String executable;
  late List<String> arguments;
  final started = Completer<Process>();

  @override
  Future<Process> startRuntimeProcess(String executable, List<String> arguments) async {
    this.executable = executable;
    this.arguments = arguments;
    final child = await Process.start('powershell.exe', ['-NoProfile', '-File', script]);
    started.complete(child);
    return child;
  }
}

void main() {
  test('modern Windows validation has no arbitrary 12 GiB file ceiling', () {
    const gib = 1024 * 1024 * 1024;
    expect(LocalRuntimeProvider.isAllowedModelFileSize(20 * gib, modernWindows: true), isTrue);
    expect(LocalRuntimeProvider.isAllowedModelFileSize(20 * gib, modernWindows: false), isFalse);
    expect(LocalRuntimeProvider.isAllowedModelFileSize(0, modernWindows: true), isFalse);
  });

  group('Windows process completion', () {
    late Directory temporary;
    late File model;
    setUp(() async {
      temporary = await Directory.systemTemp.createTemp('windows runtime spaces ');
      model = File('${temporary.path}/test model.gguf');
      await model.writeAsBytes([0x47, 0x47, 0x55, 0x46]);
    });
    tearDown(() async => temporary.delete(recursive: true));

    Future<_ProcessProvider> run(String body) async {
      final script = File('${temporary.path}/process.ps1');
      await script.writeAsString(body);
      final provider = _ProcessProvider(script.path);
      await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'windows-test', prompt: 'Calculate 17 * 23',
          modelId: 'phi3_5_mini', modelPath: model.path, maxTokens: 16,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      return provider;
    }

    test('CLI cold load cannot bypass CPU memory admission', () async {
      final script = File('${temporary.path}/must-not-start.ps1');
      final monitor = ResourceMonitor(sampler: () async => <Object?, Object?>{
        'windowsSample': true, 'totalBytes': 16 * 1073741824,
        'availableBytes': 1073741824, 'windowsCommitAvailableBytes': 8 * 1073741824,
      }, logger: (_) {});
      addTearDown(monitor.dispose);
      final provider = _ProcessProvider(script.path, resources: monitor);
      final responses = await provider.streamInference(
        request: InferenceRequest(sessionId: 'cpu-budget', prompt: 'OK',
          modelId: 'phi3_5_mini', modelPath: model.path, maxTokens: 16),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(provider.started.isCompleted, isFalse);
      expect(responses.last.isError, isTrue);
      expect(responses.last.errorMessage, WindowsMemoryPressure.cpuAdmissionMessage);
    });

    test('drains final buffered stdout before marking the runtime verified', () async {
      final provider = await run("[Console]::Out.Write('391 [end of text]'); exit 0");
      expect(provider.isRuntimeVerified(modelPath: model.path), isTrue);
      expect(provider.arguments, contains(model.path));
      expect(provider.arguments, contains('--no-conversation'));
      expect(provider.arguments, isNot(contains('--log-disable')));
    });

    test('reports CLI startup, first output and exit without exposing text', () async {
      final previousCount = RuntimeEventLog.instance.entries.length;
      await run("[Console]::Out.Write('synthetic secret test output'); exit 0");

      final timing = RuntimeEventLog.instance.entries
          .skip(previousCount)
          .map((entry) => entry.message)
          .where((message) => message.contains('backend=process_cli'))
          .toList();
      expect(
        timing.any((message) =>
            message.startsWith('[GENERATION_START]') &&
            message.contains('gpu_layers=0') &&
            message.contains('process_launch_ms=')),
        isTrue,
      );
      expect(
        timing.where((message) =>
            message.startsWith('[FIRST_TOKEN]') &&
            message.contains('first_visible_output_ms=')).length,
        1,
      );
      expect(
        timing.any((message) =>
            message.startsWith('[GENERATION_END]') &&
            message.contains('total_ms=') &&
            message.contains('exit_code=0')),
        isTrue,
      );
      expect(timing.join('\n'), isNot(contains('synthetic secret test output')));
      expect(timing.join('\n'), isNot(contains(model.path)));
    });

    test('real Windows CLI cancellation while preparing terminates its child before final state', () async {
      final script = File('${temporary.path}/sleeping-process.ps1');
      // Deliberately produce no stdout before the test has time to cancel.
      await script.writeAsString("Start-Sleep -Seconds 30; [Console]::Out.Write('MUST_NOT_APPEAR'); exit 0");
      final provider = _ProcessProvider(script.path);
      final token = CancellationToken();
      final previousCount = RuntimeEventLog.instance.entries.length;
      final output = provider.streamInference(
        request: InferenceRequest(
          sessionId: 'windows-stop-test', prompt: 'Synthetic stop test',
          modelId: 'phi3_5_mini', modelPath: model.path, maxTokens: 16,
        ),
        cancellationToken: token,
      ).toList();
      final child = await provider.started.future.timeout(const Duration(seconds: 15));
      var finished = false;
      try {
        // Wait for the production cancellation callback; do not mock an exit
        // or rely on having guessed the native process startup duration.
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!token.hasActiveListeners && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(token.hasActiveListeners, isTrue);
        token.cancel();
        final chunks = await output.timeout(const Duration(seconds: 15));
        final exit = await child.exitCode.timeout(const Duration(seconds: 2));
        finished = true;
        expect(exit, isNot(0));
        expect(chunks.where((c) => c.text.isNotEmpty), isEmpty);
        expect(chunks.last.isError, isTrue);
        expect(chunks.last.terminalState, InferenceTerminalState.cancelled);
        expect(provider.isRuntimeVerified(modelPath: model.path), isFalse);
        final events = RuntimeEventLog.instance.entries.skip(previousCount)
            .map((entry) => entry.message).toList();
        expect(events.any((event) => event.startsWith('[GENERATION_END] backend=process_cli') &&
            event.contains('first_visible_output_ms=-1') && event.contains('cancelled=true')), isTrue);
      } finally {
        if (!finished) {
          // The test owns this one synthetic process; always clean it up.
          child.kill();
          await child.exitCode.timeout(const Duration(seconds: 5));
          await output.timeout(const Duration(seconds: 5));
        }
      }
    });

    test('partial stdout plus a failed process is never marked verified', () async {
      final provider = await run("[Console]::Out.Write('partial'); exit 7");
      expect(provider.isRuntimeVerified(modelPath: model.path), isFalse);
    });

    test('successful exit without generated text is never marked verified', () async {
      final provider = await run('exit 0');
      expect(provider.isRuntimeVerified(modelPath: model.path), isFalse);
    });
  }, skip: !Platform.isWindows);
}
