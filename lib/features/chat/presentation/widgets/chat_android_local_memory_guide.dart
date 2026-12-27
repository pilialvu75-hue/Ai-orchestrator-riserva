import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:ai_orchestrator/core/runtime/app_localizations.dart';
import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/features/local_ai/domain/entities/ai_model.dart';

const _mib = 1024 * 1024;
const _maxInspectedModels = 24;

/// Measured bytes from an explicitly requested, previously validated model.
/// This is only a fresh local file observation, not a new model certification.
Future<int?> readInstalledGgufBytes(AiModel model) async {
  final path = model.localPath;
  if (!model.isDownloaded ||
      model.validationStatus != ModelValidationStatus.validatedOk ||
      path == null || path.trim().isEmpty) return null;
  RandomAccessFile? handle;
  try {
    // Refuse the final path component if it is a link or any special file.
    // On POSIX, the mode bits also distinguish regular files from devices.
    // These are pre-open observations, not an atomic no-follow guarantee;
    // a racing path change can still fail or stall, hence the single-flight
    // reader below. The guide never certifies the path for later inference.
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) return null;
    final stat = await FileStat.stat(path);
    if (stat.type != FileSystemEntityType.file ||
        (!Platform.isWindows && (stat.mode & 0xf000) != 0x8000)) return null;
    handle = await File(path).open(mode: FileMode.read);
    final bytes = await handle.length();
    final magic = await handle.read(4);
    if (bytes < 4 || !listEquals(magic, const [0x47, 0x47, 0x55, 0x46])) {
      return null;
    }
    return bytes;
  } on Object {
    return null;
  } finally {
    try {
      await handle?.close();
    } on Object {
      // Read-only guide; failure is never interpreted as model availability.
    }
  }
}

/// All guide instances live on the UI isolate and share one physical read.
/// A logical timeout never releases the lease while the underlying read
/// (including its handle close) is still in flight. A later dialog reports
/// busy instead of spawning another potentially stuck operation.
class _AndroidLocalMemoryReadGate {
  static Future<int?>? _pending;

  static Future<({int? bytes, bool busy})> read(
      Future<int?> Function() reader) async {
    if (_pending != null) return (bytes: null, busy: true);
    final completion = Completer<int?>();
    _pending = completion.future;
    unawaited(() async {
      try {
        completion.complete(await reader());
      } on Object {
        completion.complete(null);
      } finally {
        _pending = null;
      }
    }());
    try {
      final bytes = await completion.future.timeout(
          const Duration(milliseconds: 500));
      return (bytes: bytes, busy: false);
    } on TimeoutException {
      return (bytes: null, busy: true);
    }
  }
}

enum AndroidLocalMemoryEstimate { unknown, blocked, notRefused }

typedef AndroidLocalMemoryGuideRow = ({
  AiModel model,
  int? bytes,
  AndroidLocalMemoryEstimate estimate,
});

class AndroidLocalMemoryGuideReport {
  const AndroidLocalMemoryGuideReport({
    required this.models,
    required this.totalModels,
    required this.availableBytes,
    required this.pressured,
    required this.fileCheckBusy,
  });

  final List<AndroidLocalMemoryGuideRow> models;
  final int totalModels;
  final int? availableBytes;
  final bool pressured, fileCheckBusy;

  /// Use the same admission policy's fresh reading and reserve. Advisory
  /// only: the real pre-allocation guard independently rechecks after eviction.
  static Future<AndroidLocalMemoryGuideReport?> measure({
    required List<AiModel> installed,
    required Future<int?> Function(AiModel) readBytes,
    required Future<ResourceSample?> Function() sample,
    required bool Function() isCancelled,
  }) async {
    final eligible = installed.where((model) =>
        model.isDownloaded &&
        model.validationStatus == ModelValidationStatus.validatedOk &&
        (model.localPath?.trim().isNotEmpty ?? false) &&
        (model.platformTarget == null ||
          model.platformTarget == 'all' || model.platformTarget == 'android'))
        .toList()
      ..sort((a, b) => a.sizeBytes.compareTo(b.sizeBytes));
    final measured = <({AiModel model, int? bytes})>[];
    bool fileCheckBusy = false;
    for (final model in eligible.take(_maxInspectedModels)) {
      if (isCancelled()) return null;
      final result = await _AndroidLocalMemoryReadGate.read(
          () => readBytes(model));
      if (isCancelled()) return null;
      final bytes = result.bytes;
      measured.add((model: model, bytes: bytes != null && bytes >= 4 ? bytes : null));
      if (result.busy) {
        fileCheckBusy = true;
        break;
      }
    }
    if (isCancelled()) return null;
    measured.sort((a, b) {
      if (a.bytes == null && b.bytes != null) return 1;
      if (a.bytes != null && b.bytes == null) return -1;
      final value = (a.bytes ?? 0).compareTo(b.bytes ?? 0);
      return value != 0 ? value : a.model.id.compareTo(b.model.id);
    });

    ResourceSample? reading;
    try {
      reading = await sample().timeout(const Duration(seconds: 3));
    } on Object {
      // Never reuse an earlier healthy reading after a failed observation.
    }
    if (isCancelled()) return null;
    int? available;
    bool pressured = false;
    bool canEstimate = false;
    if (reading != null && !reading.windowsSample) {
      final age = DateTime.now().difference(reading.timestamp);
      final total = reading.totalBytes;
      final free = reading.availableBytes;
      final threshold = reading.thresholdBytes;
      if (!age.isNegative && age <= const Duration(seconds: 3) &&
          total != null && total > 0 && free != null && free <= total) {
        available = free;
        pressured = reading.pressured;
        canEstimate = threshold != null && threshold > 0 && threshold <= total &&
            AndroidVulkanMemoryAdmission.applies(reading,
              requestedGpuLayers: AndroidVulkanMemoryAdmission.aggressiveLayers,
              backend: 'VULKAN');
      }
    }
    AndroidLocalMemoryEstimate estimate(int? bytes) {
      if (!canEstimate || bytes == null) return AndroidLocalMemoryEstimate.unknown;
      final refusal = AndroidVulkanMemoryAdmission.coldRefusal(reading,
          modelBytes: bytes,
          requestedGpuLayers: AndroidVulkanMemoryAdmission.aggressiveLayers,
          backend: 'VULKAN');
      if (refusal == null) return AndroidLocalMemoryEstimate.notRefused;
      return refusal.reason == 'cold_headroom'
          ? AndroidLocalMemoryEstimate.blocked
          : AndroidLocalMemoryEstimate.unknown;
    }
    return AndroidLocalMemoryGuideReport(
      models: List.unmodifiable(measured.map((row) =>
          (model: row.model, bytes: row.bytes, estimate: estimate(row.bytes)))),
      totalModels: eligible.length,
      availableBytes: available,
      pressured: pressured,
      fileCheckBusy: fileCheckBusy,
    );
  }
}

