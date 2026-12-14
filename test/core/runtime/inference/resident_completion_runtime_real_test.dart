import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_completion_runtime.dart';
import 'package:ai_orchestrator/core/runtime/inference/resident_process_lease.dart';

class _NoCliProvider extends LocalRuntimeProvider {
  @override
  Future<Process> startRuntimeProcess(String executable, List<String> arguments) =>
      throw StateError('Resident smoke test must not fall back to CLI.');
}


class _CompletedRuntime extends ResidentCompletionRuntime {
  @override
  Stream<String> generate({
    required String executable, required String modelPath,
    required String sessionId, required String prompt, required int maxTokens,
    required double temperature, required double topP,
    required double repeatPenalty, required int threads,
    int? batchSize, int? ubatchSize, bool flashAttention = false,
    String? device, int? gpuLayers, required CancellationToken cancellation,
    void Function(int cached, int evaluated)? onPromptUsage,
    bool rejectTokenLimit = false,
  }) async* {
    expect(rejectTokenLimit, isTrue);
    yield 'OK';
  }
}

// This is a real loopback integration test. The default widget-test binding
// replaces HttpClient with an HTTP-400 fake, including localhost requests.
class _RealRuntimeBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void main() {
  _RealRuntimeBinding();
  final helper = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_HELPER'];
  final model = Platform.environment['AI_ORCHESTRATOR_WINDOWS_SMOKE_MODEL'];
  final server = helper == null ? null : p.join(p.dirname(helper), 'runtime-modern', 'llama-server.exe');
  final skip = !Platform.isWindows || server == null || model == null || !File(server).existsSync();

  test('shutdown waits for confirmed forced exit and reports unconfirmed exit', () async {
    final exit = Completer<int>();
    final signals = <bool>[];
    final shutdown = ResidentCompletionRuntime.confirmExit(
      exitCode: exit.future, timeout: const Duration(milliseconds: 10),
      terminate: (force) {
        signals.add(force);
        if (force) exit.complete(0);
      },
    );
    await shutdown;
    expect(signals, [false, true]);
    final stuck = Completer<int>();
    final stuckSignals = <bool>[];
    await expectLater(ResidentCompletionRuntime.confirmExit(
      exitCode: stuck.future, terminate: stuckSignals.add,
      timeout: const Duration(milliseconds: 10)),
      throwsA(isA<ResidentRuntimeShutdownPending>()));
    expect(stuckSignals, [false, true]);
    stuck.complete(0);
  });

