import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_engine_process_tracker.dart';
import 'package:ai_orchestrator/core/runtime/inference/windows_generation_metrics.dart';

/// Unknown readings stay null. RSS, native heap and system RAM are distinct;
/// they must never be added together as an estimate of app memory.
class ResourceSample {
  ResourceSample(Map<Object?, Object?> data, {DateTime? timestamp})
      : timestamp = timestamp ?? DateTime.now(),
        windowsSample = data['windowsSample'] == true,
        availableBytes = _number(data['availableBytes']),
        totalBytes = _number(data['totalBytes']),
        windowsCommitAvailableBytes = _number(data['windowsCommitAvailableBytes']),
        thresholdBytes = _number(data['thresholdBytes']),
        rssBytes = _number(data['rssBytes']),
        systemCpuPercent = _percent(data['systemCpuPercent']),
        appCpuPercent = _percent(data['appCpuPercent']),
        enginePid = _positiveInt(data['enginePid']),
        engineGeneration = _positiveInt(data['engineGeneration']),
        engineRssBytes = _number(data['engineRssBytes']),
        engineCpuPercent = _percent(data['engineCpuPercent']),
        nativeHeapBytes = _number(data['nativeHeapBytes']),
        batteryTemperatureDeciC = _number(data['batteryTempDeciC']),
        deviceManufacturer = _text(data['deviceManufacturer']),
        deviceModel = _text(data['deviceModel']),
        deviceName = _text(data['deviceName']),
        sdkInt = _number(data['sdkInt']),
        primaryAbi = _text(data['primaryAbi']),
        androidPressureEvidenceKnown = data['lowMemory'] is bool &&
            data['trimLevel'] is int &&
            const <int>{0, 5, 10, 15, 20, 40, 60, 80}.contains(data['trimLevel']),
        lowMemory = data['lowMemory'] == true,
        trimLevel = _number(data['trimLevel']) ?? 0;

  final DateTime timestamp;
  final bool windowsSample;
  final int? windowsCommitAvailableBytes;

  // A diagnostic physical-RAM threshold alone never proves that the
  // system-wide commit limit is exhausted. Unknown remains unknown.
  bool get windowsCommitExhausted => windowsSample &&
      windowsCommitAvailableBytes == 0;

  /// Diagnostic policy, not an OS low-memory notification or allocation guarantee.
  /// Reserve 5% of physical RAM, bounded to 256–1024 MiB.
  int? get windowsPressureThresholdBytes {
    final total = totalBytes;
    if (!windowsSample || total == null || total <= 0) return null;
    return (total ~/ 20).clamp(256 * 1048576, 1024 * 1048576).toInt();
  }
  int? get effectiveThresholdBytes => windowsSample
      ? windowsPressureThresholdBytes : thresholdBytes;
  final double? systemCpuPercent, appCpuPercent, engineCpuPercent;
  final int? enginePid, engineGeneration, engineRssBytes;

  bool belongsTo(WindowsEngineProcessLease? lease) =>
      lease != null && enginePid == lease.pid &&
      engineGeneration == lease.generation;

  static int? _positiveInt(Object? value) =>
      value is int && value > 0 ? value : null;
  final int? availableBytes,
      totalBytes,
      thresholdBytes,
      rssBytes,
      nativeHeapBytes,
      batteryTemperatureDeciC,
      sdkInt;
  final String? deviceManufacturer, deviceModel, deviceName, primaryAbi;
  final bool androidPressureEvidenceKnown;
  final bool lowMemory;
  final int trimLevel;

  /// Read-only Android battery temperature proxy in degrees Celsius.
  ///
  /// This is not SoC junction temperature and must not be presented as one.
  double? get batteryTemperatureC => batteryTemperatureDeciC == null
      ? null
      : batteryTemperatureDeciC! / 10.0;
  static int? _number(Object? value) =>
      value is num && value.isFinite && value >= 0 ? value.toInt() : null;

  static double? _percent(Object? value) =>
      value is num && value.isFinite && value >= 0 && value <= 100
          ? value.toDouble()
          : null;

  static String? _text(Object? value) {
    final text = value is String ? value.trim() : '';
    return text.isEmpty ? null : text;
  }

  String get benchmarkHardwareProfile => <String>[
        'android',
        'manufacturer:${deviceManufacturer ?? 'unknown'}',
        'model:${deviceModel ?? 'unknown'}',
        'device:${deviceName ?? 'unknown'}',
        'sdk:${sdkInt ?? -1}',
        'abi:${primaryAbi ?? 'unknown'}',
        'ram:${totalBytes ?? -1}',
      ].join('|');

  // UI_HIDDEN=20 and background levels are lifecycle signals, not evidence
  // of foreground RAM pressure. Android 14+ may omit trim notifications.
  bool get critical =>
      lowMemory ||
      trimLevel == 15 ||
      (availableBytes != null &&
          effectiveThresholdBytes != null &&
          availableBytes! <= effectiveThresholdBytes!);
  bool get pressured =>
      critical ||
      trimLevel == 5 ||
      trimLevel == 10 ||
      (availableBytes != null &&
          effectiveThresholdBytes != null &&
          availableBytes! < effectiveThresholdBytes! + 512 * 1024 * 1024);
  String get pressure => critical
      ? 'critical'
      : pressured
          ? 'high'
          : availableBytes != null && effectiveThresholdBytes != null
              ? 'normal'
              : 'unknown';
}

