import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/config/storage/config_repository.dart';
import 'package:ai_orchestrator/core/config/storage/preferences_service.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_task_class.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/memory_window_config.dart';

void main() {
  Future<AiRuntimeSettingsService> createService(
      [Map<String, Object> values = const <String, Object>{}]) async {
    SharedPreferences.setMockInitialValues(values);
    final preferences = await SharedPreferences.getInstance();
    return AiRuntimeSettingsService(
      configRepository: ConfigRepository(PreferencesService(preferences)),
    );
  }

  group('AiRuntimeSettingsService', () {
    test('maps legacy AI mode values to runtime modes', () async {
      final localService =
          await createService(<String, Object>{AppConstants.prefAiMode: 'fast'});
      final cloudService =
          await createService(<String, Object>{AppConstants.prefAiMode: 'deep'});
      final hybridService = await createService(
          <String, Object>{AppConstants.prefAiMode: 'balanced'});

      expect(localService.runtimeMode, AiRuntimeMode.local);
      expect(cloudService.runtimeMode, AiRuntimeMode.cloud);
      expect(hybridService.runtimeMode, AiRuntimeMode.hybrid);
    });

    test('automatic public Web permission is opt-in, persistent and revocable',
        () async {
      final service = await createService();
      expect(service.automaticPublicWeb, isFalse);
      await service.setAutomaticPublicWeb(true);
      final preferences = await SharedPreferences.getInstance();
      final reopened = AiRuntimeSettingsService(
        configRepository: ConfigRepository(PreferencesService(preferences)),
      );
      expect(reopened.automaticPublicWeb, isTrue);
      await reopened.setAutomaticPublicWeb(false);
      expect(service.automaticPublicWeb, isFalse);
    });

    test('Workshop Windows backend is explicit, persistent and independent', () async {
      final service = await createService({
        'assistant.windows.cpu_only': true,
      });
      expect(service.workshopWindowsBackend, WorkshopWindowsBackendPreference.inherit);
      expect(service.windowsAssistantCpuOnly, isTrue);
      await service.setWorkshopWindowsBackend(WorkshopWindowsBackendPreference.allowGpu);
      final preferences = await SharedPreferences.getInstance();
      final reopened = AiRuntimeSettingsService(
        configRepository: ConfigRepository(PreferencesService(preferences)),
      );
      expect(reopened.workshopWindowsBackend, WorkshopWindowsBackendPreference.allowGpu);
      expect(reopened.workshopWindowsBackend.cpuOnlyOverride, isFalse);
      expect(reopened.windowsAssistantCpuOnly, isTrue);
      await reopened.setWorkshopWindowsBackend(WorkshopWindowsBackendPreference.cpuOnly);
      expect(service.workshopWindowsBackend.cpuOnlyOverride, isTrue);
      await reopened.setWorkshopWindowsBackend(WorkshopWindowsBackendPreference.inherit);
      expect(service.workshopWindowsBackend.cpuOnlyOverride, isNull);
      expect(service.windowsAssistantCpuOnly, isTrue);
      final malformed = await createService({'workshop.windows.backend.v1': 'unexpected'});
      expect(malformed.workshopWindowsBackend, WorkshopWindowsBackendPreference.inherit);
      final wrongType = await createService({'workshop.windows.backend.v1': true});
      expect(wrongType.workshopWindowsBackend, WorkshopWindowsBackendPreference.inherit);
    });

    test('persists runtime mode and provider using normalized values', () async {
      final service = await createService();

      await service.setRuntimeMode(AiRuntimeMode.cloud);
      await service.setActiveProvider('gemini');

      expect(service.runtimeMode, AiRuntimeMode.cloud);
      expect(service.activeProvider, 'gemini');
    });

    test('LOCAL defaults to manual and persists automatic independently of Cloud',
        () async {
      final service = await createService();
      expect(service.localModelSelectionMode, LocalModelSelectionMode.manual);

      await service.setLocalModelSelectionMode(LocalModelSelectionMode.automatic);
      expect(service.localModelSelectionMode, LocalModelSelectionMode.automatic);
      expect(await service.loadLocalModelSelectionMode(),
          LocalModelSelectionMode.automatic);

      await service.setLocalModelSelectionMode(LocalModelSelectionMode.manual);
      expect(service.localModelSelectionMode, LocalModelSelectionMode.manual);
    });

    test('persists manual Cloud provider and clears back to automatic',
        () async {
      final service = await createService();

      expect(service.manualCloudProvider, isNull);
      expect(service.isCloudProviderAutomatic, isTrue);

      await service.setManualCloudProvider('claude');
      expect(service.manualCloudProvider, 'claude');
      expect(service.isCloudProviderAutomatic, isFalse);

      await service.setManualCloudProvider(null);
      expect(service.manualCloudProvider, isNull);
      expect(service.isCloudProviderAutomatic, isTrue);
    });

    test('AUTO participation is enabled by default and persists per provider',
        () async {
      final service = await createService();

      expect(service.cloudProviderParticipatesInAuto('gemini'), isTrue);
      expect(service.automaticCloudUseAllowed('gemini'), isTrue);

      await service.setCloudProviderParticipatesInAuto('gemini', false);

      expect(service.cloudProviderParticipatesInAuto('gemini'), isFalse);
      expect(service.automaticCloudUseAllowed('gemini'), isFalse);

      await service.setCloudProviderParticipatesInAuto('gemini', true);

      expect(service.cloudProviderParticipatesInAuto('gemini'), isTrue);
      expect(service.automaticCloudUseAllowed('gemini'), isTrue);
    });

    test('AUTO participation rejects unsupported provider IDs', () async {
      final service = await createService();

      expect(service.cloudProviderParticipatesInAuto('unsupported'), isFalse);
      await expectLater(
        service.setCloudProviderParticipatesInAuto('unsupported', false),
        throwsArgumentError,
      );
    });

    test('manual Cloud provider rejects unsupported provider IDs', () async {
      final service = await createService();

      await expectLater(
        service.setManualCloudProvider('unsupported'),
        throwsArgumentError,
      );
      expect(service.manualCloudProvider, isNull);
    });

    test('falls back to OpenAI for unsupported providers', () async {
      final service = await createService(
        <String, Object>{AppConstants.prefActiveProvider: 'unsupported'},
      );

      expect(service.activeProvider, 'openAi');
      expect(service.normalizeProvider(null), 'openAi');
    });

    test('uses catalog model by default and persists provider override', () async {
      final service = await createService();

      expect(service.cloudModelFor('openAi'), 'gpt-5.6-terra');
      await service.setCloudModel('openAi', 'custom-openai-model');
      expect(service.cloudModelFor('openAi'), 'custom-openai-model');

      await service.setCloudModel('openAi', '');
      expect(service.cloudModelFor('openAi'), 'gpt-5.6-terra');
    });

    test('complex-task spending is the spend-safe default', () async {
      final service = await createService();

      expect(service.cloudSpendingMode, CloudSpendingMode.complexTasksOnly);
      expect(service.automaticCloudSpendingAllowed, isFalse);

      // General/legacy routing remains free-only.
      expect(service.automaticCloudUseAllowed('gemini'), isTrue);
      expect(service.automaticCloudUseAllowed('claude'), isFalse);
      expect(service.automaticCloudUseAllowed('openAi'), isFalse);
      expect(service.automaticCloudUseAllowed('copilot'), isFalse);

      // Paid Cloud is authorized only when the task itself justifies it.
      expect(
        service.automaticCloudUseAllowedForTask(
          'claude',
          CloudTaskClass.coding,
        ),
        isTrue,
      );
      expect(
        service.automaticCloudUseAllowedForTask(
          'openAi',
          CloudTaskClass.reasoning,
        ),
        isTrue,
      );
      expect(
        service.automaticCloudUseAllowedForTask(
          'claude',
          CloudTaskClass.general,
        ),
        isFalse,
      );
      expect(
        service.automaticCloudUseAllowedForTask(
          'copilot',
          CloudTaskClass.coding,
        ),
        isFalse,
      );
    });

    test('explicit spend-safe modes keep paid automatic use blocked', () async {
      final service = await createService();

      for (final mode in <CloudSpendingMode>[
        CloudSpendingMode.freeOnly,
        CloudSpendingMode.prepaidOnly,
        CloudSpendingMode.budgetLimit,
        CloudSpendingMode.confirmBeforeSpending,
      ]) {
        await service.setCloudSpendingMode(mode);
        expect(service.automaticCloudUseAllowed('gemini'), isTrue);
        expect(
          service.automaticCloudUseAllowedForTask(
            'claude',
            CloudTaskClass.coding,
          ),
          isFalse,
        );
      }
    });

    test('unrestricted still requires AUTO opt-in for unknown access', () async {
      final service = await createService();

      await service.setCloudSpendingMode(CloudSpendingMode.unrestricted);

      expect(service.automaticCloudSpendingAllowed, isTrue);
      expect(service.automaticCloudUseAllowed('gemini'), isTrue);
      expect(service.automaticCloudUseAllowed('claude'), isTrue);
      expect(service.automaticCloudUseAllowed('openAi'), isTrue);

      // Unknown/account-dependent routes fail closed until explicitly opted in;
      // unrestricted spending must not silently enable their AUTO participation.
      expect(service.automaticCloudUseAllowed('copilot'), isFalse);
      await service.setCloudProviderParticipatesInAuto('copilot', true);
      expect(service.automaticCloudUseAllowed('copilot'), isTrue);
      expect(
        service.automaticCloudUseAllowedForTask(
          'copilot',
          CloudTaskClass.general,
        ),
        isTrue,
      );
    });

    test('persists complex-task spending mode', () async {
      final service = await createService();

      await service.setCloudSpendingMode(CloudSpendingMode.complexTasksOnly);
      expect(service.cloudSpendingMode, CloudSpendingMode.complexTasksOnly);
    });

    test('persists and clears Cloud budget limit', () async {
      final service = await createService();

      await service.setCloudSpendingMode(CloudSpendingMode.budgetLimit);
      await service.setCloudBudgetLimit(12.5);
      expect(service.cloudSpendingMode, CloudSpendingMode.budgetLimit);
      expect(service.cloudBudgetLimit, 12.5);

      await service.setCloudBudgetLimit(null);
      expect(service.cloudBudgetLimit, isNull);
    });

    test('persists memory window presets and custom values', () async {
      final service = await createService();

      await service.setMemoryWindowProfile(MemoryWindowProfile.custom);
      await service.setMemoryWindowCustomSettings(
        tokenBudget: 5120,
        lineBudget: 60,
      );

      expect(service.memoryWindowProfile, MemoryWindowProfile.custom);
      expect(service.customMemoryTokenBudget, 5120);
      expect(service.customMemoryLineBudget, 60);
      expect(service.memoryWindowConfig.maxTotalSize, 5120);
      expect(service.memoryWindowConfig.maxContextLines, 60);
    });

    test('resolves automatic config from the selected model', () async {
      final service = await createService(
        <String, Object>{
          AppConstants.prefMemoryWindowProfile: 'automatic',
          AppConstants.prefSelectedModel: 'llama_1b',
        },
      );

      final config = service.resolveMemoryWindowConfig(isWeb: false);

      expect(config.profile, MemoryWindowProfile.automatic);
      expect(config.activeProfile, MemoryWindowProfile.compact);
      expect(config.maxTotalSize, 3072);
      expect(config.maxContextLines, 24);
    });
  });
}
