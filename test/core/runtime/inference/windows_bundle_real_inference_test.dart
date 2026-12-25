import 'dart:async';
import 'dart:io';

import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_llama_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

// Smoke-only numeric settings. Never include the raw argument vector, prompt,
// model path or environment (even though this particular fixture is synthetic).
String _numericSettings(List<String> arguments) {
  const options = <String, String>{
    '-c': 'context', '-t': 'threads', '-ngl': 'gpu_layers',
    '-n': 'max_tokens', '--temp': 'temperature', '--top-p': 'top_p',
    '--top-k': 'top_k', '--repeat-penalty': 'repeat_penalty',
  };
  final values = <String>[];
  for (final option in options.entries) {
    final index = arguments.indexOf(option.key);
    final raw = index >= 0 && index + 1 < arguments.length
        ? arguments[index + 1]
        : '';
    final safe = RegExp(r'^-?\d{1,8}(?:\.\d{1,8})?$').hasMatch(raw)
        ? raw
        : 'unavailable';
    values.add('${option.value}=$safe');
  }
  return values.join(' ');
}

class _BundledProvider extends LocalRuntimeProvider {
  _BundledProvider(this.helper, ResourceMonitor resources)
      : super(windowsResources: resources);
  final String helper;
  @override
  Future<Process> startRuntimeProcess(String executable, List<String> arguments) {
    final resolved = WindowsLlamaRuntime.resolveExecutable(
      appExecutable: File(helper).parent.path + r'\ai_orchestrator.exe',
      environment: {
        'LLAMA_CPP_EXECUTABLE': r'C:\missing\old-workaround.exe',
        if (Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN'] == '1')
          'AI_ORCHESTRATOR_WINDOWS_MODERN_RUNTIME': '1',
      },
      windowsVersion: Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN'] == '1' ? 'Windows 11 10.0' : 'Windows 7 6.1',
    );
    if (Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN'] == '1') {
      expect(resolved, contains(r'\runtime-modern\'));
    }
    final modern = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN'] == '1';
    if (!modern) {
      return Process.start(resolved, arguments, workingDirectory: Directory.systemTemp.path);
    }
    final start = DateTime.now().toUtc();
    final timer = Stopwatch()..start();
    stdout.writeln('WINDOWS_GGUF_SMOKE_START utc=${start.toIso8601String()} '
        'processors=${Platform.numberOfProcessors} ${_numericSettings(arguments)}');
    // Keep the actual binary, arguments, environment and working directory.
    // Observing the exit Future does not consume either output stream.
    return Process.start(resolved, arguments, workingDirectory: Directory.systemTemp.path)
        .then((process) {
      unawaited(process.exitCode.then<void>((code) {
        stdout.writeln('WINDOWS_GGUF_SMOKE_EXIT utc=${DateTime.now().toUtc().toIso8601String()} '
            'elapsed_ms=${timer.elapsedMilliseconds} exit_code=$code');
      }));
      return process;
    });
  }
}

void main() {
  final helper = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_HELPER'];
  final model = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODEL'];
  test('smoke diagnostics emit only numeric allowlisted settings', () {
    final settings = _numericSettings([
      '-m', 'synthetic-private-path',
      '-p', 'synthetic-private-prompt',
      '-n', '8', '-c', '4096', '-t', '4', '-ngl', '0',
      '--temp', '0.0', '--top-p', 'not-an-allowed-value',
    ]);
    expect(settings, contains('context=4096 threads=4 gpu_layers=0 max_tokens=8'));
    expect(settings, contains('temperature=0.0 top_p=unavailable'));
    expect(settings, isNot(contains('synthetic-private')));
    expect(settings, isNot(contains('not-an-allowed-value')));
  });

  test('bundled Windows provider generates real GGUF text repeatedly', () async {
    // Native engine is real; the Flutter test runner has no resource MethodChannel.
    // Supply deterministic admission telemetry, not a purported hardware reading.
    final resources = ResourceMonitor(sampler: () async => <Object?, Object?>{
      'windowsSample': true, 'totalBytes': 16 * 1073741824,
      'availableBytes': 8 * 1073741824, 'windowsCommitAvailableBytes': 8 * 1073741824,
    }, logger: (_) {});
    addTearDown(resources.dispose);
    final provider = _BundledProvider(helper!, resources);
    for (var turn = 0; turn < 2; turn++) {
      final responses = await provider.streamInference(
        request: InferenceRequest(
          sessionId: 'bundle-smoke-$turn', prompt: 'Once upon a time',
          modelId: 'tinyllama', modelPath: model, maxTokens: 8, temperature: 0,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      if (Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODERN'] == '1') {
        final finalResponse = responses.isEmpty ? null : responses.last;
        stdout.writeln('WINDOWS_GGUF_SMOKE_OUTPUT turn=$turn '
            'events=${responses.length} '
            'final_text_chars=${finalResponse?.text.length ?? 0} '
            'error_message_chars=${finalResponse?.errorMessage?.length ?? 0}');
      }
      expect(responses.last.isFinal, isTrue);
      expect(responses.last.isError, isFalse, reason: responses.last.errorMessage);
      expect(responses.last.text.trim(), isNotEmpty);
      expect(responses.last.text, isNot(contains('[end of text]')));
      expect(provider.isRuntimeVerified(modelPath: model), isTrue);
    }
  }, skip: !Platform.isWindows || helper == null || model == null,
     timeout: const Timeout(Duration(minutes: 3)));
}
