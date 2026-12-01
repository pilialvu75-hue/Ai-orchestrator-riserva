import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/presentation/chat/controllers/execution_hardware_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ExecutionHardwareController', () {
    test('extracts the llama.cpp backend from runtime logs', () {
      expect(
        ExecutionHardwareController.backendFromRuntimeLog(
          '[GPU_ASSIGN] session=1 n_gpu_layers=99 backend=vulkan',
        ),
        'vulkan',
      );

      expect(
        ExecutionHardwareController.backendFromRuntimeLog(
          '[GPU_DETECT] vulkan=disabled gpu_layers=0 backend=cpu',
        ),
        'cpu',
      );

      expect(
        ExecutionHardwareController.backendFromRuntimeLog(
          '[GPU_DETECT] vulkan=disabled gpu_layers=0 backend=fallback-llama',
        ),
        'cpu',
      );

      expect(
        ExecutionHardwareController.backendFromRuntimeLog(
          '[GPU_DETECT] vulkan=enabled requested_gpu_layers=99',
        ),
        'vulkan',
      );

      expect(
        ExecutionHardwareController.backendFromRuntimeLog(
          '[GPU_DETECT] vulkan=disabled requested_gpu_layers=99 effective_gpu_layers=0',
        ),
        'cpu',
      );
    });

    test('backend cache updates when log ring is saturated', () {
      final log = RuntimeEventLog.instance;
      log.clear();
      final controller = ExecutionHardwareController();
      try {
        for (var i = 0; i < RuntimeEventLog.maxEntries; i++) {
          log.emit('[TEST] sequence=$i');
        }
        log.emit('[GPU_ASSIGN] backend=cuda');
        controller.refreshHardwareStatus();
        expect(controller.value.gpuBackend, 'cuda');
        expect(controller.value.gpuAccelerationActive, isTrue);
        expect(log.entries, hasLength(RuntimeEventLog.maxEntries));
        log.emit('[GPU_ASSIGN] backend=cpu');
        controller.refreshHardwareStatus();
        expect(controller.value.gpuBackend, 'cpu');
        expect(controller.value.gpuAccelerationActive, isFalse);
        expect(log.entries, hasLength(RuntimeEventLog.maxEntries));
      } finally {
        controller.dispose();
        log.clear();
      }
    });

    test('normalizes backend labels consistently', () {
      expect(ExecutionHardwareController.normalizeBackendName(null), 'unknown');
      expect(ExecutionHardwareController.normalizeBackendName(''), 'unknown');
      expect(ExecutionHardwareController.normalizeBackendName('vulkan'), 'vulkan');
      expect(ExecutionHardwareController.normalizeBackendName('fallback-llama'), 'cpu');
    });
  });
}