/// Admission for aggressive Vulkan on shared-memory Android devices. The
/// GGUF file size is a conservative weight-footprint proxy, NOT measured RAM,
/// VRAM or a guarantee that a session will fit. Leave smaller GPU requests,
/// CPU and known devices above 8 GiB on their existing policy.
class AndroidVulkanMemoryRefusal implements Exception {
  const AndroidVulkanMemoryRefusal(this.reason, this.message);
  final String reason, message;
  @override
  String toString() => message;
}

class AndroidVulkanAdmissionCancelled implements Exception {
  const AndroidVulkanAdmissionCancelled();
}

/// Exact-token, in-process one-time consent. Never persisted or serialized.
class AndroidVulkanExperimentPermit {
  AndroidVulkanExperimentPermit({required this.sessionId, required this.modelId,
      required this.modelPath, required this.issuedAt,
      this.boundedPartialProbe = false, this.matchedFourThreadProbe = false});
  final String sessionId, modelId, modelPath;
  final DateTime issuedAt;
  final bool boundedPartialProbe;
  final bool matchedFourThreadProbe;
  static const matchedFourThreadPrompt = 'Rispondi solo OK dopo aver letto: 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60 61 62 63 64 65 66 67 68 69 70 71 72 73 74 75 76 77 78 79 80';
  static bool matchesFourThreadInput(String model, String prompt) =>
      model == 'qwen3_4b' && prompt.trim() == matchedFourThreadPrompt;
  // Keep the matched receipt boundary identical to native
  // sanitize_prompt_for_generation (ASCII space, tab, CR, LF only).
  static String matchedFourThreadNativePrompt(String prompt) => prompt
      .replaceFirst(RegExp(r'^[ \t\r\n]+'), '')
      .replaceFirst(RegExp(r'[ \t\r\n]+$'), '');
  static bool matchesFourThreadEffectivePrompt(
      String prompt, String nativePrompt, int nativeTokens) =>
      prompt.length == 424 && nativePrompt.length == 423 && nativeTokens == 270;
  static bool matchesFourThreadGeometry(Map<String, int> geometry,
      Map<String, int> threads) => geometry['gpu_layers'] == 5 &&
      geometry['context'] == 1536 && geometry['batch'] == 128 &&
      geometry['micro_batch'] == 16 && threads['threads'] == 4 &&
      threads['batch_threads'] == 4;
  int? requestedGpuLayers, selectedGpuLayers, actualGpuLayers, minimumAvailableBytes,
      maximumBatteryTemperatureDeciC;
  int sampledReadings = 0;

  /// Diagnostic aggregate of observed samples; never represents an OS peak.
  void observeProbeSample(ResourceSample? sample) {
    if (!boundedPartialProbe || sample == null) return;
    sampledReadings++;
    final available = sample.availableBytes;
    final temperature = sample.batteryTemperatureDeciC;
    if (available != null &&
        (minimumAvailableBytes == null || available < minimumAvailableBytes!)) {
      minimumAvailableBytes = available;
    }
    if (temperature != null && (maximumBatteryTemperatureDeciC == null ||
        temperature > maximumBatteryTemperatureDeciC!)) {
      maximumBatteryTemperatureDeciC = temperature;
    }
  }

  bool _claimed = false;
  int? nativeSessionId;
  static final _permits = Expando<AndroidVulkanExperimentPermit>();
  static AndroidVulkanExperimentPermit? forToken(CancellationToken? token) =>
      token == null ? null : _permits[token];
  static void bind(CancellationToken token, AndroidVulkanExperimentPermit permit) {
    if (_permits[token] != null) {
      throw StateError('Vulkan experiment already bound.');
    }
    _permits[token] = permit;
  }
  bool matches(String session, String? model, String? path) =>
      session == sessionId && model == modelId && path == modelPath;
  bool claim(DateTime now, {required String? model, required String path}) {
    if (_claimed) return false;
    _claimed = true;
    final age = now.difference(issuedAt);
    return !age.isNegative && age <= const Duration(seconds: 30) &&
        model == modelId && path == modelPath;
  }
}

/// Budgeted, temporary partial GPU geometry. This is a conservative planning
/// estimate for mmap-backed host weights, never a proof of successful
/// allocation or a measured VRAM value on shared-memory Android devices.
class AndroidVulkanPartialPlan {
  const AndroidVulkanPartialPlan(this.layers, this.weightBytes,
      this.estimatedAdditionalBytes, {this.selectedProfile = profile});
  final int layers, weightBytes, estimatedAdditionalBytes;
  static const profile = ResourceProfile(1536, 64, 16, 'vulkan_partial_headroom');
  static const wideProbeProfile = ResourceProfile(1536, 128, 16, 'vulkan_probe_wide_batch');
  final ResourceProfile selectedProfile;
}

/// Scope and cache-provenance rules are shared by production and behavioral
/// tests. Ordinary is explicit; unknown callers remain outside adaptation.
class AndroidVulkanAdaptiveScope {
  static bool allows({
    required bool ordinaryProductionRequest,
    required bool verification,
    required bool experiment,
    required bool benchmark,
    required bool backgrounded,
  }) => ordinaryProductionRequest && !verification && !experiment &&
      !benchmark && !backgrounded;

