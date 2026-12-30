import 'dart:async';

import 'package:ai_orchestrator/core/runtime/inference/android/native_generation_budget.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_prompt_templates.dart';
import 'package:ai_orchestrator/core/runtime/inference/sampling_metadata.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_engine_process_tracker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Rounded synthetic example: aggressive Vulkan on a shared-memory
  // phone, with a large model and insufficient headroom. No user log data.
  ResourceSample androidRam(int availableMiB, {int totalMiB = 7168,
    int thresholdMiB = 400, bool lowMemory = false}) => ResourceSample({
      'availableBytes': availableMiB << 20,
      'totalBytes': totalMiB << 20,
      'thresholdBytes': thresholdMiB << 20,
      'lowMemory': lowMemory,
      'trimLevel': 0,
    });

  test('aggressive Vulkan cold admission prevents native allocation without changing geometry', () async {
    var creates = 0;
    Future<int> create() async { creates++; return 42; }
    const model = 2400 << 20;
    await expectLater(AndroidVulkanMemoryAdmission.admitCold(
      androidRam(1700), modelBytes: model, requestedGpuLayers: 50,
      backend: 'VULKAN', create: create,
    ), throwsA(isA<AndroidVulkanMemoryRefusal>().having((e) => e.reason,
        'reason', 'cold_headroom')));
    expect(creates, 0);
    // Exact boundary = 2400 + 400 + 512 MiB. One MiB below is refused.
    await expectLater(AndroidVulkanMemoryAdmission.admitCold(
      androidRam(3311), modelBytes: model, requestedGpuLayers: 50,
      backend: 'VULKAN', create: create,
    ), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    expect(creates, 0);
    expect(await AndroidVulkanMemoryAdmission.admitCold(
      androidRam(3312), modelBytes: model, requestedGpuLayers: 50,
      backend: 'VULKAN', create: create), 42);
    expect(creates, 1);
    // Small weights can still be admitted on the same device.
    expect(await AndroidVulkanMemoryAdmission.admitCold(
      androidRam(1700), modelBytes: 700 << 20, requestedGpuLayers: 50,
      backend: 'VULKAN', create: create), 42);
    expect(creates, 2);
    // Cancellation after a measured healthy sample, before allocation,
    // cannot launch the native worker even when memory itself would admit.
    await expectLater(AndroidVulkanMemoryAdmission.admitCold(
      androidRam(3500), modelBytes: model, requestedGpuLayers: 50,
      backend: 'VULKAN', create: create, isCancelled: () => true,
    ), throwsA(isA<AndroidVulkanAdmissionCancelled>()));
    expect(creates, 2);
  });

  test('ordinary low-headroom request selects bounded real GGUF suffix', () async {
    // Rounded fixture reproduces the observed 1765 MiB free, 390 MiB
    // threshold. The block layouts are synthetic, not a model measurement.
    const model = 2382 << 20;
    final sample = androidRam(1765, thresholdMiB: 390);
    final blocks = List<int>.filled(32, 64 << 20);
    var creates = 0;
    AndroidVulkanPartialPlan? plan;
    final result = await AndroidVulkanMemoryAdmission.admitCold(
      sample, modelBytes: model, requestedGpuLayers: 50,
      backend: 'VULKAN', ordinaryProductionRequest: true,
      adaptiveBlockBytes: blocks, selectPartial: (value) => plan = value,
      create: () async { creates++; return 42; },
    );
    expect(result, 42);
    expect(creates, 1);
    expect(plan?.layers, 4);
    expect(plan?.weightBytes, 256 << 20);
    expect(plan?.estimatedAdditionalBytes, (model ~/ 8) + (512 << 20));
    expect(plan?.selectedProfile.batch, 64);
    expect(plan?.selectedProfile.microBatch, 16);
    expect(AndroidVulkanPartialPlan.profile.context, 1536);
    expect(AndroidVulkanPartialPlan.profile.batch, 64);

    final smaller = AndroidVulkanMemoryAdmission.partialPlan(
      sample, modelBytes: 1223 << 20, requestedGpuLayers: 50,
      backend: 'VULKAN', blockBytes: List<int>.filled(24, 40 << 20),
    );
    expect(smaller?.layers, 7);
    expect(smaller?.weightBytes, 280 << 20);
    expect(AndroidVulkanMemoryAdmission.partialPlan(
      androidRam(1544, thresholdMiB: 390), modelBytes: model,
      requestedGpuLayers: 50, backend: 'VULKAN', blockBytes: blocks,
    )?.layers, 2);
    expect(AndroidVulkanMemoryAdmission.partialPlan(
      androidRam(1581, thresholdMiB: 390), modelBytes: 1223 << 20,
      requestedGpuLayers: 50, backend: 'VULKAN',
      blockBytes: List<int>.filled(24, 40 << 20),
    )?.layers, 5);
  });

  test('explicit partial probe shares exact budget, without changing ordinary cap', () {
    const model = 2382 << 20;
    final blocks = List<int>.filled(32, 64 << 20);
    AndroidVulkanPartialPlan? plan(int availableMiB, {int cap = 14, bool wide = false}) =>
        AndroidVulkanMemoryAdmission.planExplicitPartialProbe(
          androidRam(availableMiB, thresholdMiB: 390),
          modelBytes: model, requestedGpuLayers: 50, backend: 'VULKAN',
          blockBytes: blocks, maxLayers: cap, wideLogicalBatch: wide);
    for (final (available, layers) in [(1765, 4), (2100, 7),
      (2480, 10), (2991, 13), (2992, 14), (3200, 14), (2100, 7)]) {
      final result = plan(available);
      expect(result?.layers, layers);
      expect(result?.weightBytes, layers * (64 << 20));
      expect(result?.estimatedAdditionalBytes,
          (model ~/ 8) + (2 * layers * (64 << 20)));
    }
    expect(plan(3200, cap: 7)?.layers, 7);
    expect(plan(3200, cap: 0), isNull);
    expect(plan(3200, cap: 15), isNull);
    expect(AndroidVulkanMemoryAdmission.partialPlan(
      androidRam(3200, thresholdMiB: 390), modelBytes: model,
      requestedGpuLayers: 50, backend: 'VULKAN', blockBytes: blocks,
    )?.layers, 10);
    // A one-shot explicit benchmark can still compare bounded geometry when
    // the original full estimate fits. Ordinary full admission is unchanged.
    expect(plan(3284)?.layers, 14);
    expect(plan(2992, wide: true)?.layers, 13);
    expect(plan(3008, wide: true)?.layers, 14);
    final wide = plan(3200, wide: true)!;
    expect(wide.weightBytes, plan(3200)?.weightBytes);
    expect(wide.estimatedAdditionalBytes, plan(3200)!.estimatedAdditionalBytes + (16 << 20));
    expect(wide.selectedProfile.context, 1536);
    expect(wide.selectedProfile.batch, 128);
    expect(wide.selectedProfile.microBatch, 16);
    expect(plan(1330)?.layers, 1);
    expect(plan(1330, wide: true), isNull);
  });

  test('explicit partial probe refuses the same unsafe or incomplete evidence', () {
    const model = 2382 << 20;
    final blocks = List<int>.filled(32, 64 << 20);
    AndroidVulkanPartialPlan? plan(ResourceSample? sample,
        {String backend = 'VULKAN', int requestedLayers = 50,
        List<int>? weights}) =>
        AndroidVulkanMemoryAdmission.planExplicitPartialProbe(sample,
          modelBytes: model, requestedGpuLayers: requestedLayers,
          backend: backend, blockBytes: weights ?? blocks, maxLayers: 14);
    for (final sample in [
      null, androidRam(800), androidRam(3200, lowMemory: true),
      androidRam(3200, thresholdMiB: 0),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 3200 << 20,
        'thresholdBytes': 390 << 20}),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 3200 << 20,
        'thresholdBytes': 390 << 20, 'lowMemory': false, 'trimLevel': 20}),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 3200 << 20,
        'thresholdBytes': 390 << 20, 'lowMemory': false, 'trimLevel': 0},
        timestamp: DateTime.now().subtract(const Duration(seconds: 10))),
    ]) {
      expect(plan(sample), isNull);
    }
    final fresh = androidRam(3200, thresholdMiB: 390);
    expect(plan(fresh, backend: 'CPU'), isNull);
    expect(plan(fresh, requestedLayers: 14), isNull);
    expect(plan(fresh, weights: [model, 1]), isNull);
    // The true suffix plan must leave a CPU block and no assumed extra layer.
    expect(plan(fresh, weights: List<int>.filled(3, 64 << 20))?.layers, 2);
  });

  test('bounded probe enforces exact budget and one-use consent even when full estimate fits', () async {
    const model = 2382 << 20;
    final blocks = List<int>.filled(32, 64 << 20);
    ResourceSample reading(int available, {int? temperature = 350,
        bool lowMemory = false}) => ResourceSample({
      'totalBytes': 7168 << 20, 'availableBytes': available << 20,
      'thresholdBytes': 390 << 20, 'lowMemory': lowMemory, 'trimLevel': 0,
      if (temperature != null) 'batteryTempDeciC': temperature,
    });
    AndroidVulkanExperimentPermit permit() => AndroidVulkanExperimentPermit(
      sessionId: 'owner-probe', modelId: 'model', modelPath: '/file.gguf',
      issuedAt: DateTime.now(), boundedPartialProbe: true);
    var creates = 0, selections = 0;
    AndroidVulkanPartialPlan? selected;
    Future<int> attempt(ResourceSample? sample,
        AndroidVulkanExperimentPermit authorization, {List<int>? weights,
        bool cancelled = false}) => AndroidVulkanMemoryAdmission.admitCold(
      sample, modelBytes: model, requestedGpuLayers: 50, backend: 'VULKAN',
      experiment: authorization, modelId: 'model', modelPath: '/file.gguf',
      adaptiveBlockBytes: weights,
      selectPartial: (plan) { selected = plan; selections++; },
      isCancelled: () => cancelled, create: () async { creates++; return 42; },
    );
    final accepted = permit();
    expect(await attempt(reading(3008), accepted, weights: blocks), 42);
    expect(selected?.layers, 14);
    expect(accepted.requestedGpuLayers, 50);
    expect(accepted.selectedGpuLayers, 14);
    expect(accepted.minimumAvailableBytes, 3008 << 20);
    expect(selected?.selectedProfile.batch, 128);
    expect(selected?.selectedProfile.microBatch, 16);
    expect(accepted.maximumBatteryTemperatureDeciC, 350);
    accepted.observeProbeSample(reading(2100, temperature: 400));
    expect(accepted.minimumAvailableBytes, 2100 << 20);
    expect(accepted.maximumBatteryTemperatureDeciC, 400);
    expect(accepted.sampledReadings, 2);
    await expectLater(attempt(reading(3500), accepted, weights: blocks),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    expect(await attempt(reading(3500), permit(), weights: blocks), 42);
    expect(selected?.layers, 14);
    // Missing metadata must not become the permissive full-file experiment,
    // even if the full estimate would fit.
    await expectLater(attempt(reading(3500), permit()),
        throwsA(isA<AndroidVulkanMemoryRefusal>().having((e) => e.reason,
            'reason', 'probe_budget_unavailable')));
    for (final sample in [
      null, reading(800), reading(3500, lowMemory: true),
      reading(3500, temperature: null), reading(3500, temperature: 450),
    ]) {
      await expectLater(attempt(sample, permit(), weights: blocks),
          throwsA(isA<AndroidVulkanMemoryRefusal>()));
    }
    await expectLater(attempt(reading(3500), permit(), weights: blocks,
        cancelled: true), throwsA(isA<AndroidVulkanAdmissionCancelled>()));
    expect(creates, 2);
    expect(selections, 2);
    var releases = 0;
    await expectLater(AndroidVulkanMemoryAdmission.ensureResident(
      reading(3500, temperature: 450), boundedPartialProbe: true,
      release: () async { releases++; },
    ), throwsA(isA<AndroidVulkanMemoryRefusal>().having((e) => e.reason,
        'reason', 'probe_temperature')));
    expect(releases, 1);
  });

  test('matched probe checks the actual native ASCII-trimmed Qwen prompt boundary', () {
    const raw = AndroidVulkanExperimentPermit.matchedFourThreadPrompt;
    final composed = LocalPromptTemplates.compose(modelId: 'qwen3_4b',
        prompt: raw, enforceLegacyContextBound: false, emitDiagnostics: false);
    expect(composed, '\n<|im_start|>system\n'
        'You are a helpful assistant. Give complete answers when appropriate.\n<|im_end|>\n'
        '<|im_start|>user\n/no_think\n$raw\n<|im_end|>\n<|im_start|>assistant\n');
    expect(composed.length, 425);
    final prompt = SamplingMetadata.fromPrompt(composed).stripFrom(composed);
    final effective = AndroidVulkanExperimentPermit.matchedFourThreadNativePrompt(prompt);
    expect(prompt.length, 424);
    expect(effective.length, 423);
    expect(effective, prompt.substring(0, prompt.length - 1));
    expect(AndroidVulkanExperimentPermit.matchedFourThreadNativePrompt(
        ' \t\r\ntext\r\n\t '), 'text');
    expect(AndroidVulkanExperimentPermit.matchedFourThreadNativePrompt(
        ' \u00a0text\u00a0\n'), '\u00a0text\u00a0');
    // Synthetic tokenizer values, not a loaded model: the untrimmed
    // conservative Dart budget may count 271, native effective count is 270.
    final syntheticCounts = {prompt: 271, effective: 270};
    expect(syntheticCounts[prompt], 271);
    expect(AndroidVulkanExperimentPermit.matchesFourThreadEffectivePrompt(
        prompt, effective, syntheticCounts[effective]!), isTrue);
    for (final mismatch in [269, 271, -1]) {
      expect(AndroidVulkanExperimentPermit.matchesFourThreadEffectivePrompt(
          prompt, effective, mismatch), isFalse);
    }
    expect(AndroidVulkanExperimentPermit.matchesFourThreadEffectivePrompt(
        prompt, prompt, 270), isFalse);
  });

  test('matched 4-thread probe caps down to five admissible layers and preserves one-use consent', () async {
    const model = 2382 << 20;
    final blocks = [...List<int>.filled(27, 64 << 20),
      for (final mib in [60, 61, 62, 63, 64]) mib << 20];
    const expectedWeights = 310 << 20;
    const expectedWorkspace = (model ~/ 8) + (16 << 20);
    ResourceSample reading(int available, {int temperature = 350}) => ResourceSample({
      'totalBytes': 7168 << 20, 'availableBytes': available << 20,
      'thresholdBytes': 390 << 20, 'lowMemory': false, 'trimLevel': 0,
      'batteryTempDeciC': temperature,
    });
    final prompt = AndroidVulkanExperimentPermit.matchedFourThreadPrompt;
    expect(prompt.length, 264);
    expect(AndroidVulkanExperimentPermit.matchesFourThreadInput('qwen3_4b', prompt), isTrue);
    expect(AndroidVulkanExperimentPermit.matchesFourThreadInput('other', prompt), isFalse);
    expect(AndroidVulkanExperimentPermit.matchesFourThreadInput('qwen3_4b', '$prompt x'), isFalse);
    AndroidVulkanExperimentPermit permit({bool bounded = true}) =>
        AndroidVulkanExperimentPermit(sessionId: 'owner-probe', modelId: 'qwen3_4b',
          modelPath: '/file.gguf', issuedAt: DateTime.now(),
          boundedPartialProbe: bounded, matchedFourThreadProbe: true);
    var creates = 0, selections = 0;
    Future<int> attempt(ResourceSample sample, AndroidVulkanExperimentPermit authorization,
        {int requested = 50, bool cancelled = false}) =>
        AndroidVulkanMemoryAdmission.admitCold(sample, modelBytes: model,
          requestedGpuLayers: requested, backend: 'VULKAN',
          experiment: authorization, modelId: 'qwen3_4b', modelPath: '/file.gguf',
          adaptiveBlockBytes: blocks, selectPartial: (plan) {
            expect(plan.layers, 5);
            expect(plan.weightBytes, expectedWeights);
            expect(plan.estimatedAdditionalBytes, expectedWorkspace + 2 * expectedWeights);
            expect(plan.selectedProfile.context, 1536);
            expect(plan.selectedProfile.batch, 128);
            expect(plan.selectedProfile.microBatch, 16);
            selections++;
          }, isCancelled: () => cancelled, create: () async { creates++; return 42; });
    final accepted = permit();
    expect(await attempt(reading(1856), accepted), 42);
    await expectLater(attempt(reading(1856), accepted),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    // The uncapped planner remains unchanged: naturally 4, 5, 6, or 14.
    AndroidVulkanPartialPlan? natural(int available) =>
        AndroidVulkanMemoryAdmission.planExplicitPartialProbe(reading(available),
          modelBytes: model, requestedGpuLayers: 50, backend: 'VULKAN',
          blockBytes: blocks, maxLayers: 14, wideLogicalBatch: true);
    expect(natural(1728)?.layers, 4);
    expect(natural(1856)?.layers, 5);
    expect(natural(1984)?.layers, 6);
    expect(natural(3500)?.layers, 14);
    final refused = permit();
    await expectLater(attempt(reading(1728), refused),
        throwsA(isA<AndroidVulkanMemoryRefusal>().having((e) => e.message,
            'message', contains('ne consente 4'))));
    expect(refused.selectedGpuLayers, isNull);
    expect(refused.actualGpuLayers, isNull);
    expect(creates, 1);
    expect(selections, 1);
    expect(await attempt(reading(1984), permit()), 42);
    expect(await attempt(reading(3500), permit()), 42);
    await expectLater(attempt(reading(1856, temperature: 450), permit()),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    await expectLater(attempt(reading(1856), permit(bounded: false)),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    await expectLater(attempt(reading(1856), permit(), requested: 49),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    await expectLater(attempt(reading(1856), permit(), cancelled: true),
        throwsA(isA<AndroidVulkanAdmissionCancelled>()));
    expect(creates, 3);
    expect(selections, 3);
    const geometry = {'gpu_layers': 5, 'context': 1536, 'batch': 128, 'micro_batch': 16};
    const threads = {'threads': 4, 'batch_threads': 4};
    expect(AndroidVulkanExperimentPermit.matchesFourThreadGeometry(geometry, threads), isTrue);
    for (final mismatch in [{'gpu_layers': 4}, {'context': 2048},
        {'batch': 64}, {'micro_batch': 32}]) {
      expect(AndroidVulkanExperimentPermit.matchesFourThreadGeometry(
          {...geometry, ...mismatch}, threads), isFalse);
    }
    for (final mismatch in [{'threads': 6}, {'batch_threads': 6},
        {'batch_threads': -1}]) {
      expect(AndroidVulkanExperimentPermit.matchesFourThreadGeometry(
          geometry, {...threads, ...mismatch}), isFalse);
    }
    expect(AndroidVulkanExperimentPermit.matchesFourThreadGeometry(geometry, {}), isFalse);
  });

  test('partial fallback refuses unknown, stale, pressured, invalid or cancelled evidence', () async {
    final blocks = List<int>.filled(32, 64 << 20);
    const model = 2382 << 20;
    var creates = 0;
    var plans = 0;
    Future<int> attempt(ResourceSample? sample, {List<int>? weights,
      bool cancelled = false}) => AndroidVulkanMemoryAdmission.admitCold(
      sample, modelBytes: model, requestedGpuLayers: 50, backend: 'VULKAN',
      ordinaryProductionRequest: true,
      adaptiveBlockBytes: weights ?? blocks,
      selectPartial: (_) => plans++,
      isCancelled: () => cancelled,
      create: () async { creates++; return 42; },
    );
    for (final sample in [
      null, androidRam(800), androidRam(1765, lowMemory: true),
      androidRam(1765, thresholdMiB: 0),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 1765 << 20,
        'thresholdBytes': 390 << 20}),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 1765 << 20,
        'thresholdBytes': 390 << 20, 'lowMemory': false, 'trimLevel': 20}),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 1765 << 20,
        'thresholdBytes': 390 << 20, 'lowMemory': false, 'trimLevel': 0},
        timestamp: DateTime.now().subtract(const Duration(seconds: 10))),
    ]) {
      await expectLater(attempt(sample), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    }
    for (final invalid in <List<int>>[
      [], [0, 10], [model, 1], [1, 900 << 20],
    ]) {
      await expectLater(attempt(androidRam(1765), weights: invalid),
          throwsA(isA<AndroidVulkanMemoryRefusal>()));
    }
    await expectLater(attempt(androidRam(1765), cancelled: true),
        throwsA(isA<AndroidVulkanAdmissionCancelled>()));
    expect(creates, 0);
    expect(plans, 0);
  });

  test('adaptive geometry is reusable only in compatible ordinary scope', () {
    bool scope({bool ordinary = true, bool verification = false,
      bool experiment = false, bool benchmark = false, bool background = false}) =>
        AndroidVulkanAdaptiveScope.allows(
          ordinaryProductionRequest: ordinary, verification: verification,
          experiment: experiment, benchmark: benchmark, backgrounded: background,
        );
    expect(scope(), isTrue);
    expect(AndroidVulkanAdaptiveScope.canReuse(adaptiveSession: true,
        allowed: scope()), isTrue);
    for (final denied in [scope(ordinary: false), scope(verification: true),
      scope(experiment: true), scope(benchmark: true), scope(background: true)]) {
      expect(denied, isFalse);
      expect(AndroidVulkanAdaptiveScope.canReuse(adaptiveSession: true,
          allowed: denied), isFalse);
      expect(AndroidVulkanAdaptiveScope.canReuse(adaptiveSession: false,
          allowed: denied), isTrue);
    }
  });

  test('adaptive immediate handshake verifies one receipt without release', () async {
    var activeChecks = 0, metricChecks = 0, releases = 0;
    final result = await AndroidVulkanAdaptiveHandshake.verify(
      active: () { activeChecks++; return 1; },
      metrics: () { metricChecks++; return {'context': 1536, 'gpu_layers': 4}; },
      minimumContext: 32, release: () async { releases++; },
    );
    expect(result.context, 1536);
    expect(result.gpuLayers, 4);
    expect(activeChecks, 1);
    expect(metricChecks, 1);
    expect(releases, 0);
  });

  test('adaptive immediate handshake releases before typed refusal, including cleanup failures', () async {
    for (final failure in ['inactive', 'active_throw', 'metrics_throw',
      'context_missing', 'context_invalid', 'gpu_missing', 'gpu_zero', 'cleanup_throw']) {
      var releases = 0;
      final result = AndroidVulkanAdaptiveHandshake.verify(
        active: () {
          if (failure == 'active_throw') throw StateError('active failed');
          return failure == 'inactive' || failure == 'cleanup_throw' ? 0 : 1;
        },
        metrics: () {
          if (failure == 'metrics_throw') throw StateError('metrics failed');
          return {
            if (failure != 'context_missing')
              'context': failure == 'context_invalid' ? 32 : 1536,
            if (failure != 'gpu_missing')
              'gpu_layers': failure == 'gpu_zero' ? 0 : 4,
          };
        },
        minimumContext: 32,
        release: () async {
          releases++;
          if (failure == 'cleanup_throw') throw StateError('cleanup failed');
        },
      );
      await expectLater(result, throwsA(isA<AndroidVulkanMemoryRefusal>()
          .having((error) => error.reason, 'reason',
              failure == 'cleanup_throw' ? 'partial_handshake_cleanup_pending' :
                  'partial_handshake_failed')));
      expect(releases, 1);
    }
  });

  test('diagnostic and verification callers cannot opt into partial via blocks alone', () async {
    var creates = 0;
    var plans = 0;
    for (final ordinary in [false, true]) {
      final result = AndroidVulkanMemoryAdmission.admitCold(
        androidRam(1765, thresholdMiB: 390), modelBytes: 2382 << 20,
        requestedGpuLayers: 50, backend: 'VULKAN',
        ordinaryProductionRequest: ordinary,
        adaptiveBlockBytes: List<int>.filled(32, 64 << 20),
        selectPartial: (_) => plans++,
        create: () async { creates++; return 42; },
      );
      if (!ordinary) {
        await expectLater(result, throwsA(isA<AndroidVulkanMemoryRefusal>()
            .having((error) => error.reason, 'reason', 'cold_headroom')));
        expect(creates, 0);
        expect(plans, 0);
      } else {
        expect(await result, 42);
        expect(creates, 1);
        expect(plans, 1);
      }
    }
  });

  test('ordinary high-headroom still chooses full geometry without partial callback', () async {
    var plans = 0;
    var creates = 0;
    expect(await AndroidVulkanMemoryAdmission.admitCold(
      androidRam(3500), modelBytes: 2382 << 20, requestedGpuLayers: 50,
      backend: 'VULKAN', ordinaryProductionRequest: true,
      adaptiveBlockBytes: List<int>.filled(32, 64 << 20),
      selectPartial: (_) => plans++,
      create: () async { creates++; return 42; },
    ), 42);
    expect(creates, 1);
    expect(plans, 0);
  });

  test('explicit experiment permits only one healthy fresh cold estimate attempt', () async {
    const model = 2400 << 20;
    var creates = 0;
    AndroidVulkanExperimentPermit permit({DateTime? issued}) =>
        AndroidVulkanExperimentPermit(sessionId: 'owner-experiment', modelId: 'model',
            modelPath: '/file.gguf', issuedAt: issued ?? DateTime.now());
    final accepted = permit();
    final token = CancellationToken();
    AndroidVulkanExperimentPermit.bind(token, accepted);
    expect(AndroidVulkanExperimentPermit.forToken(token), same(accepted));
    expect(AndroidVulkanExperimentPermit.forToken(CancellationToken()), isNull);
    expect(accepted.matches('owner-experiment', 'model', '/file.gguf'), isTrue);
    expect(accepted.matches('different', 'model', '/file.gguf'), isFalse);
    Future<int> attempt(ResourceSample? sample, AndroidVulkanExperimentPermit permission,
        {String backend = 'VULKAN', int layers = 50, String path = '/file.gguf',
          bool cancelled = false}) =>
        AndroidVulkanMemoryAdmission.admitCold(sample, modelBytes: model,
            requestedGpuLayers: layers, backend: backend, experiment: permission,
            modelId: 'model', modelPath: path, isCancelled: () => cancelled,
            create: () async { creates++; return 42; });
    expect(await attempt(androidRam(1700), accepted), 42);
    await expectLater(attempt(androidRam(3500), accepted), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    for (final sample in [
      null, androidRam(800), androidRam(300), androidRam(3500, lowMemory: true),
      androidRam(1700, thresholdMiB: 0), androidRam(9000),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 1700 << 20,
        'thresholdBytes': 400 << 20}),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 1700 << 20,
        'thresholdBytes': 400 << 20, 'lowMemory': false, 'trimLevel': 10}),
      ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 1700 << 20,
        'thresholdBytes': 400 << 20, 'lowMemory': false, 'trimLevel': 0}, timestamp: DateTime.now().subtract(const Duration(seconds: 10))),
    ]) {
      await expectLater(attempt(sample, permit()), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    }
    await expectLater(attempt(androidRam(1700), permit(), backend: 'CPU_FALLBACK'),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    await expectLater(attempt(androidRam(1700), permit(), layers: 0),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    await expectLater(attempt(androidRam(1700), permit(), path: '/other.gguf'),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    await expectLater(attempt(androidRam(1700),
        permit(issued: DateTime.now().subtract(const Duration(minutes: 1)))),
        throwsA(isA<AndroidVulkanMemoryRefusal>()));
    await expectLater(attempt(androidRam(1700), permit(), cancelled: true),
        throwsA(isA<AndroidVulkanAdmissionCancelled>()));
    expect(creates, 1);
    // Ordinary gate still refuses exactly the same synthetic reading.
    await expectLater(AndroidVulkanMemoryAdmission.admitCold(androidRam(1700),
        modelBytes: model, requestedGpuLayers: 50, backend: 'VULKAN',
        create: () async { creates++; return 42; }), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    expect(creates, 1);
  });

  test('experiment resident gate requires current explicit foreground telemetry', () async {
    ResourceSample reading(Object? trim, {Object? low = false, DateTime? timestamp}) =>
        ResourceSample({'totalBytes': 7 << 30, 'availableBytes': 1700 << 20,
          'thresholdBytes': 400 << 20, 'lowMemory': low, 'trimLevel': trim},
          timestamp: timestamp);
    for (final trim in [0, 5, 10, 15, 20, 40, 60, 80]) {
      final sample = reading(trim);
      expect(sample.androidPressureEvidenceKnown, isTrue);
      expect(AndroidVulkanMemoryAdmission.experimentResidentRefusal(sample) == null, trim == 0);
    }
    for (final trim in [null, 1, 4, 99, -1, 0.0, '0']) {
      final sample = reading(trim);
      expect(sample.androidPressureEvidenceKnown, isFalse);
      expect(AndroidVulkanMemoryAdmission.experimentResidentRefusal(sample)?.reason, 'unknown_memory');
    }
    expect(AndroidVulkanMemoryAdmission.experimentResidentRefusal(reading(0, low: null))?.reason, 'unknown_memory');
    expect(AndroidVulkanMemoryAdmission.experimentResidentRefusal(reading(0,
        timestamp: DateTime.now().subtract(const Duration(seconds: 5))))?.reason, 'unknown_memory');
    // Ordinary resident policy is unchanged for the exact same lifecycle signal.
    expect(AndroidVulkanMemoryAdmission.residentRefusal(reading(20)), isNull);
    var releases = 0;
    await expectLater(AndroidVulkanMemoryAdmission.ensureResident(reading(99),
        experiment: true, release: () async { releases++; }), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    expect(releases, 1);
    await AndroidVulkanMemoryAdmission.ensureResident(reading(0),
        experiment: true, release: () async { releases++; });
    expect(releases, 1);
  });

  test('experiment watcher refuses missing, malformed and background samples', () async {
    Map<Object?, Object?>? data = {'totalBytes': 7 << 30, 'availableBytes': 1700 << 20,
      'thresholdBytes': 400 << 20, 'lowMemory': false, 'trimLevel': 0};
    final monitor = ResourceMonitor(sampler: () async => data, logger: (_) {});
    addTearDown(monitor.dispose);
    final reasons = <String>[];
    final stop = monitor.watchVulkanHeadroom(enabled: () => true,
      experiment: true, onRefusal: (refusal) => reasons.add(refusal.reason));
    await monitor.sample();
    expect(reasons, isEmpty);
    data = {...data!, 'trimLevel': 99};
    await monitor.sample();
    data = {...data!, 'trimLevel': 20};
    await monitor.sample();
    data = {...data!, 'trimLevel': 0, 'lowMemory': null};
    await monitor.sample();
    data = null;
    await monitor.sample();
    expect(reasons, ['unknown_memory', 'experiment_trim', 'unknown_memory', 'unknown_memory']);
    stop();
    await monitor.sample();
    expect(reasons.length, 4);
  });

  test('cold admission does not silently reroute or block other runtime profiles', () async {
    var creates = 0;
    for (final (reading, layers, backend) in [
      (androidRam(1700), 0, 'VULKAN'),
      (androidRam(1700), 31, 'VULKAN'),
      (androidRam(1700), 50, 'CPU_FALLBACK'),
      (androidRam(1700, totalMiB: 12288), 50, 'VULKAN'),
      (null, 0, 'VULKAN'),
    ]) {
      expect(await AndroidVulkanMemoryAdmission.admitCold(
        reading, modelBytes: 2400 << 20, requestedGpuLayers: layers,
        backend: backend, create: () async { creates++; return layers; }), layers);
    }
    expect(creates, 5);
    for (final sample in [null, ResourceSample({'totalBytes': 7 << 30}),
      androidRam(1700, thresholdMiB: 0), androidRam(9000)]) {
      await expectLater(AndroidVulkanMemoryAdmission.admitCold(
        sample, modelBytes: 2400 << 20, requestedGpuLayers: 50,
        backend: 'VULKAN', create: () async { creates++; return 0; }),
        throwsA(isA<AndroidVulkanMemoryRefusal>().having((e) => e.reason,
            'reason', 'unknown_memory')));
    }
    expect(creates, 5);
  });

  test('critical before backend initialization covers only prospective aggressive low-RAM request', () {
    final critical = androidRam(300);
    expect(critical.critical, isTrue);
    bool scope(ResourceSample? sample, int layers, String? backend,
        {bool known = false, bool resident = false}) =>
        AndroidVulkanMemoryAdmission.scopedCritical(sample,
            requestedGpuLayers: layers, verifiedBackend: backend,
            nativeRouteKnown: known, scopedResident: resident);
    expect(scope(critical, 50, null), isTrue);
    expect(scope(null, 50, null), isTrue);
    expect(scope(critical, 31, null), isFalse);
    expect(scope(critical, 50, 'CPU_FALLBACK'), isFalse);
    expect(scope(androidRam(300, totalMiB: 12288), 50, null), isFalse);
    expect(scope(critical, 50, 'VULKAN'), isTrue);
    expect(scope(critical, 50, null, known: true), isFalse,
        reason: 'Known actual CPU fallback remains on legacy critical handling');
    expect(scope(critical, 50, null, known: true, resident: true), isTrue);
  });

  test('resident high pressure releases exact cached session before decode', () async {
    final cache = <int>{42};
    var decodes = 0, releases = 0;
    Future<void> start(ResourceSample? sample) async {
      await AndroidVulkanMemoryAdmission.ensureResident(sample, release: () async {
        releases++;
        cache.remove(42);
      });
      decodes++;
    }
    final high = androidRam(880);
    expect(high.critical, isFalse);
    expect(high.pressured, isTrue);
    await expectLater(start(high), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    expect((releases, decodes), (1,0));
    expect(cache, isEmpty);
    cache.add(42);
    await start(androidRam(912)); // high boundary itself is healthy
    expect((releases, decodes), (1,1));
    expect(cache, {42});
    await expectLater(start(null), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    expect((releases, decodes), (2,1));
    expect(cache, isEmpty);
    cache.add(42);
    final critical = androidRam(300);
    expect(critical.critical, isTrue);
    await expectLater(start(critical), throwsA(isA<AndroidVulkanMemoryRefusal>()));
    expect((releases, decodes), (3,1));
    expect(cache, isEmpty);
    // Failed shutdown must propagate, never declare that a handle was released.
    final failure = StateError('synthetic shutdown failure');
    await expectLater(AndroidVulkanMemoryAdmission.ensureResident(high,
        release: () async { throw failure; }), throwsA(same(failure)));
  });

  test('successful scoped response releases resident on unknown or critical reading', () {
    for (final sample in [null, ResourceSample({'totalBytes': 7 << 30}),
      androidRam(880), androidRam(300)]) {
      expect(AndroidVulkanMemoryAdmission.releaseAfterGeneration(sample,
          scopedResident: true), isTrue);
    }
    expect(AndroidVulkanMemoryAdmission.releaseAfterGeneration(androidRam(1000),
        scopedResident: true), isFalse);
    // Legacy profiles release only on existing measured pressure, not on
    // missing telemetry; successful output is independent of this decision.
    expect(AndroidVulkanMemoryAdmission.releaseAfterGeneration(null,
        scopedResident: false), isFalse);
    expect(AndroidVulkanMemoryAdmission.releaseAfterGeneration(androidRam(880),
        scopedResident: false), isTrue);
  });

  test('scoped resident watcher notices high and unknown during actual monitor samples', () async {
    Map<Object?, Object?>? data = {
      'availableBytes': 1500 << 20, 'totalBytes': 7168 << 20,
      'thresholdBytes': 400 << 20,
    };
    final monitor = ResourceMonitor(sampler: () async => data, logger: (_) {});
    addTearDown(monitor.dispose);
    final reasons = <String>[];
    var enabled = true;
    final remove = monitor.watchVulkanHeadroom(
        enabled: () => enabled, onRefusal: (refusal) => reasons.add(refusal.reason));
    await monitor.sample();
    expect(reasons, isEmpty);
    data = {...data!, 'availableBytes': 880 << 20};
    expect((await monitor.sample())!.critical, isFalse);
    expect(reasons, ['resident_headroom']);
    enabled = false;
    await monitor.sample();
    expect(reasons.length, 1);
    enabled = true;
    data = null;
    await monitor.sample();
    expect(reasons, ['resident_headroom','unknown_memory']);
    remove();
    await monitor.sample();
    expect(reasons.length, 2);
  });

  test('post-eviction sampling waits for old in-flight sample and takes a fresh one', () async {
    final first = Completer<Map<Object?, Object?>?>();
    var calls = 0;
    final monitor = ResourceMonitor(sampler: () async {
      calls++;
      if (calls == 1) return first.future;
      return {'availableBytes': 3500 << 20, 'totalBytes': 7168 << 20,
        'thresholdBytes': 400 << 20};
    }, logger: (_) {});
    addTearDown(monitor.dispose);
    final old = monitor.sample();
    final fresh = monitor.sampleAfterPending();
    first.complete({'availableBytes': 1600 << 20, 'totalBytes': 7168 << 20,
      'thresholdBytes': 400 << 20});
    expect((await old)!.availableBytes, 1600 << 20);
    expect((await fresh)!.availableBytes, 3500 << 20);
    expect(calls, 2);
  });

  testWidgets('timed-out physical sample stays unknown and late healthy bytes are never fresh',
      (tester) async {
    final late = Completer<Map<Object?, Object?>?>();
    var calls = 0;
    Map<Object?, Object?> ram(int mib) => {
      'availableBytes': mib << 20, 'totalBytes': 7168 << 20,
      'thresholdBytes': 400 << 20,
    };
    final monitor = ResourceMonitor(sampler: () {
      calls++;
      if (calls == 1) return late.future;
      return Future.value(ram(calls == 2 ? 850 : 3500));
    }, logger: (_) {});
    addTearDown(monitor.dispose);
    final refusals = <String>[];
    final stop = monitor.watchVulkanHeadroom(enabled: () => true,
      onRefusal: (refusal) => refusals.add(refusal.reason));
    addTearDown(stop);
    final old = monitor.sample();
    expect(monitor.sample(), same(old));
    expect(calls, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(await old, isNull);
    expect(monitor.latest, isNull);
    expect(refusals, ['unknown_memory']);

    // The logical request timed out; its physical future is still pending.
    // Complete it with a healthy old reading while the fresh caller waits.
    final afterEviction = monitor.sampleAfterPending();
    late.complete(ram(3500));
    await tester.pump();
    expect(await afterEviction, isNull);
    expect(calls, 1);
    expect(monitor.latest, isNull);
    expect(monitor.history, isEmpty);
    expect(refusals, ['unknown_memory', 'unknown_memory']);

    // Only a genuinely new platform sample may certify memory.
    final current = await monitor.sampleAfterPending();
    expect(current?.availableBytes, 850 << 20);
    expect(calls, 2);
    expect(refusals.last, 'resident_headroom');
    final recovered = await monitor.sampleAfterPending();
    expect(recovered?.availableBytes, 3500 << 20);
    expect(calls, 3);
    expect(refusals, ['unknown_memory', 'unknown_memory', 'resident_headroom']);
    expect(monitor.history.length, 2);
  });

  test('engine readings preserve zero and reject invalid CPU percentages', () {
    final tracker = WindowsEngineProcessTracker();
    addTearDown(tracker.dispose);
    final lease = tracker.register(123);
    final reading = ResourceSample({
      'enginePid': 123, 'engineGeneration': lease.generation,
      'engineRssBytes': 4096, 'engineCpuPercent': 0, 'appCpuPercent': 12.5,
    });
    expect(reading.belongsTo(lease), isTrue);
    expect(reading.engineCpuPercent, 0);
    expect(reading.engineRssBytes, 4096);
    expect(reading.appCpuPercent, 12.5);
    tracker.unregister(lease);
    final replacement = tracker.register(123);
    expect(reading.belongsTo(replacement), isFalse);
    for (final value in [null, -1, 101, double.nan, double.infinity, '25']) {
      final invalid = ResourceSample({
        'engineCpuPercent': value, 'appCpuPercent': value,
      });
      expect(invalid.engineCpuPercent, isNull);
      expect(invalid.appCpuPercent, isNull);
    }
  });

  test('late Windows native sample cannot attach to a replacement process', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const channel = MethodChannel('com.aiorchestrator/resources');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final tracker = WindowsEngineProcessTracker.instance;
    final first = tracker.register(123);
    WindowsEngineProcessLease? replacement;
    final monitor = ResourceMonitor(logger: (_) {});
    addTearDown(() {
      monitor.dispose();
      tracker.unregister(first);
      if (replacement != null) tracker.unregister(replacement!);
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    final entered = Completer<void>();
    final reply = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.arguments, {'enginePid': 123});
      entered.complete();
      return reply.future;
    });
    final pending = monitor.sample();
    await entered.future;
    tracker.unregister(first);
    replacement = tracker.register(123);
    reply.complete({'enginePid': 123, 'engineRssBytes': 4096,
      'engineCpuPercent': 25, 'appCpuPercent': 5});
    final reading = await pending;
    expect(reading?.enginePid, isNull);
    expect(reading?.engineRssBytes, isNull);
    expect(reading?.engineCpuPercent, isNull);
    expect(reading?.appCpuPercent, 5);
  });

  test('system CPU accepts measured zero and rejects unavailable or invalid data', () {
    for (final value in [0, 37.5, 100]) {
      expect(ResourceSample({'systemCpuPercent': value}).systemCpuPercent,
          value.toDouble());
    }
    for (final value in [null, -1, 101, double.nan, double.infinity, '25']) {
      expect(ResourceSample({'systemCpuPercent': value}).systemCpuPercent,
          isNull);
    }
    expect(ResourceSample({}).systemCpuPercent, isNull);
    expect(ResourceSample({'rssBytes': 123456}).rssBytes, 123456);
  });

  test('Windows resource channel returns real RAM fields without inventing Android data',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const channel = MethodChannel('com.aiorchestrator/resources');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final monitor = ResourceMonitor(logger: (_) {});
    addTearDown(() {
      monitor.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'sample');
      return {'availableBytes': 4 << 30, 'totalBytes': 16 << 30};
    });
    final sample = await monitor.sample();
    expect(sample?.availableBytes, 4 << 30);
    expect(sample?.totalBytes, 16 << 30);
    expect(sample?.thresholdBytes, isNull);
    expect(sample?.pressure, 'normal');
    expect(sample?.critical, isFalse);
    expect(sample?.windowsPressureThresholdBytes, (16 << 30) ~/ 20);
  });
  test('Windows physical RAM pressure recognizes owner logs and preserves unknown data', () {
    for (final available in [13742080, 478056448, 0]) {
      final reading = ResourceSample({
        'windowsSample': true,
        'totalBytes': 16784617472,
        'availableBytes': available,
      });
      expect(reading.pressure, 'critical', reason: '$available');
      expect(reading.thresholdBytes, isNull);
    }
    expect(ResourceSample({'windowsSample': true, 'totalBytes': 16 << 30,
      'availableBytes': 1100 << 20}).pressure, 'high');
    expect(ResourceSample({'windowsSample': true, 'totalBytes': 16 << 30,
      'availableBytes': 4 << 30}).pressure, 'normal');
    expect(ResourceSample({'windowsSample': true,
      'availableBytes': 0}).pressure, 'unknown');
    expect(ResourceSample({'totalBytes': 16 << 30,
      'availableBytes': 13742080}).pressure, 'unknown');
  });

  test('Phi remembers pressure after unloading and uses a smaller next session',
      () async {
    var data = <Object?, Object?>{
      'availableBytes': 892604416,
      'thresholdBytes': 408944640,
      'totalBytes': 7575265280,
    };
    final monitor = ResourceMonitor(
      sampler: () async => data,
      logger: (_) {},
    );

    final underLoad = await monitor.sample();
    expect(underLoad!.pressured, isTrue);
    monitor.recordModelPressure('phi3_5_mini');

    data = <Object?, Object?>{
      'availableBytes': 3970293760,
      'thresholdBytes': 408944640,
      'totalBytes': 7575265280,
    };
    final recovered = await monitor.sample();
    expect(recovered!.pressured, isFalse);

    final profile = ResourceProfile.select(
      recovered,
      phi: true,
      requestedGpuLayers: 50,
      memoryConstrained: monitor.isMemoryConstrained('phi3_5_mini'),
    );
    expect(
      <int>[profile.context, profile.batch, profile.microBatch],
      <int>[1536, 64, 16],
    );
    expect(profile.reason, 'phi_memory_recovery');
    expect(
      NativeGenerationBudget.generationReserve(
        context: profile.context,
        promptTokens: 1188,
        requested: 1024,
        safetyMargin: 32,
      ),
      316,
    );
    expect(monitor.isMemoryConstrained('nemotron3_nano_4b'), isFalse);

    var cancelled = false;
    monitor.addCriticalListener(() => cancelled = true);
    data = <Object?, Object?>{
      'availableBytes': 922714112,
      'thresholdBytes': 408944640,
      'trimLevel': 15,
    };
    expect((await monitor.sample())!.critical, isTrue);
    expect(cancelled, isTrue);

    monitor.dispose();
  });

  test('learned profiles do not change unrelated models or CPU defaults', () {
    expect(
      ResourceProfile.select(
        null,
        phi: false,
        memoryConstrained: true,
      ).context,
      4096,
    );
    expect(ResourceProfile.select(null, phi: true).context, 2048);
  });

  test('8 GiB phones use a smaller non-Phi allocation before pressure', () {
    final sample = ResourceSample({
      'totalBytes': 7575265280, 'availableBytes': 2255867904,
      'thresholdBytes': 408944640,
    });
    expect(sample.pressured, isFalse);
    final profile = ResourceProfile.select(sample, phi: false);
    expect(profile.context, 2048);
    expect(profile.batch, 128);
    expect(profile.microBatch, 32);
    expect(profile.reason, 'device_memory_conservative');
    expect(ResourceProfile.select(ResourceSample({'totalBytes': 12 << 30}),
        phi: false).context, 4096);
  });
  test('aggressive non-Phi GPU offload starts pressure-compatible', () {
    final sample = ResourceSample({
      'totalBytes': 7575265280,
      'availableBytes': 2255867904,
      'thresholdBytes': 408944640,
    });
    final profile = ResourceProfile.select(
      sample,
      phi: false,
      requestedGpuLayers: 50,
    );
    expect(profile.context, 2048);
    expect(profile.batch, 128);
    expect(profile.microBatch, 32);
    expect(profile.reason, 'device_gpu_conservative');
  });

  test('aggressive Phi GPU offload starts pressure-compatible', () {
    final sample = ResourceSample({
      'totalBytes': 7575265280,
      'availableBytes': 2255867904,
      'thresholdBytes': 408944640,
    });
    final conservative = ResourceProfile.select(
      sample,
      phi: true,
      requestedGpuLayers: 10,
    );
    expect(conservative.microBatch, 64);
    expect(conservative.reason, 'phi_conservative');

    final aggressive = ResourceProfile.select(
      sample,
      phi: true,
      requestedGpuLayers: 50,
    );
    expect(aggressive.context, 2048);
    expect(aggressive.batch, 128);
    expect(aggressive.microBatch, 32);
    expect(aggressive.reason, 'phi_gpu_conservative');
  });

  test('native prefill receipt distinguishes measured cold, warm and unknown',
      () {
    const geometry = {'context': 1536, 'batch': 64, 'micro_batch': 16,
      'gpu_layers': 7, 'decode_calls': 12, 'prefill_ms': 1000};
    final cold = nativePrefillTelemetry({
      ...geometry, 'reused_tokens': 0, 'prefilled_tokens': 128});
    expect(cold, contains('prompt_tokens=128 reused_tokens=0 prefilled_tokens=128'));
    expect(cold, contains('prefill_ms=1000 decode_calls=12 gpu_layers=7'));
    expect(cold, contains('n_ctx=1536 n_batch=64 n_ubatch=16'));
    final measured = {...geometry, 'reused_tokens': 0, 'prefilled_tokens': 128,
      'prefill_decode_count': 2, 'prefill_decode_total_us': 800000,
      'prefill_decode_max_us': 500000};
    expect(nativePrefillTelemetry(measured), endsWith(
      'prefill_decode_count=2 prefill_decode_total_us=800000 prefill_decode_max_us=500000'));
    for (final bad in [
      {'prefill_decode_count': -1}, {'prefill_decode_count': 3},
      {'prefill_decode_total_us': 1001000}, {'prefill_decode_max_us': 900000},
      {'prefill_decode_max_us': 300000},
    ]) {
      expect(nativePrefillTelemetry({...measured, ...bad}), cold);
    }
    final warm = nativePrefillTelemetry({
      ...geometry, 'reused_tokens': 96, 'prefilled_tokens': 32});
    expect(warm, contains('prompt_tokens=128 reused_tokens=96 prefilled_tokens=32'));
    final unknown = nativePrefillTelemetry({'reused_tokens': 0, 'prefill_ms': -1});
    expect(unknown, contains('prompt_tokens=-1 reused_tokens=0 prefilled_tokens=-1'));
    expect(unknown, contains('prefill_ms=-1'));
    final inconsistent = nativePrefillTelemetry({
      ...geometry, 'reused_tokens': 1536, 'prefilled_tokens': 1});
    expect(inconsistent, contains('prompt_tokens=-1'));
    final overflow = nativePrefillTelemetry({
      ...geometry, 'reused_tokens': 0x7fffffffffffffff, 'prefilled_tokens': 1});
    expect(overflow, contains('prompt_tokens=-1 reused_tokens=-1 prefilled_tokens=1'));
    final negative = nativePrefillTelemetry({
      ...geometry, 'reused_tokens': -2, 'prefilled_tokens': 32});
    expect(negative, contains('prompt_tokens=-1 reused_tokens=-1 prefilled_tokens=32'));
  });

  test('logging and listener errors cannot prevent remaining RAM guards',
      () async {
    var guarded = false;
    final monitor = ResourceMonitor(
      sampler: () async => {'lowMemory': true},
      logger: (_) => throw StateError('log storage unavailable'),
    );
    monitor.addCriticalListener(() => throw StateError('failed handler'));
    monitor.addCriticalListener(() => guarded = true);
    final sample = await monitor.sample();
    expect(sample?.critical, isTrue);
    expect(guarded, isTrue);
    monitor.dispose();
  });
  test('battery temperature is exposed only as the Android thermal proxy', () {
    final sample = ResourceSample(<Object?, Object?>{
      'batteryTempDeciC': 367,
    });
    expect(sample.batteryTemperatureDeciC, 367);
    expect(sample.batteryTemperatureC, 36.7);
    expect(
      ResourceSample(<Object?, Object?>{'batteryTempDeciC': -1})
          .batteryTemperatureC,
      isNull,
    );
  });

  test('benchmark hardware profile uses only device class metadata', () {
    final sample = ResourceSample(<Object?, Object?>{
      'deviceManufacturer': 'samsung',
      'deviceModel': 'SM-S721B',
      'deviceName': 'r12s',
      'sdkInt': 36,
      'primaryAbi': 'arm64-v8a',
      'totalBytes': 7575265280,
    });

    expect(
      sample.benchmarkHardwareProfile,
      'android|manufacturer:samsung|model:SM-S721B|device:r12s|'
      'sdk:36|abi:arm64-v8a|ram:7575265280',
    );
  });

  test('partial and non-finite samples do not claim normal memory', () {
    expect(ResourceSample({}).pressure, 'unknown');
    expect(ResourceSample({'availableBytes': double.infinity}).availableBytes,
        isNull);
    expect(
        ResourceSample({'availableBytes': 2 << 30, 'thresholdBytes': 100})
            .pressure,
        'normal');
    expect(ResourceSample({'lowMemory': true}).pressure, 'critical');
  });
  test('disposed monitor cannot restart platform polling', () async {
    var calls = 0;
    final monitor = ResourceMonitor(
        sampler: () async {
          calls++;
          return {};
        },
        logger: (_) {});
    monitor.dispose();
    monitor.retain();
    expect(await monitor.sample(), isNull);
    expect(calls, 0);
  });
  test('unknown memory stays unknown, UI hidden is not critical pressure', () {
    final sample = ResourceSample({'trimLevel': 20});
    expect(sample.availableBytes, isNull);
    expect(sample.critical, isFalse);
    expect(sample.pressured, isFalse);
    expect(ResourceProfile.select(null, phi: false).context, 4096);
    expect(ResourceProfile.select(null, phi: true).context, 2048);
  });
  test('system threshold and running critical signal activate the guard', () {
    for (final values in [
      {'lowMemory': true},
      {'trimLevel': 15},
      {'availableBytes': 100, 'thresholdBytes': 100},
    ]) {
      final sample = ResourceSample(values);
      expect(sample.critical, isTrue);
      final profile = ResourceProfile.select(sample, phi: false);
      expect(profile.context, 2048);
      expect(profile.microBatch, 32);
      expect(minResourceGenerationLimit(profile.context), 1024);
    }
  });
  test(
    'sampling coalesces concurrent callers and bounds the history',
    () async {
      var calls = 0;
      final gate = Completer<Map<Object?, Object?>?>();
      final monitor = ResourceMonitor(
        sampler: () {
          calls++;
          return calls == 1
              ? gate.future
              : Future.value({'availableBytes': 123});
        },
        logger: (_) {},
      );
      final first = monitor.sample();
      final second = monitor.sample();
      expect(calls, 1);
      gate.complete({'availableBytes': 456});
      expect(await first, same(await second));
      for (var i = 0; i < 70; i++) {
        await monitor.sample();
      }
      expect(monitor.history.length, 60);
      monitor.dispose();
    },
  );
  test(
    'sample failure clears stale RAM and never becomes a zero reading',
    () async {
      var fail = false;
      final monitor = ResourceMonitor(
        sampler: () async {
          if (fail) throw StateError('sensor unavailable');
          return {'lowMemory': true};
        },
        logger: (_) {},
      );
      var cancellations = 0;
      monitor.addCriticalListener(() {
        cancellations++;
      });
      await monitor.sample();
      expect(cancellations, 1);
      fail = true;
      await monitor.sample();
      expect(monitor.latest, isNull);
      expect(cancellations, 1);
      monitor.dispose();
    },
  );
  test('waitForNonCritical ignores sticky critical samples until recovery',
      () async {
    var call = 0;
    final monitor = ResourceMonitor(
      sampler: () async {
        call += 1;
        if (call < 3) {
          return <Object?, Object?>{
            'availableBytes': 3 << 30,
            'thresholdBytes': 408944640,
            'trimLevel': 15,
          };
        }
        return <Object?, Object?>{
          'availableBytes': 3 << 30,
          'thresholdBytes': 408944640,
          'trimLevel': 0,
        };
      },
      logger: (_) {},
    );

    final recovered = await monitor.waitForNonCritical(
      timeout: const Duration(milliseconds: 100),
      pollInterval: const Duration(milliseconds: 1),
    );

    expect(recovered, isTrue);
    expect(call, 3);
    monitor.dispose();
  });

  test('waitForNonCritical fails closed when pressure never recovers',
      () async {
    final monitor = ResourceMonitor(
      sampler: () async => <Object?, Object?>{
        'availableBytes': 3 << 30,
        'thresholdBytes': 408944640,
        'trimLevel': 15,
      },
      logger: (_) {},
    );

    final recovered = await monitor.waitForNonCritical(
      timeout: const Duration(milliseconds: 5),
      pollInterval: const Duration(milliseconds: 1),
    );

    expect(recovered, isFalse);
    monitor.dispose();
  });

  test('RAM recovery rejects incomplete and invalid threshold samples', () async {
    final readings = <Map<Object?, Object?>>[
      {},
      {'trimLevel': 0},
      {'availableBytes': 3 << 30},
      {'thresholdBytes': 400 << 20},
      {'availableBytes': 3 << 30, 'thresholdBytes': 0},
      {'availableBytes': 3 << 30, 'thresholdBytes': 400 << 20},
    ];
    var calls = 0;
    final monitor = ResourceMonitor(
      sampler: () async => readings[calls++],
      logger: (_) {},
    );
    addTearDown(monitor.dispose);
    expect(await monitor.waitForNonCritical(
      timeout: const Duration(seconds: 2),
      pollInterval: Duration.zero,
    ), isTrue);
    expect(calls, readings.length);
  });

  test('RAM recovery never accepts an indefinitely unknown sample', () async {
    final monitor = ResourceMonitor(
      sampler: () async => {'trimLevel': 0},
      logger: (_) {},
    );
    addTearDown(monitor.dispose);
    expect(await monitor.waitForNonCritical(
      timeout: const Duration(milliseconds: 10),
      pollInterval: const Duration(milliseconds: 1),
    ), isFalse);
  });

  test('RAM recovery honors cancellation during an in-flight sample', () async {
    final entered = Completer<void>();
    final reply = Completer<Map<Object?, Object?>?>();
    var cancelled = false;
    final monitor = ResourceMonitor(
      sampler: () {
        entered.complete();
        return reply.future;
      },
      logger: (_) {},
    );
    addTearDown(monitor.dispose);
    final waiting = monitor.waitForNonCritical(
      isCancelled: () => cancelled,
    );
    await entered.future;
    cancelled = true;
    reply.complete({'availableBytes': 3 << 30, 'thresholdBytes': 400 << 20});
    expect(await waiting, isFalse);
  });

  testWidgets('panel release preserves inference sampling lease', (
    tester,
  ) async {
    var calls = 0;
    final monitor = ResourceMonitor(
      sampler: () async {
        calls++;
        return {};
      },
      logger: (_) {},
    );
    monitor.retain(); // inference
    monitor.retain(); // panel
    await tester.pump();
    monitor.release();
    await tester.pump(const Duration(seconds: 2));
    expect(calls, 2);
    monitor.release();
    await tester.pump(const Duration(seconds: 4));
    expect(calls, 2);
    monitor.dispose();
  });

  test('native prefill timeout uses observed cumulative counters only', () {
    const metrics = <String, int>{
      'decode_calls': 12, 'gpu_layers': 10, 'context': 1536,
      'batch': 64, 'micro_batch': 16,
      // Native worker counters may still hold the previous generation.
      'reused_tokens': 100, 'prefilled_tokens': 200, 'prefill_ms': 80,
    };
    expect(nativePrefillTimeoutTelemetry(
      waitMs: 90001, promptTokens: 785, decodeBaseline: 4, metrics: metrics,
    ), 'wait_ms=90001 prompt_tokens=785 decode_baseline=4 decode_current=12 '
        'gpu_layers=10 n_ctx=1536 n_batch=64 n_ubatch=16');
    expect(nativePrefillTimeoutTelemetry(
      waitMs: -2, promptTokens: 1537, decodeBaseline: 20,
      metrics: {...metrics, 'gpu_layers': -2, 'batch': 0, 'micro_batch': 0x7fffffffffffffff},
    ), 'wait_ms=-1 prompt_tokens=-1 decode_baseline=20 decode_current=-1 '
        'gpu_layers=-1 n_ctx=1536 n_batch=-1 n_ubatch=-1');
    expect(nativePrefillTimeoutTelemetry(
      waitMs: 90001, promptTokens: 785, decodeBaseline: 0,
      metrics: {...metrics, 'batch': 2048, 'micro_batch': 4096},
    ), 'wait_ms=90001 prompt_tokens=785 decode_baseline=0 decode_current=12 '
        'gpu_layers=10 n_ctx=1536 n_batch=-1 n_ubatch=-1');
    expect(nativePrefillTimeoutTelemetry(
      waitMs: 90001, promptTokens: 785, decodeBaseline: 0,
      metrics: {...metrics, 'batch': 64, 'micro_batch': 128},
    ), 'wait_ms=90001 prompt_tokens=785 decode_baseline=0 decode_current=12 '
        'gpu_layers=10 n_ctx=1536 n_batch=64 n_ubatch=-1');
    expect(nativePrefillTimeoutTelemetry(
      waitMs: 90001, promptTokens: 785, decodeBaseline: -1, metrics: {},
    ), 'wait_ms=90001 prompt_tokens=785 decode_baseline=-1 decode_current=-1 '
        'gpu_layers=-1 n_ctx=-1 n_batch=-1 n_ubatch=-1');
  });
}
