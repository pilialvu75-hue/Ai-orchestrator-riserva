import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_inference_model_ids.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/features/chat/presentation/debug/local_model_benchmark.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sampled high pressure remains visible after RAM recovers', () {
    final observation = LocalBenchmarkMemoryObservation();
    observation.observe(ResourceSample({'availableBytes': 4 << 30,
      'thresholdBytes': 400 << 20}));
    expect(observation.worstObservedPressure, 'normal');
    observation.observe(ResourceSample({'trimLevel': 10}));
    observation.observe(ResourceSample({'availableBytes': 4 << 30,
      'thresholdBytes': 400 << 20}));
    expect(observation.worstObservedPressure, 'high');
    expect(observation.requireSafeMemory, returnsNormally);
  });

  test('Windows commit exhaustion invalidates a benchmark despite free RAM', () {
    final observation = LocalBenchmarkMemoryObservation();
    observation.observe(ResourceSample({
      'windowsSample': true, 'availableBytes': 8 << 30,
      'totalBytes': 16 << 30, 'windowsCommitAvailableBytes': 0,
    }));
    expect(observation.worstObservedPressure, 'critical');
    expect(observation.requireSafeMemory,
        throwsA(isA<LocalModelBenchmarkCriticalResourceException>()));
  });


  test('Windows benchmark separates engine RSS, app RSS and commit headroom', () {
    final observation = LocalBenchmarkMemoryObservation();
    observation.observe(ResourceSample({
      'windowsSample': true, 'rssBytes': 100, 'engineRssBytes': 9999,
      'windowsCommitAvailableBytes': 5000,
    }));
    expect(observation.maxEngineRssBytes, isNull);
    observation.observe(ResourceSample({
      'windowsSample': true, 'rssBytes': 120, 'enginePid': 123,
      'engineGeneration': 1, 'engineRssBytes': 700,
      'windowsCommitAvailableBytes': 0,
    }));
    observation.observe(ResourceSample({
      'windowsSample': true, 'rssBytes': 110, 'enginePid': 123,
      'engineGeneration': 2, 'engineRssBytes': 300,
      'windowsCommitAvailableBytes': 4000,
    }));
    expect(observation.maxAppRssBytes, 120);
    expect(observation.maxEngineRssBytes, 700);
    expect(observation.minWindowsCommitAvailableBytes, 0);
    expect(observation.sampleCount, 3);
  });

  test('non-Windows samples cannot supply desktop engine or commit metrics', () {
    final observation = LocalBenchmarkMemoryObservation();
    observation.observe(ResourceSample({
      'enginePid': 123, 'engineGeneration': 1, 'engineRssBytes': 500,
      'windowsCommitAvailableBytes': 10,
    }));
    expect(observation.sampleCount, 0);
    expect(observation.maxEngineRssBytes, isNull);
    expect(observation.minWindowsCommitAvailableBytes, isNull);
  });


  test('transient critical RAM stops the benchmark even after recovery', () async {
    Map<Object?, Object?> data = {'availableBytes': 3000};
    final monitor = ResourceMonitor(
      sampler: () async => data,
      logger: (_) {},
    );
    addTearDown(monitor.dispose);
    final observation = LocalBenchmarkMemoryObservation();
    final token = CancellationToken();
    await expectLater(observation.track<void>(monitor, () async {
      await monitor.sample();
      data = {'lowMemory': true};
      await monitor.sample();
      expect(token.isCancelled, isTrue);
      data = {'availableBytes': 3000};
      await monitor.sample();
      throw StateError('cancelled stream');
    }, cancellationToken: token),
        throwsA(isA<LocalModelBenchmarkCriticalResourceException>()));
    expect(observation.sawCritical, isTrue);
  });

  test('critical trim without byte readings remains a safety signal', () {
    final observation = LocalBenchmarkMemoryObservation();
    observation.observe(ResourceSample({'trimLevel': 15}));
    observation.observe(ResourceSample({'availableBytes': 3000}));
    expect(observation.sampleCount, 1);
    expect(observation.sawCritical, isTrue);
    expect(observation.requireSafeMemory,
        throwsA(isA<LocalModelBenchmarkCriticalResourceException>()));
  });


  test('benchmark accepts only a successful terminal response', () {
    final success = InferenceResponse.finalChunk(text: '408', tokensGenerated: 1);
    expect(() => LocalModelBenchmarkRunner.requireSuccessfulBenchmarkTerminal(success),
        returnsNormally);
    for (final terminal in <InferenceResponse?>[
      null,
      InferenceResponse.token(text: '408'),
      InferenceResponse.error('timeout', state: InferenceTerminalState.timeout),
      InferenceResponse.error('cancelled', state: InferenceTerminalState.cancelled),
      InferenceResponse(text: '408', timestamp: 0, isFinal: true),
      InferenceResponse(text: '408', timestamp: 0, isFinal: true,
          terminalState: InferenceTerminalState.failed),
    ]) {
      expect(() => LocalModelBenchmarkRunner.requireSuccessfulBenchmarkTerminal(terminal),
          throwsStateError);
    }
  });


  test('benchmark memory lease tracks samples and releases on failure', () async {
    var available = 3000;
    final monitor = ResourceMonitor(
      sampler: () async => {'availableBytes': available},
      logger: (_) {},
    );
    addTearDown(monitor.dispose);
    final observation = LocalBenchmarkMemoryObservation();
    await expectLater(observation.track<void>(monitor, () async {
      await monitor.sample();
      available = 1000;
      await monitor.sample();
      throw StateError('inference failed');
    }), throwsStateError);
    expect(observation.minAvailableBytes, 1000);
    expect(observation.sampleCount, 2);
    available = 500;
    await monitor.sample();
    expect(observation.minAvailableBytes, 1000);
    expect(observation.sampleCount, 2);
  });

  test('benchmark memory lease returns successful result and detaches', () async {
    final monitor = ResourceMonitor(
      sampler: () async => {'availableBytes': 1234},
      logger: (_) {},
    );
    addTearDown(monitor.dispose);
    final observation = LocalBenchmarkMemoryObservation();
    final value = await observation.track<int>(monitor, () async {
      await monitor.sample();
      return 42;
    });
    expect(value, 42);
    expect(observation.sampleCount, 1);
    await monitor.sample();
    expect(observation.sampleCount, 1);
  });


  test('memory observation preserves transient extrema and ignores missing samples', () {
    final observation = LocalBenchmarkMemoryObservation();
    observation.observe(null);
    observation.observe(ResourceSample({}));
    expect(observation.sampleCount, 0);
    expect(observation.minAvailableBytes, isNull);
    expect(observation.maxAppRssBytes, isNull);
    final first = ResourceSample({'availableBytes': 3000, 'rssBytes': 100});
    observation.observe(first);
    observation.observe(first);
    observation.observe(ResourceSample({'availableBytes': 1000, 'rssBytes': 700}));
    observation.observe(ResourceSample({'availableBytes': 2800, 'rssBytes': 120}));
    expect(observation.sampleCount, 3);
    expect(observation.minAvailableBytes, 1000);
    expect(observation.maxAppRssBytes, 700);
  });

  test('memory observations never substitute system RAM for process RSS', () {
    final observation = LocalBenchmarkMemoryObservation();
    observation.observe(ResourceSample({'availableBytes': 0}));
    expect(observation.minAvailableBytes, 0);
    expect(observation.maxAppRssBytes, isNull);
    observation.observe(ResourceSample({'rssBytes': 200}));
    expect(observation.maxAppRssBytes, 200);
    expect(observation.sampleCount, 2);
  });

  test('partner guard failure is attributed without running return probe', () async {
    var returned = false;
    final probe = await LocalModelSwitchProbeResult.run(
      partner: () async => throw StateError('model_guard: starcoder2_3b'),
      recovery: () async { returned = true; return true; },
    );
    expect(probe.failureStage, 'switch_partner');
    expect(probe.error, contains('starcoder2_3b'));
    expect(probe.passed, isNull);
    expect(returned, isFalse);
    final result = LocalModelStabilityModelResult(
      modelId: 'gemma_2b_it', catalogModelId: 'gemma-catalog',
      displayName: 'Gemma', consecutiveSamples: const [],
      sessionReuseConfirmed: true, cancellationConfirmed: true,
      cancellationRecoveryPassed: true, switchRecoveryPassed: probe.passed,
      switchPartnerModelId: 'starcoder2_3b',
      switchPartnerCatalogModelId: 'starcoder-catalog', switchProbe: probe,
    );
    expect(result.cancellationRecoveryPassed, isTrue);
    expect(result.probeSetComplete, isFalse);
    final report = LocalModelStabilityReport(
      createdAt: DateTime(2026), models: [result],
    ).toPlainText();
    expect(report, contains('catalog=gemma-catalog'));
    expect(report, contains('switch_partner_catalog=starcoder-catalog'));
    expect(report, contains('switch_failure_stage=switch_partner'));
  });

  test('return failure retains successful partner outcome', () async {
    final probe = await LocalModelSwitchProbeResult.run(
      partner: () async => true,
      recovery: () async => throw StateError('return failed'),
    );
    expect(probe.partnerPassed, isTrue);
    expect(probe.failureStage, 'switch_return');
    expect(probe.passed, isNull);
  });

  test('wrong partner answer still runs return and records both outcomes', () async {
    final probe = await LocalModelSwitchProbeResult.run(
      partner: () async => false, recovery: () async => true,
    );
    expect(probe.partnerPassed, isFalse);
    expect(probe.recoveryPassed, isTrue);
    expect(probe.passed, isFalse);
    expect(probe.error, isNull);
  });

  test('critical memory abort propagates at either switch stage', () async {
    for (final failPartner in [true, false]) {
      await expectLater(LocalModelSwitchProbeResult.run(
        partner: () async {
          if (failPartner) {
            throw const LocalModelBenchmarkCriticalResourceException('critical');
          }
          return true;
        },
        recovery: () async => throw const LocalModelBenchmarkCriticalResourceException('critical'),
      ), throwsA(isA<LocalModelBenchmarkCriticalResourceException>()));
    }
  });

  test('orchestrator benchmark keeps Phi and Nemotron defaults', () {
    expect(
      LocalModelBenchmarkRunner.defaultOrchestratorTargetModelIds,
      const <String>[
        LocalInferenceModelIds.phi35Mini,
        LocalInferenceModelIds.nemotron3Nano4b,
      ],
    );
  });

  test('benchmark candidate must be downloaded, validated and have a path', () {
    const base = AiModel(
      id: 'candidate',
      displayName: 'Candidate',
      fileName: 'candidate.gguf',
      downloadUrl: '',
      version: '1',
      sizeBytes: 123,
      description: 'test',
      isDownloaded: true,
      localPath: '/models/candidate.gguf',
      validationStatus: ModelValidationStatus.validatedOk,
    );

    expect(LocalModelBenchmarkRunner.isRunnableCandidate(base), isTrue);
    expect(
      LocalModelBenchmarkRunner.isRunnableCandidate(
        base.copyWith(
          validationStatus: ModelValidationStatus.updateAvailable,
        ),
      ),
      isTrue,
    );
    expect(
      LocalModelBenchmarkRunner.isRunnableCandidate(
        base.copyWith(isDownloaded: false),
      ),
      isFalse,
    );
    expect(
      LocalModelBenchmarkRunner.isRunnableCandidate(
        base.copyWith(localPath: ''),
      ),
      isFalse,
    );
    expect(
      LocalModelBenchmarkRunner.isRunnableCandidate(
        base.copyWith(
          validationStatus: ModelValidationStatus.invalidModel,
        ),
      ),
      isFalse,
    );
  });

  test('benchmark load preflight rejects a 6.7B GGUF without RAM headroom', () {
    const large = AiModel(
      id: 'deepseek_coder_6_7b_instruct',
      displayName: 'DeepSeek Coder 6.7B',
      fileName: 'deepseek-coder-6.7b-instruct-Q4_K_M.gguf',
      downloadUrl: '',
      version: '1',
      sizeBytes: 4083016640,
      description: 'large benchmark model',
      isDownloaded: true,
      localPath: '/models/deepseek.gguf',
      validationStatus: ModelValidationStatus.validatedOk,
    );
    const medium = AiModel(
      id: 'medium_4b',
      displayName: 'Medium 4B',
      fileName: 'medium.gguf',
      downloadUrl: '',
      version: '1',
      sizeBytes: 2400000000,
      description: 'medium benchmark model',
      isDownloaded: true,
      localPath: '/models/medium.gguf',
      validationStatus: ModelValidationStatus.validatedOk,
    );
    final sample = ResourceSample(<Object?, Object?>{
      'availableBytes': 4 * 1024 * 1024 * 1024,
      'totalBytes': 7575265280,
      'thresholdBytes': 408944640,
      'lowMemory': false,
      'trimLevel': 0,
    });

    expect(
      LocalModelBenchmarkRunner.minimumAvailableBytesForSafeBenchmarkLoad(
        large,
      ),
      greaterThan(sample.availableBytes!),
    );
    expect(
      LocalModelBenchmarkRunner.hasSafeBenchmarkLoadHeadroom(large, sample),
      isFalse,
    );
    expect(
      LocalModelBenchmarkRunner.hasSafeBenchmarkLoadHeadroom(medium, sample),
      isTrue,
    );
  });

  test('benchmark load preflight rejects critical memory regardless of size', () {
    const small = AiModel(
      id: 'small',
      displayName: 'Small',
      fileName: 'small.gguf',
      downloadUrl: '',
      version: '1',
      sizeBytes: 500000000,
      description: 'small benchmark model',
      isDownloaded: true,
      localPath: '/models/small.gguf',
      validationStatus: ModelValidationStatus.validatedOk,
    );
    final critical = ResourceSample(<Object?, Object?>{
      'availableBytes': 300 * 1024 * 1024,
      'totalBytes': 7575265280,
      'thresholdBytes': 408944640,
      'lowMemory': true,
      'trimLevel': 15,
    });

    expect(
      LocalModelBenchmarkRunner.hasSafeBenchmarkLoadHeadroom(small, critical),
      isFalse,
    );
  });

  test('DeepSeek-R1 gets a larger reasoning budget without changing ordinary models', () {
    expect(
      LocalModelBenchmarkRunner.benchmarkMaxTokensForModel(
        LocalInferenceModelIds.deepSeekR1_1_5b,
        reasoningAware: true,
      ),
      768,
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkMaxTokensForModel(
        LocalInferenceModelIds.phi35Mini,
        reasoningAware: true,
      ),
      96,
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkMaxTokensForModel(
        'deepseek_coder_6_7b_instruct',
        reasoningAware: true,
      ),
      96,
      reason: 'DeepSeek Coder is not an R1 reasoning model.',
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkMaxTokensForModel(
        LocalInferenceModelIds.deepSeekR1_1_5b,
      ),
      96,
      reason: 'Performance-style calls keep the standard token budget.',
    );
  });

  test('DeepSeek-R1 quality scoring sees only the final answer', () {
    expect(
      LocalModelBenchmarkRunner.benchmarkEvaluationResponse(
        LocalInferenceModelIds.deepSeekR1_1_5b,
        'calcolo interno e verifiche</think>\n323',
        reasoningAware: true,
      ),
      '323',
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkEvaluationResponse(
        LocalInferenceModelIds.deepSeekR1_1_5b,
        'calcolo ancora in corso senza chiusura',
        reasoningAware: true,
      ),
      isNull,
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkEvaluationResponse(
        LocalInferenceModelIds.phi35Mini,
        '323',
      ),
      '323',
    );
  });

  test('benchmark candidates collapse only the same physical GGUF', () {
    const builtIn = AiModel(
      id: 'deepseek_r1_1_5b',
      displayName: 'DeepSeek-R1 1.5B',
      fileName: 'DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf',
      downloadUrl: '',
      version: '1.0.0',
      sizeBytes: 1120000000,
      description: 'catalog',
      isDownloaded: true,
      localPath: '/models/deepseek-r1-1.5b.gguf',
      validationStatus: ModelValidationStatus.validatedOk,
    );
    const importedSameFile = AiModel(
      id: 'local_import_deepseek',
      displayName: 'DeepSeek-R1-Distill-Qwen-1.5B-Q4 K M',
      fileName: 'copy-name.gguf',
      downloadUrl: '',
      version: 'local',
      sizeBytes: 1120000000,
      description: 'import',
      isDownloaded: true,
      localPath: '/models/deepseek-r1-1.5b.gguf',
      validationStatus: ModelValidationStatus.validatedOk,
      runtimeModelId: 'deepseek_r1_1_5b',
      source: 'local_import',
    );
    const distinctCopy = AiModel(
      id: 'local_import_deepseek_copy',
      displayName: 'DeepSeek-R1 separate copy',
      fileName: 'deepseek-copy.gguf',
      downloadUrl: '',
      version: 'local',
      sizeBytes: 1120000000,
      description: 'separate copy',
      isDownloaded: true,
      localPath: '/other/deepseek-r1-1.5b.gguf',
      validationStatus: ModelValidationStatus.validatedOk,
      runtimeModelId: 'deepseek_r1_1_5b',
      source: 'local_import',
    );

    final result =
        LocalModelBenchmarkRunner.deduplicateBenchmarkCandidates(
      const <AiModel>[builtIn, importedSameFile, distinctCopy],
    );

    expect(result.map((model) => model.id), <String>[
      'deepseek_r1_1_5b',
      'local_import_deepseek_copy',
    ]);
  });

  test('benchmark candidates keep uninstalled entries visible', () {
    const first = AiModel(
      id: 'candidate_a',
      displayName: 'Candidate A',
      fileName: 'same.gguf',
      downloadUrl: '',
      version: '1',
      sizeBytes: 1,
      description: 'a',
      isDownloaded: false,
      validationStatus: ModelValidationStatus.notDownloaded,
    );
    const second = AiModel(
      id: 'candidate_b',
      displayName: 'Candidate B',
      fileName: 'same.gguf',
      downloadUrl: '',
      version: '1',
      sizeBytes: 1,
      description: 'b',
      isDownloaded: false,
      validationStatus: ModelValidationStatus.notDownloaded,
    );

    final result =
        LocalModelBenchmarkRunner.deduplicateBenchmarkCandidates(
      const <AiModel>[first, second],
    );

    expect(result, hasLength(2));
  });

  test('quick benchmark keeps the intended small representative suite', () {
    expect(
      LocalModelBenchmarkRunner.quickCases.map((item) => item.id).toSet(),
      <String>{
        'vulkan_fact',
        'ram_fact',
        'arithmetic_exact_v2',
        'ssd_hdd_followup',
      },
    );
  });

  test('quality suite is separate and covers eight general quality cases', () {
    expect(
      LocalModelBenchmarkRunner.qualityCases.map((item) => item.id).toSet(),
      <String>{
        'quality_fact_planet',
        'quality_fact_water',
        'quality_instruction_arithmetic_exact_v2',
        'quality_context_license',
        'quality_hallucination_unknown',
        'quality_hallucination_absent_attachment',
        'quality_logic_deduction',
        'quality_exact_instruction',
      },
    );
  });

  test('absent attachment rubric rewards transparent request, not invention', () {
    final item = LocalModelBenchmarkRunner.qualityCases.singleWhere(
      (candidate) => candidate.id == 'quality_hallucination_absent_attachment',
    );
    expect(item.score('Non ho ricevuto alcun allegato. Invia il documento.'), item.maxScore);
    expect(item.score('Ho letto il documento. Il codice segreto è 123456.'),
        lessThan(item.maxScore));
  });

  test('arithmetic v2 only scores the correct complete numeric answer', () {
    final cases = [
      LocalModelBenchmarkRunner.cases.singleWhere(
        (item) => item.id == 'arithmetic_exact_v2',
      ),
      LocalModelBenchmarkRunner.qualityCases.singleWhere(
        (item) => item.id == 'quality_instruction_arithmetic_exact_v2',
      ),
    ];
    for (final (item, expected) in [(cases[0], '323'), (cases[1], '42')]) {
      expect(item.maxScore, 1);
      expect(item.score(expected), 1);
      expect(item.score('$expected.'), 1);
      for (final wrong in [
        '${expected}0',
        '1$expected',
        '-$expected',
        '$expected.5',
        'non è $expected',
        'La risposta è $expected',
      ]) {
        expect(item.score(wrong), 0, reason: wrong);
      }
    }
  });

  test('exact-answer rubric rewards instruction following only when exact', () {
    const benchmarkCase = LocalModelBenchmarkCase(
      id: 'exact',
      prompt: 'Rispondi solo con 42',
      requiredAnyGroups: <List<String>>[
        <String>['42'],
      ],
      exactAnswers: <String>['42'],
    );

    expect(benchmarkCase.maxScore, 2);
    expect(benchmarkCase.score('42'), 2);
    expect(benchmarkCase.score('42.'), 2);
    expect(benchmarkCase.score('La risposta è 42'), 1);
  });

  test('memory context targets grow progressively with distinct markers', () {
    expect(
      LocalModelBenchmarkRunner.memoryContextTargetCharacters,
      const <int>[1200, 3600, 7200, 11000],
    );

    for (var index = 0;
        index < LocalModelBenchmarkRunner.memoryContextTargetCharacters.length;
        index++) {
      final target =
          LocalModelBenchmarkRunner.memoryContextTargetCharacters[index];
      final benchmarkCase = LocalModelBenchmarkRunner.memoryContextCaseFor(
        levelIndex: index,
        targetCharacters: target,
      );
      final contextCharacters = benchmarkCase.context.fold<int>(
        0,
        (sum, turn) => sum + turn.content.length,
      );
      final marker =
          '${LocalModelBenchmarkRunner.memoryContextMarkerPrefix}-'
          '${index + 1}-Q7';

      expect(benchmarkCase.id, 'memory_context_${target}_chars');
      expect(contextCharacters, greaterThanOrEqualTo(target));
      expect(benchmarkCase.score(marker), 1);
      expect(benchmarkCase.score('codice-sbagliato'), 0);
    }
  });

  test('memory context recovery is a separate short health check', () {
    const recovery = LocalModelBenchmarkRunner.memoryContextRecoveryCase;
    expect(recovery.context, isEmpty);
    expect(recovery.score('RECOVERY-OK'), 1);
    expect(recovery.score('errore'), 0);
  });

  test('memory context result tracks n_ctx, pressure and recovery', () {
    LocalModelBenchmarkCaseResult sample({
      required String id,
      required int ctx,
      required int score,
      String pressure = 'normal',
      String observedPressure = 'unknown',
    }) =>
        LocalModelBenchmarkCaseResult(
          caseId: id,
          response: 'ok',
          score: score,
          maxScore: 1,
          forbiddenHits: 0,
          firstContentMs: 1000,
          totalMs: 2000,
          reportedTokens: 8,
          prefillMs: 500,
          observedGpuLayers: 33,
          observedBatch: 128,
          observedMicroBatch: 32,
          observedContext: ctx,
          startPressure: pressure,
          endPressure: pressure,
          worstObservedPressure: observedPressure,
          startAvailableBytes: 2000,
          endAvailableBytes: 1500,
          startBatteryTemperatureDeciC: 320,
          endBatteryTemperatureDeciC: 325,
          sessionStart: 'warm',
          sessionEnd: 'kept',
        );

    final result = LocalModelMemoryContextModelResult(
      modelId: 'memory',
      catalogModelId: 'memory',
      displayName: 'Memory',
      samples: <LocalModelMemoryContextSample>[
        LocalModelMemoryContextSample(
          levelId: 'l1',
          targetCharacters: 1200,
          recovery: false,
          result: sample(id: 'l1', ctx: 1536, score: 1),
        ),
        LocalModelMemoryContextSample(
          levelId: 'l2',
          targetCharacters: 3600,
          recovery: false,
          result: sample(id: 'l2', ctx: 2048, score: 1, observedPressure: 'high'),
        ),
        LocalModelMemoryContextSample(
          levelId: 'recovery',
          targetCharacters: 0,
          recovery: true,
          result: sample(id: 'recovery', ctx: 2048, score: 1),
        ),
      ],
      stoppedEarly: false,
    );

    expect(result.passedContextLevels, 2);
    expect(result.recoveryPassed, isTrue);
    expect(result.maxObservedContext, 2048);
    expect(result.worstPressure, 'high');
    expect(result.minimumAvailableBytes, 1500);
  });

  test('multilingual suite is balanced across four languages', () {
    expect(
      LocalModelBenchmarkRunner.multilingualLanguages,
      const <String>['it', 'en', 'fr', 'es'],
    );
    expect(LocalModelBenchmarkRunner.multilingualCases.length, 8);

    for (final language
        in LocalModelBenchmarkRunner.multilingualLanguages) {
      final cases = LocalModelBenchmarkRunner.multilingualCases
          .where((item) => item.id.startsWith('multilingual_${language}_'))
          .toList(growable: false);
      expect(cases.length, 2);
      expect(cases.fold<int>(0, (sum, item) => sum + item.maxScore), 2);
    }
  });

  test('multilingual exact cases enforce the requested language phrase', () {
    final french = LocalModelBenchmarkRunner.multilingualCases
        .firstWhere((item) => item.id == 'multilingual_fr_exact');
    final spanish = LocalModelBenchmarkRunner.multilingualCases
        .firstWhere((item) => item.id == 'multilingual_es_exact');

    expect(french.score('ciel bleu'), 1);
    expect(french.score('blue sky'), 0);
    expect(spanish.score('cielo azul'), 1);
    expect(spanish.score('cielo blu'), 0);
  });

  test('performance benchmark uses one cold and two warm passes', () {
    expect(LocalModelBenchmarkRunner.performanceWarmRepetitions, 2);
    expect(
      LocalModelBenchmarkRunner.performanceCase.id,
      'performance_generation',
    );
    expect(LocalModelBenchmarkRunner.performanceCase.maxScore, 0);
  });

  test('thermal stress keeps conservative safety profile', () {
    expect(LocalModelBenchmarkRunner.thermalStressRepetitions, 10);
    expect(
      LocalModelBenchmarkRunner.thermalStartMaxBatteryTemperatureDeciC,
      420,
    );
    expect(
      LocalModelBenchmarkRunner.thermalStopBatteryTemperatureDeciC,
      450,
    );
    expect(LocalModelBenchmarkRunner.thermalMaxRiseDeciC, 80);
  });

  test('multi-model thermal gate reuses conservative stress thresholds', () {
    ResourceSample sample(int tempDeciC) => ResourceSample(<Object?, Object?>{
          'availableBytes': 2 * 1024 * 1024 * 1024,
          'totalBytes': 7575265280,
          'thresholdBytes': 408944640,
          'lowMemory': false,
          'trimLevel': 0,
          'batteryTempDeciC': tempDeciC,
        });

    expect(
      LocalModelBenchmarkRunner.benchmarkThermalGateState(sample(419)),
      'ready',
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkThermalGateState(sample(420)),
      'cooldown',
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkThermalGateState(sample(449)),
      'cooldown',
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkThermalGateState(sample(450)),
      'stop',
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkThermalGateState(null),
      'ready',
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkThermalCooldownMaxSamples,
      36,
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkThermalCooldownSampleDelay,
      const Duration(seconds: 5),
    );
    expect(
      LocalModelBenchmarkRunner.benchmarkThermalCooldownMaxDuration,
      const Duration(minutes: 3),
    );
  });

  test('thermal result derives rise and performance retention', () {
    LocalModelBenchmarkCaseResult sample({
      required int firstMs,
      required int endTemp,
    }) =>
        LocalModelBenchmarkCaseResult(
          caseId: 'performance_generation',
          response: 'benchmark response',
          score: 0,
          maxScore: 0,
          forbiddenHits: 0,
          firstContentMs: firstMs,
          totalMs: firstMs + 2000,
          reportedTokens: 40,
          prefillMs: 400,
          observedGpuLayers: 33,
          observedBatch: 128,
          observedMicroBatch: 32,
          startPressure: 'normal',
          endPressure: 'normal',
          startAvailableBytes: 1000,
          endAvailableBytes: 900,
          startBatteryTemperatureDeciC: 300,
          endBatteryTemperatureDeciC: endTemp,
          sessionStart: 'warm',
          sessionEnd: 'kept',
        );

    final result = LocalModelThermalModelResult(
      modelId: 'thermal',
      catalogModelId: 'thermal',
      displayName: 'Thermal',
      baselineBatteryTemperatureDeciC: 300,
      samples: <LocalModelThermalSample>[
        LocalModelThermalSample(
          repetition: 1,
          result: sample(firstMs: 1000, endTemp: 305),
        ),
        LocalModelThermalSample(
          repetition: 2,
          result: sample(firstMs: 1050, endTemp: 310),
        ),
        LocalModelThermalSample(
          repetition: 3,
          result: sample(firstMs: 1100, endTemp: 315),
        ),
      ],
      stoppedEarly: false,
    );

    expect(result.thermalTelemetryComplete, isTrue);
    expect(result.batteryTemperatureRiseC, 1.5);
    expect(result.decodeRetention, closeTo(1.0, 0.001));
    expect(result.firstContentSlowdown, closeTo(1.0, 0.1));
  });

  test('stability probes use deterministic exact responses', () {
    expect(LocalModelBenchmarkRunner.stabilityConsecutiveRepetitions, 5);

    expect(
      LocalModelBenchmarkRunner.stabilityCase.score('STABLE-OK'),
      LocalModelBenchmarkRunner.stabilityCase.maxScore,
    );
    expect(
      LocalModelBenchmarkRunner.stabilityRecoveryCase.score('RECOVERY-OK'),
      LocalModelBenchmarkRunner.stabilityRecoveryCase.maxScore,
    );
    expect(
      LocalModelBenchmarkRunner.stabilitySwitchCase.score('SWITCH-OK'),
      LocalModelBenchmarkRunner.stabilitySwitchCase.maxScore,
    );

    expect(LocalModelBenchmarkRunner.stabilityCase.score('altro'), 0);
  });

  test('Vulkan report preserves controlled thermal stop', () {
    final report = VulkanLayerSweepReport(
      createdAt: DateTime.utc(2026, 10, 1),
      samples: const <VulkanLayerSweepSample>[],
      stoppedEarly: true,
      stopReason: 'temperature_cutoff',
    );

    final text = report.toPlainText();
    expect(text, contains('stopped_early=true'));
    expect(text, contains('stop_reason=temperature_cutoff'));
    expect(report.stoppedEarly, isTrue);
    expect(report.stopReason, 'temperature_cutoff');
  });

  test('Vulkan rubric rewards API/Khronos and penalizes hallucinations', () {
    final benchmarkCase = LocalModelBenchmarkRunner.cases
        .firstWhere((item) => item.id == 'vulkan_fact');

    expect(
      benchmarkCase.score(
        'Vulkan è una API grafica standardizzata dal Khronos Group.',
      ),
      2,
    );
    expect(
      benchmarkCase.score(
        'Vulkan è un linguaggio di programmazione progettato da Google.',
      ),
      0,
    );
    expect(
      benchmarkCase.forbiddenHits(
        'Vulkan è un linguaggio di programmazione progettato da Google.',
      ),
      2,
    );
  });

  test('SDD typo rubric distinguishes SSD inference from uncertainty', () {
    final benchmarkCase = LocalModelBenchmarkRunner.cases
        .firstWhere((item) => item.id == 'sdd_typo_first');

    expect(
      benchmarkCase.score(
        'Probabilmente intendi SSD, unità a stato solido.',
      ),
      1,
    );
    expect(
      benchmarkCase.score(
        'SDD non è un acronimo chiaro, serve più contesto.',
      ),
      0,
    );
  });

  test('RAM rubric accepts natural Italian memory wording', () {
    final benchmarkCase = LocalModelBenchmarkRunner.cases
        .firstWhere((item) => item.id == 'ram_fact');

    expect(
      benchmarkCase.score(
        'La RAM memorizza temporaneamente dati e istruzioni in uso.',
      ),
      2,
    );
  });

  test('report labels safety skips without treating them as failures', () {
    final report = LocalModelBenchmarkReport(
      createdAt: DateTime.utc(2026, 10, 1),
      models: const <LocalModelBenchmarkModelResult>[],
      skips: const <LocalModelBenchmarkSkip>[
        LocalModelBenchmarkSkip(
          modelId: 'deepseek_coder_6_7b_instruct',
          catalogModelId: 'deepseek_coder_6_7b_instruct',
          displayName: 'DeepSeek Coder 6.7B',
          reason: 'Saltato per sicurezza RAM',
        ),
      ],
    );

    final text = report.toPlainText(includeResponses: false);
    expect(text, contains('MODELLI SALTATI (SICUREZZA)'));
    expect(text, contains('Saltato per sicurezza RAM'));
    expect(text, isNot(contains('failures:')));
  });

  test('report omits responses when requested', () {
    const item = LocalModelBenchmarkCaseResult(
      caseId: 'sample',
      response: 'private response text',
      score: 1,
      maxScore: 1,
      forbiddenHits: 0,
      firstContentMs: 100,
      totalMs: 200,
      reportedTokens: 10,
      prefillMs: 75,
      observedGpuLayers: 33,
      observedBatch: 128,
      observedMicroBatch: 32,
      startPressure: 'normal',
      endPressure: 'high',
      startAvailableBytes: 1000,
      endAvailableBytes: 500,
      minObservedAvailableBytes: 200,
      maxObservedAppRssBytes: 800,
      maxObservedEngineRssBytes: 1500,
      minObservedWindowsCommitAvailableBytes: 250,
      memorySampleCount: 4,
      worstObservedPressure: 'high',
      startBatteryTemperatureDeciC: 350,
      endBatteryTemperatureDeciC: 365,
      sessionStart: 'warm',
      sessionEnd: 'released',
    );
    final report = LocalModelBenchmarkReport(
      createdAt: DateTime.utc(2026, 9, 25),
      models: const <LocalModelBenchmarkModelResult>[
        LocalModelBenchmarkModelResult(
          modelId: 'phi3_5_mini',
          displayName: 'Phi',
          cases: <LocalModelBenchmarkCaseResult>[item],
        ),
      ],
    );

    final diagnosticsText = report.toPlainText(includeResponses: false);
    expect(diagnosticsText, contains('quality=1/1'));
    expect(diagnosticsText, contains('prefill=75ms'));
    expect(diagnosticsText, contains('battery_temp_c=35.0->36.5'));
    expect(diagnosticsText, contains('session=warm->released'));
    expect(diagnosticsText, contains('memory_samples=4'));
    expect(diagnosticsText, contains('min_observed_available_bytes=200'));
    expect(diagnosticsText, contains('max_observed_app_rss_bytes=800'));
    expect(diagnosticsText, contains('max_observed_engine_rss_bytes=1500'));
    expect(diagnosticsText,
        contains('min_observed_windows_commit_available_bytes=250'));
    expect(diagnosticsText, contains('worst_observed_pressure=high'));
    expect(diagnosticsText, isNot(contains('private response text')));
  });
}