  static bool canReuse({required bool adaptiveSession, required bool allowed}) =>
      !adaptiveSession || allowed;
}

/// Immediately after adaptive acquisition, confirm the exact native handle
/// still reports an active context and real GPU layers. Only this narrow
/// handshake is translated into a memory-admission refusal: later generation
/// errors retain their ordinary classification.
class AndroidVulkanAdaptiveHandshake {
  const AndroidVulkanAdaptiveHandshake._(this.context, this.gpuLayers);
  final int context, gpuLayers;

  static Future<AndroidVulkanAdaptiveHandshake> verify({
    required int Function() active,
    required Map<String, int> Function() metrics,
    required int minimumContext,
    required Future<void> Function() release,
  }) async {
    try {
      if (active() != 1) throw StateError('Inactive adaptive native handle.');
      final reading = metrics();
      final context = reading['context'];
      final gpuLayers = reading['gpu_layers'];
      if (context == null || context <= minimumContext ||
          gpuLayers == null || gpuLayers <= 0) {
        throw StateError('Adaptive native metrics incomplete.');
      }
      return AndroidVulkanAdaptiveHandshake._(context, gpuLayers);
    } on Object {
      try {
        await release();
      } on Object {
        throw const AndroidVulkanMemoryRefusal('partial_handshake_cleanup_pending',
            'Sessione Vulkan parziale non chiusa in sicurezza.');
      }
      throw const AndroidVulkanMemoryRefusal('partial_handshake_failed',
          'Sessione Vulkan parziale non verificabile prima della risposta.');
    }
  }
}

class AndroidVulkanMemoryAdmission {
  static const maxDeviceBytes = 8 * 1024 * 1024 * 1024;
  static const headroomBytes = 512 * 1024 * 1024;
  static const aggressiveLayers = 32;

  static bool prospectiveRequest(ResourceSample? sample, {
    required int requestedGpuLayers,
  }) {
    if (requestedGpuLayers < aggressiveLayers) return false;
    final total = sample?.totalBytes;
    // Without total RAM we cannot establish that the device is outside
    // this guard. Unknown must not be interpreted as a larger device.
    return total == null || total <= maxDeviceBytes;
  }

  static bool applies(ResourceSample? sample, {
    required int requestedGpuLayers, required String backend,
  }) => backend == 'VULKAN' &&
      prospectiveRequest(sample, requestedGpuLayers: requestedGpuLayers);

  /// Before backend initialization there is no evidence of an actual
  /// Vulkan session. Classify only the aggressive request, to stop an
  /// implicit Cloud fallback on critical pressure before allocation.
  static bool scopedCritical(ResourceSample? sample, {
    required int requestedGpuLayers, required String? verifiedBackend,
    required bool nativeRouteKnown, required bool scopedResident,
  }) {
    if (nativeRouteKnown) return scopedResident;
    if (verifiedBackend == null) {
      return prospectiveRequest(sample, requestedGpuLayers: requestedGpuLayers);
    }
    return applies(sample, requestedGpuLayers: requestedGpuLayers,
        backend: verifiedBackend);
  }

  static bool _validSample(ResourceSample? sample) {
    final total = sample?.totalBytes;
    final available = sample?.availableBytes;
    final threshold = sample?.thresholdBytes;
    return total != null && total > 0 &&
        available != null && available <= total &&
        threshold != null && threshold > 0 && threshold <= total;
  }

  static AndroidVulkanMemoryRefusal _unknown() =>
      const AndroidVulkanMemoryRefusal('unknown_memory',
          'Memoria disponibile non verificabile per Vulkan. '
          'Riprova o scegli un modello più leggero.');
  static String _mib(int bytes) => (bytes ~/ 1048576).toString();

  static AndroidVulkanMemoryRefusal? coldRefusal(ResourceSample? sample, {
    required int modelBytes, required int requestedGpuLayers,
    required String backend,
  }) {
    if (!applies(sample, requestedGpuLayers: requestedGpuLayers, backend: backend)) {
      return null;
    }
    if (!_validSample(sample) || modelBytes <= 0) return _unknown();
    final reading = sample!;
    final reserve = reading.thresholdBytes! + headroomBytes;
    final required = modelBytes + reserve;
    if (reading.pressured || reading.availableBytes! < required) {
      return AndroidVulkanMemoryRefusal('cold_headroom',
          'Memoria insufficiente per avviare Vulkan: '
          '${_mib(reading.availableBytes!)} MiB disponibili, '
          'stima prudenziale minima ${_mib(required + 1048575)} MiB. '
          'Libera memoria o scegli un modello più leggero.');
    }
    return null;
  }

  /// Preserve the original full admission rule; a healthy ordinary foreground
  /// request that cannot afford it may instead choose a bounded suffix of real
  /// GGUF transformer blocks. mmap host pages are reclaimable, not guaranteed
  /// resident RAM. Reserve the existing OS floor + 512 MiB, another 256 MiB
  /// for reduced-context compute/KV (increasing with file size), and twice
  /// the selected weight bytes for upload/staging. The workspace margin is
  /// an estimate, not model-specific KV/driver allocation evidence.
  /// Never infer block sizes from model names or parameters.
  static const ordinaryPartialMaxLayers = 10;
  static const explicitPartialProbeMaxLayers = 14;

