import 'dart:async';

import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/ai/providers/local_ai_repository.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_diagnostics_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:dartz/dartz.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockLocalRuntimeProvider extends Mock implements LocalRuntimeProvider {}

class MockLocalAiRepository extends Mock implements LocalAiRepository {}

void main() {
  late MockLocalRuntimeProvider runtimeProvider;
  late MockLocalAiRepository localAiRepository;

  const selectedModel = AiModel(
    id: 'llama_1b',
    displayName: 'Llama 3.2 1B',
    fileName: 'model.gguf',
    downloadUrl: 'https://example.com/model.gguf',
    version: '1.0.0',
    sizeBytes: 42,
    description: 'test',
    isDownloaded: true,
    localPath: '/tmp/model.gguf',
    validationStatus: ModelValidationStatus.validatedOk,
  );

  setUp(() {
    runtimeProvider = MockLocalRuntimeProvider();
    localAiRepository = MockLocalAiRepository();
  });

  group('LocalRuntimeDiagnosticsService.refresh', () {
    test('skips diagnostics refresh while inference is active', () async {
      when(() => runtimeProvider.lifecycleRuntimeStateName)
          .thenReturn(LocalRuntimeStatus.inferencing.name);

      final service = LocalRuntimeDiagnosticsService(
        runtimeProvider: runtimeProvider,
        localAiRepository: localAiRepository,
      );

      await service.refresh();

      expect(service.monitor.state.status, LocalRuntimeStatus.uninitialized);
      verifyNever(() => localAiRepository.getSelectedModel());
      verifyNever(
        () => runtimeProvider.validateRuntime(selectedModel: selectedModel),
      );
    });

    test('skips diagnostics refresh while runtime is streaming', () async {
      when(() => runtimeProvider.lifecycleRuntimeStateName)
          .thenReturn(LocalRuntimeStatus.streaming.name);

      final service = LocalRuntimeDiagnosticsService(
        runtimeProvider: runtimeProvider,
        localAiRepository: localAiRepository,
      );

      await service.refresh();

      expect(service.monitor.state.status, LocalRuntimeStatus.uninitialized);
      verifyNever(() => localAiRepository.getSelectedModel());
      verifyNever(
        () => runtimeProvider.validateRuntime(selectedModel: selectedModel),
      );
    });

    test('bootstrap then AppShell share one startup validation', () async {
      final validationCompleter = Completer<LocalRuntimeState>();
      when(() => runtimeProvider.lifecycleRuntimeStateName)
          .thenReturn(LocalRuntimeStatus.ready.name);
      when(() => localAiRepository.getSelectedModel())
          .thenAnswer((_) async => const Right<Failure, AiModel?>(selectedModel));
      when(() => runtimeProvider.validateRuntime(selectedModel: selectedModel))
          .thenAnswer((_) => validationCompleter.future);
      final service = LocalRuntimeDiagnosticsService(
        runtimeProvider: runtimeProvider,
        localAiRepository: localAiRepository,
      );
      var bootstrapComplete = false;
      final startup = service.validateForBootstrap().then((_) {
        bootstrapComplete = true;
      });
      await Future<void>.delayed(Duration.zero);
      expect(bootstrapComplete, isFalse);
      validationCompleter.complete(const LocalRuntimeState(
        status: LocalRuntimeStatus.ready,
        message: 'ready',
      ));
      await startup;
      expect(service.startupValidationMessage, 'ready');
      await service.validateOnStartup();
      expect(service.monitor.state.status, LocalRuntimeStatus.ready);
      verify(() => runtimeProvider.validateRuntime(selectedModel: selectedModel))
          .called(1);
    });

    test('failed bootstrap does not suppress the shell retry', () async {
      when(() => runtimeProvider.lifecycleRuntimeStateName)
          .thenReturn(LocalRuntimeStatus.ready.name);
      when(() => localAiRepository.getSelectedModel())
          .thenAnswer((_) async => const Right<Failure, AiModel?>(selectedModel));
      when(() => runtimeProvider.validateRuntime(selectedModel: selectedModel))
          .thenAnswer((_) async => const LocalRuntimeState(
            status: LocalRuntimeStatus.runtimeUnavailable,
            message: 'not verified',
          ));
      final service = LocalRuntimeDiagnosticsService(
        runtimeProvider: runtimeProvider,
        localAiRepository: localAiRepository,
      );
      await service.validateForBootstrap();
      expect(service.startupValidationMessage, isNull);
      await service.validateOnStartup();
      expect(service.startupValidationMessage, 'not verified');
    });

    test('does not run concurrent refresh validations', () async {
      final validationCompleter = Completer<LocalRuntimeState>();
      when(() => runtimeProvider.lifecycleRuntimeStateName)
          .thenReturn(LocalRuntimeStatus.ready.name);
      when(() => localAiRepository.getSelectedModel())
          .thenAnswer((_) async => const Right<Failure, AiModel?>(selectedModel));
      when(() => runtimeProvider.validateRuntime(selectedModel: selectedModel))
          .thenAnswer((_) => validationCompleter.future);

      final service = LocalRuntimeDiagnosticsService(
        runtimeProvider: runtimeProvider,
        localAiRepository: localAiRepository,
      );

      final firstRefresh = service.refresh();
      await Future<void>.delayed(Duration.zero);
      final secondRefresh = service.refresh();

      verify(() => runtimeProvider.validateRuntime(selectedModel: selectedModel))
          .called(1);

      validationCompleter.complete(const LocalRuntimeState(
        status: LocalRuntimeStatus.runtimeUnavailable,
        message: 'not verified',
      ));

      await firstRefresh;
      expect(service.monitor.state.status, LocalRuntimeStatus.runtimeUnavailable);
      await secondRefresh;

      expect(service.monitor.state.status, LocalRuntimeStatus.runtimeUnavailable);
    });
  });
}