  test('closing the Windows lifetime lease terminates only its child process', () async {
    final child = await Process.start('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 60']);
    ResidentProcessLease? lease;
    try {
      lease = ResidentProcessLease.attach(child.pid);
      expect(lease, isNotNull);
      lease!.close();
      await child.exitCode.timeout(const Duration(seconds: 5));
    } finally {
      lease?.close();
      child.kill();
    }
  }, skip: !Platform.isWindows);

  test('real resident cache is reused only within one conversation', () async {
    final runtime = ResidentCompletionRuntime();
    final cached = <int>[];
    Future<String> generate(String session, String prompt) => runtime.generate(
      executable: server!, modelPath: model!, sessionId: session, prompt: prompt,
      maxTokens: 8, temperature: 0, topP: 0.9, repeatPenalty: 1.1, threads: 2, batchSize: 128,
      cancellation: CancellationToken(), onPromptUsage: (cache, evaluated) => cached.add(cache),
    ).join();
    try {
      print('Resident cache check: first request');
      await runtime.prepare(executable: server!, modelPath: model!,
          sessionId: 'one', threads: 2, batchSize: 128);
      final preparedProcess = runtime.processId;
      expect(preparedProcess, isNotNull);
      final first = await generate('one', 'Once upon a time');
      expect(runtime.processId, preparedProcess, reason: 'The first real request must reuse the prepared engine.');
      expect(first.trim(), isNotEmpty);
      final firstMetrics = runtime.lastGenerationMetrics;
      expect(firstMetrics, isNotNull);
      expect(firstMetrics!.generatedTokens, greaterThan(0));
      expect(firstMetrics.generatedTokens, lessThanOrEqualTo(8));
      expect(firstMetrics.decodeMilliseconds, greaterThan(0));
      expect(firstMetrics.tokensPerSecond, greaterThan(0));
      expect(cached.first, 0, reason: 'Preparation must not add synthetic conversation tokens.');
      print('Resident cache check: warm request');
      final second = await generate('one', 'Once upon a time$first');
      expect(second.trim(), isNotEmpty);
      expect(runtime.lastGenerationMetrics, isNotNull);
      expect(identical(runtime.lastGenerationMetrics, firstMetrics), isFalse);
      expect(cached[1], greaterThan(0));
      print('Resident cache check: new conversation');
      // Explicitly exercise coalesced shutdown before loading a new model.
      final firstClose = runtime.releaseForAdmission();
      await Future.wait([firstClose, runtime.close()]);
      expect(runtime.processId, isNull);
      await generate('two', 'Once upon a time');
      expect(cached[2], 0, reason: 'A different conversation must not inherit KV state.');
      final cancelled = CancellationToken()..cancel();
      await expectLater(runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'two',
        prompt: 'Once upon a time', maxTokens: 8, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2,
        cancellation: cancelled,
      ).join(), throwsStateError);
      expect(runtime.lastGenerationMetrics, isNull);
      await generate('two', 'Once upon a time');
      expect(runtime.lastGenerationMetrics, isNotNull);
      await expectLater(runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'two',
        prompt: 'Once upon a time', maxTokens: 8, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2, batchSize: 0,
        cancellation: CancellationToken(),
      ).join(), throwsArgumentError);
      expect(runtime.lastGenerationMetrics, isNull);
    } finally { await runtime.close(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('Solo CPU starts the actual modern resident and never uses the CLI', () async {
    final delegate = _NoCliProvider();
    final runtime = ResidentCompletionRuntime();
    final provider = AssistantResidentLocalRuntimeProvider(
      delegate: delegate,
      runtime: runtime,
      executable: () => server,
      isWindowsHost: () => true,
      isModernWindowsHost: () => true,
      windowsCpuOnly: () => true,
    );
    try {
      // The tiny fixture is not a chat model. Verify the raw completion even
      // when it uses its full token budget instead of giving a natural EOS.
      final chunks = await provider.streamVerificationInference(
        request: InferenceRequest(
          sessionId: 'solo-cpu-smoke',
          prompt: 'Once upon a time',
          modelId: 'tinyllama',
          modelPath: model,
          maxTokens: 8,
          temperature: 0,
        ),
        cancellationToken: CancellationToken(),
      ).toList();
      expect(chunks.any((chunk) => !chunk.isFinal && !chunk.isError &&
          chunk.text.trim().isNotEmpty), isTrue);
      expect(chunks.last.isFinal, isTrue);
      expect(chunks.last.isError, isFalse);
      expect(delegate.isRuntimeVerified(modelPath: model), isTrue);
    } finally {
      await provider.dispose();
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('real Assistant wrapper reports a token cap without CLI fallback', () async {
    final delegate = _NoCliProvider();
    final provider = AssistantResidentLocalRuntimeProvider(delegate: delegate, executable: () => server);
    try {
      final chunks = await provider.streamInference(request: InferenceRequest(
        sessionId: 'wrapper', prompt: 'Once upon a time', modelId: 'tinyllama',
        modelPath: model, maxTokens: 1, temperature: 0,
      ), cancellationToken: CancellationToken()).toList();
      expect(chunks.last.isError, isTrue);
      expect(chunks.last.errorMessage, contains('generation limit'));
      expect(chunks.where((chunk) => chunk.isFinal && !chunk.isError), isEmpty);
      expect(delegate.isRuntimeVerified(modelPath: model), isFalse);
    } finally { await provider.dispose(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));



  test('Assistant still verifies and completes an uncapped answer', () async {
    final delegate = _NoCliProvider();
    final provider = AssistantResidentLocalRuntimeProvider(
        delegate: delegate, runtime: _CompletedRuntime(), executable: () => server);
    try {
      final chunks = await provider.streamInference(request: InferenceRequest(
        sessionId: 'complete', prompt: 'Reply OK', modelId: 'tinyllama',
        modelPath: model, maxTokens: 128, temperature: 0,
      ), cancellationToken: CancellationToken()).toList();
      expect(chunks.last.isFinal, isTrue);
      expect(chunks.last.isError, isFalse);
      expect(chunks.last.text, 'OK');
      expect(delegate.isRuntimeVerified(modelPath: model), isTrue);
    } finally { await provider.dispose(); }
  }, skip: skip);

  test('opted-in token cap preserves the engine for a subsequent request', () async {
    final runtime = ResidentCompletionRuntime();
    try {
      await runtime.prepare(executable: server!, modelPath: model!,
          sessionId: 'limit', threads: 2);
      final process = runtime.processId;
      await expectLater(runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'limit',
        prompt: 'Once upon a time', maxTokens: 1, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2,
        rejectTokenLimit: true, cancellation: CancellationToken(),
      ).join(), throwsA(isA<ResidentGenerationLimitReached>()));
      expect(runtime.processId, process);
      expect(runtime.lastGenerationMetrics, isNull);
      final following = await runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'limit',
        prompt: 'Once upon a time', maxTokens: 8, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2,
        cancellation: CancellationToken(),
      ).join();
      expect(following.trim(), isNotEmpty);
      expect(runtime.processId, process);
    } finally { await runtime.close(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('real resident consumer cancellation drains before next generation', () async {
    final runtime = ResidentCompletionRuntime();
    final token = CancellationToken();
    final stream = runtime.generate(
      executable: server!, modelPath: model!, sessionId: 'consumer-cancel',
      prompt: 'Once upon a time', maxTokens: 1000, temperature: 0,
      topP: 0.9, repeatPenalty: 1.1, threads: 2, cancellation: token,
    );
    final iterator = StreamIterator<String>(stream);
    try {
      expect(await iterator.moveNext(), isTrue);
      expect(runtime.processId, isNotNull);
      await iterator.cancel();
      // No explicit token cancellation: stopping the consumer alone must
      // close the incomplete native generation before admitting another.
      expect(token.isCancelled, isFalse);
      expect(runtime.processId, isNull);
      expect(runtime.lastGenerationMetrics, isNull);
      final following = await runtime.generate(
        executable: server!, modelPath: model!, sessionId: 'consumer-cancel',
        prompt: 'Once upon a time', maxTokens: 8, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2,
        cancellation: CancellationToken(),
      ).join();
      expect(following.trim(), isNotEmpty);
      expect(runtime.lastGenerationMetrics, isNotNull);
    } finally {
      await iterator.cancel();
      await runtime.close();
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));

  test('real resident request cancellation closes the active generation', () async {
    final runtime = ResidentCompletionRuntime();
    final token = CancellationToken();
    try {
      final stream = runtime.generate(executable: server!, modelPath: model!, sessionId: 'cancel',
        prompt: 'Once upon a time', maxTokens: 1000, temperature: 0,
        topP: 0.9, repeatPenalty: 1.1, threads: 2, cancellation: token);
      await expectLater(stream.map((value) { token.cancel(); return value; }).toList(), throwsA(anything));
      expect(token.isCancelled, isTrue);
      expect(runtime.lastGenerationMetrics, isNull);
    } finally { await runtime.close(); }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));
}