  static AndroidVulkanPartialPlan? partialPlan(ResourceSample? sample, {
    required int modelBytes, required int requestedGpuLayers,
    required String backend, required List<int> blockBytes,
  }) => _partialPlan(sample, modelBytes: modelBytes,
      requestedGpuLayers: requestedGpuLayers, backend: backend,
      blockBytes: blockBytes, maxLayers: ordinaryPartialMaxLayers);

  /// Planning only: never authorizes or performs a native allocation.
  /// A separately authorized cold probe can compare bounded geometry using
  /// the identical production estimate and all of its telemetry predicates.
  /// The original aggressive request must remain the admission scope.
  static AndroidVulkanPartialPlan? planExplicitPartialProbe(ResourceSample? sample, {
    required int modelBytes, required int requestedGpuLayers,
    required String backend, required List<int> blockBytes,
    required int maxLayers,
    bool wideLogicalBatch = false,
  }) {
    if (maxLayers < 1 || maxLayers > explicitPartialProbeMaxLayers) return null;
    return _partialPlan(sample, modelBytes: modelBytes,
        requestedGpuLayers: requestedGpuLayers, backend: backend,
        blockBytes: blockBytes, maxLayers: maxLayers,
        requireColdHeadroomRefusal: false, wideLogicalBatch: wideLogicalBatch);
  }

  static AndroidVulkanPartialPlan? _partialPlan(ResourceSample? sample, {
    required int modelBytes, required int requestedGpuLayers,
    required String backend, required List<int> blockBytes,
    required int maxLayers,
    bool requireColdHeadroomRefusal = true,
    bool wideLogicalBatch = false,
  }) {
    final refusal = coldRefusal(sample, modelBytes: modelBytes,
        requestedGpuLayers: requestedGpuLayers, backend: backend);
    if (!applies(sample, requestedGpuLayers: requestedGpuLayers,
          backend: backend) ||
        (requireColdHeadroomRefusal ? refusal?.reason != 'cold_headroom' :
          refusal != null && refusal.reason != 'cold_headroom') ||
        freshForegroundRefusal(sample) != null ||
        blockBytes.length < 2 || blockBytes.length > 512) {
      return null;
    }
    var blockTotal = 0;
    for (final bytes in blockBytes) {
      if (bytes <= 0 || bytes > modelBytes - blockTotal) return null;
      blockTotal += bytes;
    }
    const minimumWorkspaceBytes = 256 * 1024 * 1024;
    final scaledWorkspaceBytes = modelBytes ~/ 8 +
        (modelBytes % 8 == 0 ? 0 : 1);
    final baseWorkspaceBytes = scaledWorkspaceBytes > minimumWorkspaceBytes
        ? scaledWorkspaceBytes : minimumWorkspaceBytes;
    // Same KV/context and microbatch graph capacity. Reserve additional
    // headroom for the larger host logical batch and transient allocations.
    // This is a conservative allowance, not a measured native peak.
    final workspaceBytes = baseWorkspaceBytes +
        (wideLogicalBatch ? 16 * 1024 * 1024 : 0);
    final reading = sample!;
    final remaining = reading.availableBytes! -
        reading.thresholdBytes! - headroomBytes - workspaceBytes;
    if (remaining <= 0) return null;
    final weightBudget = remaining ~/ 2;
    var selected = 0;
    var weightBytes = 0;
    // llama.cpp assigns the final transformer blocks first. Leave at least
    // one CPU block and exclude output/embedding offload.
    for (var i = blockBytes.length - 1;
         i > 0 && selected < maxLayers && selected < requestedGpuLayers; i--) {
      final next = blockBytes[i];
      if (next > weightBudget - weightBytes) break;
      weightBytes += next;
      selected++;
    }
    if (selected == 0) return null;
    return AndroidVulkanPartialPlan(selected, weightBytes,
        workspaceBytes + 2 * weightBytes,
        selectedProfile: wideLogicalBatch ? AndroidVulkanPartialPlan.wideProbeProfile
            : AndroidVulkanPartialPlan.profile);
  }

  static AndroidVulkanMemoryRefusal? residentRefusal(ResourceSample? sample) {
    if (!_validSample(sample)) return _unknown();
    final reading = sample!;
    if (reading.pressured) {
      return AndroidVulkanMemoryRefusal('resident_headroom',
          'Memoria insufficiente per continuare Vulkan: '
          '${_mib(reading.availableBytes!)} MiB disponibili, '
          'riserva minima ${_mib(reading.thresholdBytes! + headroomBytes + 1048575)} MiB. '
          'Libera memoria o scegli un modello più leggero.');
    }
    return null;
  }

  /// Stronger temporary policy for the owner-requested experiment only.
  /// UI_HIDDEN (20) is a lifecycle signal, not proof of RAM pressure, but a
  /// background experiment cannot establish foreground normal operation.
  /// BACKGROUND/MODERATE/COMPLETE (40/60/80) are background trim signals.
  /// Only an explicit zero and current, complete normal reading qualify.
  static AndroidVulkanMemoryRefusal? experimentResidentRefusal(ResourceSample? sample) =>
      freshForegroundRefusal(sample, experiment: true);