/// Explicit on-demand diagnostic only. This dialog cannot download, select,
/// load, change a runtime mode, or send model data to a provider.
class ChatAndroidLocalMemoryGuide extends StatefulWidget {
  const ChatAndroidLocalMemoryGuide({
    super.key,
    required this.installed,
    this.readBytes = readInstalledGgufBytes,
    required this.sample,
  });

  final List<AiModel> installed;
  final Future<int?> Function(AiModel) readBytes;
  final Future<ResourceSample?> Function() sample;

  @override
  State<ChatAndroidLocalMemoryGuide> createState() =>
      _ChatAndroidLocalMemoryGuideState();
}

class _ChatAndroidLocalMemoryGuideState
    extends State<ChatAndroidLocalMemoryGuide> {
  late final Future<AndroidLocalMemoryGuideReport?> _report;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    _report = AndroidLocalMemoryGuideReport.measure(
        installed: widget.installed, readBytes: widget.readBytes,
        sample: widget.sample, isCancelled: () => _cancelled || !mounted);
  }

  @override
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _cancelled = true;
      },
      child: AlertDialog(
      key: const Key('android-local-memory-guide'),
      title: Text(l10n.t('local_memory_guide_title')),
      content: FutureBuilder<AndroidLocalMemoryGuideReport?>(
        future: _report,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(widthFactor: 1, heightFactor: 1,
                child: CircularProgressIndicator());
          }
          final report = snapshot.data;
          return SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.t('local_memory_guide_intro')),
                  const SizedBox(height: 12),
                  Text(report?.availableBytes == null
                      ? l10n.t('local_memory_guide_ram_unknown')
                      : '${l10n.t('local_memory_guide_available')}: ${report!.availableBytes! ~/ _mib} MiB'),
                  if (report?.pressured == true)
                    Text(l10n.t('local_memory_guide_pressure')),
                  if (report?.fileCheckBusy == true)
                    Text(l10n.t('local_memory_guide_file_busy')),
                  const SizedBox(height: 12),
                  Text(l10n.t('local_memory_guide_measured')),
                  if (report != null && report.models.length < report.totalModels)
                    Text('${l10n.t('local_memory_guide_partial')}: ${report.models.length}/${report.totalModels}'),
                  for (final row in report?.models ?? const <AndroidLocalMemoryGuideRow>[])
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${row.model.displayName}: ${row.bytes == null ? l10n.t('local_memory_guide_file_unknown') : '${(row.bytes! + _mib - 1) ~/ _mib} MiB'}'),
                          Text(l10n.t(switch (row.estimate) {
                            AndroidLocalMemoryEstimate.unknown => 'local_memory_guide_estimate_unknown',
                            AndroidLocalMemoryEstimate.blocked => 'local_memory_guide_estimate_blocked',
                            AndroidLocalMemoryEstimate.notRefused => 'local_memory_guide_estimate_not_refused',
                          })),
                        ],
                      ),
                    ),
                  if (report == null)
                    Text(l10n.t('local_models_check_failed'))
                  else if (report.models.isEmpty)
                    Text(l10n.t('no_local_model')),
                ],
              ),
            ),
          );
        },
      ),
      actions: [
        TextButton(onPressed: () {
          _cancelled = true;
          Navigator.pop(context);
        }, child: Text(l10n.t('dismiss'))),
      ],
      ),
    );
  }
}
