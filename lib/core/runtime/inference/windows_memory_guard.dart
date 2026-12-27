import 'package:ai_orchestrator/core/runtime/inference/resource_monitor.dart';
import 'package:ai_orchestrator/native/runtime/windows/windows_large_model_admission.dart';

enum WindowsMemoryPressureReason { commitExhausted, cpuAdmission, cpuCritical, liveCpuAdmission }

class WindowsMemoryPressure implements Exception {
  const WindowsMemoryPressure([this.reason = WindowsMemoryPressureReason.commitExhausted]);
  final WindowsMemoryPressureReason reason;
  static const message =
      'Local inference stopped: Windows system commit limit exhausted. '
      'Free memory or select a smaller model.';
  static const cpuAdmissionMessage =
      'Local CPU inference was not started: available RAM is insufficient or '
      'could not be measured. Free memory, select a smaller model, or use a '
      'compatible GPU. The selected model was not changed.';
  static const cpuCriticalMessage =
      'Local CPU inference stopped: available physical RAM became critically low. '
      'Free memory or select a smaller model.';
  @override
  String toString() => switch (reason) {
    WindowsMemoryPressureReason.commitExhausted => message,
    WindowsMemoryPressureReason.cpuAdmission => cpuAdmissionMessage,
    WindowsMemoryPressureReason.cpuCritical => cpuCriticalMessage,
    WindowsMemoryPressureReason.liveCpuAdmission =>
      'Live CPU Modern non avviato: RAM fisica o commit insufficienti o non verificabili. Libera memoria e riprova. Il modello resta selezionato.',
  };
}

/// Owns a sampling lease only during one model load or generation.
/// GPU routes keep their commit-only emergency protection. CPU cold loads
/// require a separate fresh RAM estimate, and only extreme known physical
/// pressure aborts an active CPU request.
class WindowsMemoryGuard {
  WindowsMemoryGuard(this.monitor, {required this.abort});
  final ResourceMonitor monitor;
  final void Function() abort;
  bool _active = false;
  bool _cpuPressureEnabled = false;
  WindowsMemoryPressure? _failure;
  bool get tripped => _failure != null;

  // Physical memory is reclaimable on Windows, so do not abort ordinary
  // pressure (<5% RAM). The observed 79 MiB is an emergency on a 16 GiB PC.
  static const cpuEmergencyBytes = 128 * 1024 * 1024;

  Future<void> start() async {
    if (_active) return;
    _active = true;
    monitor.addListener(_onSample);
    monitor.retain();
    await monitor.sample();
    check();
  }

  /// Call immediately before a cold CPU load (after the previous resident has
  /// exited). The existing CPU estimate includes model bytes and a reserve.
  /// Unknown/failed samples must never be treated as free memory.
  Future<void> admitCpuColdLoad(int modelBytes, {bool requireFreshCommit = false}) async {
    // Strict Live must not reuse a pre-shutdown or timed-out platform sample.
    // Requires ResourceMonitor's logical/physical freshness fix (#1578).
    final reading = requireFreshCommit
        ? await monitor.sampleAfterPending() : await monitor.sample();
    check();
    final available = reading?.availableBytes;
    final total = reading?.totalBytes;
    final commit = reading?.windowsCommitAvailableBytes;
    if (reading?.windowsSample != true ||
        reading?.critical != false || available == null ||
        !WindowsLargeModelAdmission.cpuFits(modelBytes, available) ||
        (requireFreshCommit && (total == null || total <= 0 ||
          available > total || commit == null ||
          !WindowsLargeModelAdmission.cpuFits(modelBytes, commit)))) {
      throw WindowsMemoryPressure(requireFreshCommit
          ? WindowsMemoryPressureReason.liveCpuAdmission
          : WindowsMemoryPressureReason.cpuAdmission);
    }
    enableCpuPressure();
  }

  /// Strict Live warm CPU keeps the resident model charged: reserve only
  /// additional working headroom, against both real physical RAM and real
  /// commit, instead of counting the model weights a second time.
  Future<void> admitLiveCpuWarm() async {
    final reading = await monitor.sampleAfterPending();
    check();
    final available = reading?.availableBytes;
    final total = reading?.totalBytes;
    final commit = reading?.windowsCommitAvailableBytes;
    const reserve = WindowsLargeModelAdmission.reserveBytes;
    if (reading?.windowsSample != true || reading?.critical != false ||
        available == null || total == null || total <= 0 ||
        available > total || available < reserve ||
        commit == null || commit < reserve) {
      throw const WindowsMemoryPressure(WindowsMemoryPressureReason.liveCpuAdmission);
    }
    enableCpuPressure();
  }

  /// Use for an already resident CPU or a large CPU load admitted through the
  /// existing, request-scoped large-model budget/confirmation. No second cold
  /// budget is charged to a warm model.
  void enableCpuPressure() {
    _cpuPressureEnabled = true;
    _onSample();
    check();
  }

  void _onSample() {
    if (!_active || tripped) return;
    final reading = monitor.latest;
    if (reading?.windowsCommitExhausted == true) {
      _failure = const WindowsMemoryPressure();
    } else if (_cpuPressureEnabled && reading?.windowsSample == true &&
        reading?.availableBytes != null &&
        reading!.availableBytes! <= cpuEmergencyBytes) {
      _failure = const WindowsMemoryPressure(WindowsMemoryPressureReason.cpuCritical);
    }
    if (tripped) abort();
  }

  void check() {
    final failure = _failure;
    if (failure != null) throw failure;
  }

  void release() {
    if (!_active) return;
    _active = false;
    monitor.removeListener(_onSample);
    monitor.release();
  }
}