  /// The higher-layer bounded probe also requires a readable cool battery.
  /// This is a conservative proxy, not a measured SoC junction temperature.
  static AndroidVulkanMemoryRefusal? boundedProbeResidentRefusal(ResourceSample? sample) {
    final refusal = experimentResidentRefusal(sample);
    if (refusal != null) return refusal;
    final temperature = sample?.batteryTemperatureDeciC;
    if (temperature == null || temperature >= 450) {
      return const AndroidVulkanMemoryRefusal('probe_temperature',
          'Prova Vulkan adattativa sospesa: temperatura batteria non verificabile o troppo elevata.');
    }
    return null;
  }

  /// Require current complete evidence for conservative reduced geometry too;
  /// this is a telemetry predicate, not an experiment permit.
  static AndroidVulkanMemoryRefusal? freshForegroundRefusal(ResourceSample? sample, {
    bool experiment = false,
  }) {
    if (sample == null || !_validSample(sample) || sample.windowsSample ||
        !sample.androidPressureEvidenceKnown) return _unknown();
    final age = DateTime.now().difference(sample.timestamp);
    if (age.isNegative || age > const Duration(seconds: 3)) return _unknown();
    final ordinary = residentRefusal(sample);
    if (ordinary != null) return ordinary;
    if (sample.trimLevel != 0) {
      return AndroidVulkanMemoryRefusal(experiment ? 'experiment_trim' : 'adaptive_trim',
          experiment
              ? 'Esperimento Vulkan sospeso: segnale di memoria o app in background.'
              : 'Vulkan sospeso: segnale di memoria o app in background.');
    }
    return null;
  }

  /// A completed response stays successful, but an uncertain or pressured
  /// resident allocation is not retained for a future scoped request.
  static bool releaseAfterGeneration(ResourceSample? sample, {
    required bool scopedResident,
  }) => sample?.pressured == true ||
      (scopedResident && residentRefusal(sample) != null);

  /// The same gate wraps the production allocation call and synthetic tests.
  static Future<T> admitCold<T>(ResourceSample? sample, {
    required int modelBytes, required int requestedGpuLayers,
    required String backend, required Future<T> Function() create,
    bool Function()? isCancelled,
    AndroidVulkanExperimentPermit? experiment,
    String? modelId,
    String? modelPath,
    bool ordinaryProductionRequest = false,
    List<int>? adaptiveBlockBytes,
    void Function(AndroidVulkanPartialPlan)? selectPartial,
  }) async {
    final scoped = applies(sample, requestedGpuLayers: requestedGpuLayers,
        backend: backend);
    if (scoped && isCancelled?.call() == true) {
      throw const AndroidVulkanAdmissionCancelled();
    }
    final refusal = coldRefusal(sample, modelBytes: modelBytes,
        requestedGpuLayers: requestedGpuLayers, backend: backend);
    if (experiment != null) {
      final now = DateTime.now();
      final authorized = experiment.claim(now,
          model: modelId, path: modelPath ?? '');
      if (!authorized || !scoped || modelBytes <= 0 || isCancelled?.call() == true) {
        throw const AndroidVulkanMemoryRefusal('experiment_refused',
            'Esperimento Vulkan non autorizzato o non disponibile.');
      }
      if (experiment.matchedFourThreadProbe &&
          (!experiment.boundedPartialProbe || requestedGpuLayers != 50 ||
           modelId != 'qwen3_4b')) {
        throw const AndroidVulkanMemoryRefusal('matched_probe_scope_refused',
            'La prova a 4 thread richiede Qwen3 4B e profilo Vulkan 50.');
      }
      experiment.observeProbeSample(sample);
      final currentRefusal = experiment.boundedPartialProbe
          ? boundedProbeResidentRefusal(sample) : experimentResidentRefusal(sample);
      if (currentRefusal != null) throw currentRefusal;
      if (experiment.boundedPartialProbe) {
        final plan = adaptiveBlockBytes == null || selectPartial == null ? null :
            planExplicitPartialProbe(sample, modelBytes: modelBytes,
                requestedGpuLayers: requestedGpuLayers, backend: backend,
                blockBytes: adaptiveBlockBytes,
                // The matched probe may cap down to five, never round up.
                maxLayers: experiment.matchedFourThreadProbe ? 5 : explicitPartialProbeMaxLayers,
                wideLogicalBatch: true);
        if (plan == null) {
          throw const AndroidVulkanMemoryRefusal('probe_budget_unavailable',
              'Nessuna geometria Vulkan adattativa verificabile per questa prova.');
        }
        if (isCancelled?.call() == true) {
          throw const AndroidVulkanAdmissionCancelled();
        }
        if (experiment.matchedFourThreadProbe &&
            (plan.layers != 5 || plan.selectedProfile.context != 1536 ||
             plan.selectedProfile.batch != 128 || plan.selectedProfile.microBatch != 16)) {
          throw AndroidVulkanMemoryRefusal('matched_probe_geometry_refused',
              plan.layers != 5
                  ? 'La prova richiede 5 layer; la stima prudenziale ne consente ${plan.layers}. Nessuna prova eseguita.'
                  : 'Il profilo previsto non corrisponde al confronto. Nessuna prova eseguita.');
        }
        experiment.requestedGpuLayers = requestedGpuLayers;
        experiment.selectedGpuLayers = plan.layers;
        selectPartial!(plan);
        return create();
      }
      // Only the file-size proxy is optional; the OS reserve stays mandatory.
      if (refusal != null && refusal.reason != 'cold_headroom') throw refusal;
      return create();
    }
    if (refusal != null) {
      final partial = !ordinaryProductionRequest ||
          adaptiveBlockBytes == null || selectPartial == null
          ? null : partialPlan(sample, modelBytes: modelBytes,
              requestedGpuLayers: requestedGpuLayers, backend: backend,
              blockBytes: adaptiveBlockBytes);
      if (partial == null) throw refusal;
      if (isCancelled?.call() == true) {
        throw const AndroidVulkanAdmissionCancelled();
      }
      selectPartial!(partial);
    }
    return create();
  }

  /// Release the exact loaded handle before returning any refusal; if
  /// shutdown fails, preserve that error and never reuse an uncertain handle.
  static Future<void> ensureResident(ResourceSample? sample, {
    required Future<void> Function() release,
    bool experiment = false,
    bool boundedPartialProbe = false,
  }) async {
    final refusal = boundedPartialProbe ? boundedProbeResidentRefusal(sample) :
        experiment ? experimentResidentRefusal(sample) : residentRefusal(sample);
    if (refusal == null) return;
    await release();
    throw refusal;
  }
}

/// Numeric-only native prefill receipt. A missing metric is not a zero-token
/// cache hit. The values come from the current native generation handle.
String nativePrefillTelemetry(Map<String, int> metrics) {
  int value(String key) {
    final metric = metrics[key];
    return metric != null && metric >= 0 && metric <= 999999999 ? metric : -1;
  }
  final reused = value('reused_tokens');
  final prefilled = value('prefilled_tokens');
  final context = value('context');
  // Require a coherent native capacity and avoid summing untrusted or
  // inconsistent counters (including an integer overflow).
  final total = context > 0 && prefilled >= 0 && prefilled <= context &&
      reused >= 0 && reused <= context - prefilled
      ? reused + prefilled : -1;
  final count = value('prefill_decode_count');
  final sumUs = value('prefill_decode_total_us');
  final maxUs = value('prefill_decode_max_us');
  final batch = value('batch');
  final prefillMs = value('prefill_ms');
  final complete = total >= 0 && prefilled > 0 && batch > 0 &&
      count == (prefilled + batch - 1) ~/ batch &&
      sumUs >= 0 && maxUs >= 0 && maxUs <= sumUs &&
      sumUs <= count * maxUs && prefillMs >= 0 &&
      sumUs < (prefillMs + 1) * 1000;
  final aggregate = complete
      ? ' prefill_decode_count=$count prefill_decode_total_us=$sumUs '
          'prefill_decode_max_us=$maxUs'
      : '';
  return 'prompt_tokens=$total reused_tokens=$reused '
      'prefilled_tokens=$prefilled prefill_ms=${value('prefill_ms')} '
      'decode_calls=${value('decode_calls')} gpu_layers=${value('gpu_layers')} '
      'n_ctx=${value('context')} n_batch=${value('batch')} '
      'n_ubatch=${value('micro_batch')}$aggregate';
}

/// Numeric watchdog receipt from the existing snapshot, without additional FFI.
/// Decode counters are cumulative on a handle; they are not token counts.
/// The baseline is observed after generation startup, not before prefill.
String nativePrefillTimeoutTelemetry({
  required int waitMs,
  required int promptTokens,
  required int decodeBaseline,
  required Map<String, int> metrics,
}) {
  int value(int? metric) =>
      metric != null && metric >= 0 && metric <= 999999999 ? metric : -1;
  int positive(int? metric) {
    final checked = value(metric);
    return checked > 0 ? checked : -1;
  }
  final context = positive(metrics['context']);
  final prompt = positive(promptTokens);
  final safePrompt = context > 0 && prompt > context ? -1 : prompt;
  final batch = positive(metrics['batch']);
  final safeBatch = context > 0 && batch > context ? -1 : batch;
  final micro = positive(metrics['micro_batch']);
  final safeMicro = (batch > 0 && micro > batch) ||
      (context > 0 && micro > context) ? -1 : micro;
  final baseline = value(decodeBaseline);
  final current = value(metrics['decode_calls']);
  final safeCurrent = baseline >= 0 && current >= 0 && current < baseline
      ? -1 : current;
  return 'wait_ms=${value(waitMs)} prompt_tokens=$safePrompt '
      'decode_baseline=$baseline decode_current=$safeCurrent '
      'gpu_layers=${value(metrics['gpu_layers'])} n_ctx=$context '
      'n_batch=$safeBatch n_ubatch=$safeMicro';
}

int minResourceGenerationLimit(int context) => (context ~/ 2).clamp(1, 2048);

class ResourceProfile {
  const ResourceProfile(this.context, this.batch, this.microBatch, this.reason);
  final int context, batch, microBatch;
  final String reason;
  static ResourceProfile select(
    ResourceSample? sample, {
    required bool phi,
    int requestedGpuLayers = 0,
    bool memoryConstrained = false,
  }) {
    // Keep the learned budget after unloading restores free system RAM.
    // Phi has a large KV cache: shrink it without disabling GPU offload.
    if (phi && memoryConstrained) {
      return const ResourceProfile(1536, 64, 16, 'phi_memory_recovery');
    }
    if (sample?.pressured == true) {
      return const ResourceProfile(2048, 128, 32, 'pressure');
    }
    if (phi) {
      // Aggressive GPU offload on Phi leaves substantially less free RAM.
      // Start with the same micro-batch used under pressure so a healthy
      // cached session does not have to be torn down only to shrink 64 -> 32.
      if (requestedGpuLayers >= 32) {
        return const ResourceProfile(2048, 128, 32, 'phi_gpu_conservative');
      }
      return const ResourceProfile(2048, 128, 64, 'phi_conservative');
    }
    // Keep a smaller KV/compute allocation on phones with at most 8 GiB.
    // Free RAM alone can look healthy before weights become resident.
    final total = sample?.totalBytes;
    if (total != null && total > 0 && total <= 8 * 1024 * 1024 * 1024) {
      // Current main already uses pressure-compatible geometry for 3B-class
      // non-Phi models on <=8 GiB phones. Keep that safety baseline and only
      // refine the diagnostic reason when aggressive Vulkan offload is active.
      return ResourceProfile(
        2048,
        128,
        32,
        requestedGpuLayers >= 32
            ? 'device_gpu_conservative'
            : 'device_memory_conservative',
      );
    }
    return const ResourceProfile(4096, 512, 128, 'baseline');
  }
}

/// Sampling is owned by active inference and visible panels, not by a route.
/// At most one platform request is in flight. The ring and persisted event
/// stream are bounded; no network operation is performed by this service.
class ResourceMonitor extends ChangeNotifier {
  ResourceMonitor({
    Future<Map<Object?, Object?>?> Function()? sampler,
    void Function(String)? logger,
  })  : _sampler = sampler ?? _platformSample,
        _logger = logger ?? RuntimeEventLog.instance.emit;
  static final instance = ResourceMonitor();
  static const _channel = MethodChannel('com.aiorchestrator/resources');
  final Future<Map<Object?, Object?>?> Function() _sampler;
  final void Function(String) _logger;
  final Queue<ResourceSample> _history = Queue<ResourceSample>();
  List<ResourceSample> get history => List.unmodifiable(_history);
  ResourceSample? latest;
  Map<String, int> native = const {};
  Map<String, int> Function()? readNative;
  String phase = 'idle';
  // Shared by chat/provider instances, bounded, and local to this process.
  // A healthy post-release sample must not erase pressure learned under load.
  final Set<String> _memoryConstrainedModels = <String>{};
  bool isMemoryConstrained(String model) =>
      _memoryConstrainedModels.contains(model);
  void recordModelPressure(String model) {
    if (model.isEmpty || _disposed) return;
    if (_memoryConstrainedModels.length >= 16 &&
        !_memoryConstrainedModels.contains(model)) {
      _memoryConstrainedModels.remove(_memoryConstrainedModels.first);
    }
    _memoryConstrainedModels.add(model);
  }
  Timer? _timer;
  Future<ResourceSample?>? _pending;
  Future<Map<Object?, Object?>?>? _sensorPending;
  int _owners = 0;
  bool _disposed = false;
  final Set<VoidCallback> _criticalListeners = {};
  void addCriticalListener(VoidCallback listener) =>
      _criticalListeners.add(listener);
  void removeCriticalListener(VoidCallback listener) =>
      _criticalListeners.remove(listener);

  static Future<Map<Object?, Object?>?> _platformSample() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.windows)) {
      return null;
    }
    if (defaultTargetPlatform != TargetPlatform.windows) {
      return _channel.invokeMapMethod<Object?, Object?>('sample');
    }
    final tracker = WindowsEngineProcessTracker.instance;
    final lease = tracker.current;
    final data = await _channel.invokeMapMethod<Object?, Object?>(
      'sample', lease == null ? null : {'enginePid': lease.pid},
    );
    if (data == null) return null;
    final clean = Map<Object?, Object?>.of(data);
    clean['windowsSample'] = true;
    clean.remove('engineGeneration');
    if (lease != null && identical(tracker.current, lease) &&
        clean['enginePid'] == lease.pid) {
      clean['engineGeneration'] = lease.generation;
    } else {
      clean.remove('enginePid');
      clean.remove('engineRssBytes');
      clean.remove('engineCpuPercent');
    }
    return clean;
  }

  void retain() {
    if (_disposed) return;
    _owners++;
    _timer ??= Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(sample());
    });
    unawaited(sample());
  }

  void release() {
    if (_owners > 0) _owners--;
    if (_owners == 0) {
      _timer?.cancel();
      _timer = null;
    }
  }

  Future<ResourceSample?> sample() => _disposed
      ? Future.value(null)
      : _pending ??= _takeSample().whenComplete(() {
          _pending = null;
        });

  /// Use the same scoped resident decision throughout prefill/streaming.
  /// The caller owns cancellation and removes the listener in its finally.
  VoidCallback watchVulkanHeadroom({
    required bool Function() enabled,
    required void Function(AndroidVulkanMemoryRefusal) onRefusal,
    bool experiment = false,
    bool boundedPartialProbe = false,
    void Function(ResourceSample?)? observe,
  }) {
    void onSample() {
      if (!enabled()) return;
      try { observe?.call(latest); } on Object {
        // Diagnostic callbacks must not bypass the admission watcher.
      }
      final refusal = boundedPartialProbe
          ? AndroidVulkanMemoryAdmission.boundedProbeResidentRefusal(latest)
          : experiment
          ? AndroidVulkanMemoryAdmission.experimentResidentRefusal(latest)
          : AndroidVulkanMemoryAdmission.residentRefusal(latest);
      if (refusal != null) onRefusal(refusal);
    }
    addListener(onSample);
    return () => removeListener(onSample);
  }

  /// Wait for any earlier sample before taking a new observation, e.g.
  /// after eviction. A timed-out platform request still remains unknown.
  Future<ResourceSample?> sampleAfterPending() async {
    final pending = _pending;
    if (pending != null) await pending;
    return sample();
  }

  /// Waits for Android memory pressure to become genuinely non-critical.
  ///
  /// A running-critical trim callback is intentionally respected, but Android
  /// telemetry keeps the most recent trim level for a short bounded window.
  /// Callers that retry immediately after unloading a model can therefore see
  /// a stale critical signal even when free RAM has already recovered.
  ///
  /// This helper never treats an unavailable sample as healthy and remains
  /// bounded/cancellable so runtime gates still fail closed.
  Future<bool> waitForNonCritical({
    Duration timeout = const Duration(seconds: 12),
    Duration pollInterval = const Duration(seconds: 1),
    bool Function()? isCancelled,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!_disposed) {
      if (isCancelled?.call() == true) {
        return false;
      }

      final reading = await sample();
      // Cancellation/disposal can happen while the platform sample is in flight.
      if (_disposed || isCancelled?.call() == true) return false;
      // A partial reading (e.g. trim level only) cannot establish recovery.
      // Require actual available RAM and a valid positive OS threshold.
      final threshold = reading?.effectiveThresholdBytes;
      if (reading != null &&
          !reading.critical &&
          reading.availableBytes != null &&
          threshold != null &&
          threshold > 0) {
        return true;
      }

      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        return false;
      }

      final delay = remaining < pollInterval ? remaining : pollInterval;
      if (delay > Duration.zero) {
        await Future<void>.delayed(delay);
      }
    }
    return false;
  }
  Future<ResourceSample?> _takeSample() async {
    ResourceSample? reading;
    try {
      if (_sensorPending != null) {
        // Concurrent healthy callers already share _pending. A physical
        // request still outstanding in a *new* logical sample has timed out.
        // Never reinterpret its late bytes as a fresh RAM observation, or
        // start another platform request while it remains in flight.
        // Keep the async boundary so _pending owns listener notification.
        await Future<void>.value();
      } else {
        final pending = _sensorPending =
            Future<Map<Object?, Object?>?>.sync(_sampler).whenComplete(() {
          _sensorPending = null;
        });
        final data = await pending.timeout(const Duration(seconds: 1));
        if (data != null) reading = ResourceSample(data);
      }
    } on Object {
      /* Missing plugin/unsupported platform is not zero RAM. */
    }
    if (_disposed) return null;
    latest = reading;
    try {
      native = Map<String, int>.of(readNative?.call() ?? const {})
        ..removeWhere((key, value) => value < 0);
    } on Object {
      native = const {};
    }
    if (reading != null) {
      if (_history.length >= 60) _history.removeFirst();
      _history.addLast(reading);
      try {
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
          final current = reading.belongsTo(WindowsEngineProcessTracker.instance.current);
          _logger('[WINDOWS_PROCESS_RESOURCE] system_cpu=${reading.systemCpuPercent ?? -1} '
              'app_cpu=${reading.appCpuPercent ?? -1} '
              'app_rss_bytes=${reading.rssBytes ?? -1} '
              'engine_cpu=${current ? reading.engineCpuPercent ?? -1 : -1} '
              'engine_rss_bytes=${current ? reading.engineRssBytes ?? -1 : -1}');
        }
        final windowsPhase = WindowsGenerationMetrics.instance.phase;
        final samplePhase = reading.windowsSample
            ? (windowsPhase == 'preparing' || windowsPhase == 'streaming'
                ? windowsPhase : 'idle')
            : phase;
        _logger(
          '[RESOURCE_SAMPLE] available_bytes=${reading.availableBytes ?? -1} '
          'rss_bytes=${reading.rssBytes ?? -1} native_heap_bytes=${reading.nativeHeapBytes ?? -1} '
          'battery_temp_decic=${reading.batteryTemperatureDeciC ?? -1} '
          'critical=${reading.critical} phase=$samplePhase '
          'gpu_layers=${native['gpu_layers'] ?? -1} '
          'decode_calls=${native['decode_calls'] ?? -1} '
          'prefill_ms=${native['prefill_ms'] ?? -1} '
          'total_bytes=${reading.totalBytes ?? -1} threshold_bytes=${reading.thresholdBytes ?? -1} '
          'windows_pressure_threshold_bytes=${reading.windowsPressureThresholdBytes ?? -1} '
          'windows_commit_available_bytes=${reading.windowsCommitAvailableBytes ?? -1} '
          'pressure=${reading.pressure} low_memory=${reading.lowMemory} trim_level=${reading.trimLevel} '
          'n_ctx=${native['context'] ?? -1} n_batch=${native['batch'] ?? -1} '
          'n_ubatch=${native['micro_batch'] ?? -1}',
        );
      } on Object {
        // Diagnostics must never disable the memory guard or sampling.
      }
      if (reading.critical) {
        for (final listener in List<VoidCallback>.of(_criticalListeners)) {
          try {
            listener();
          } on Object {
            // Notify every owner even if another cancellation handler fails.
          }
        }
      }
    }
    notifyListeners();
    return reading;
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _criticalListeners.clear();
    readNative = null;
    super.dispose();
  }
}
