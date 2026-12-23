import 'dart:io';

import 'boot_phase_timer.dart';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'package:ai_orchestrator/app/integrations/assistant_workshop_public_web_reader.dart';
import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/core/diagnostics/chatgpt_bridge/aivexus_bridge_controller.dart';
import 'package:ai_orchestrator/core/diagnostics/chatgpt_bridge/aivexus_test_bridge_server.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_self_test_service.dart';
import 'package:ai_orchestrator/core/diagnostics/diagnostics_telemetry_bridge.dart';
import 'package:ai_orchestrator/core/app_health/contracts/abstract_telemetry_service.dart';
import 'package:ai_orchestrator/core/orchestrator/orchestrator.dart';
import 'package:ai_orchestrator/core/config/storage/preferences_service.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_credential_store.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_routing_bootstrap.dart';
import 'package:ai_orchestrator/core/runtime/inference/custom_cloud_provider_store.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_diagnostics_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_status.dart';
import 'package:ai_orchestrator/core/system/update/platform_update_services.dart';
import 'package:ai_orchestrator/core/system/update/version_parser.dart';
import 'package:ai_orchestrator/features/local_ai/domain/repositories/local_ai_repository.dart';
import 'package:ai_orchestrator/injection_container.dart' as di;

/// Android already performs its selected local validation through the LOCAL
/// bootstrap barrier and the standard AppShell startup diagnostics. Its
/// separate model prefetch discarded the result but delayed the first ready
/// frame whenever model validation was expensive. Other platform startup
/// behavior is retained.
@visibleForTesting
Future<void> prefetchSelectedModelBeforeStartup({
  required bool isWeb,
  required TargetPlatform platform,
  required Future<void> Function() prefetch,
}) async {
  if (!isWeb && platform == TargetPlatform.android) return;
  await prefetch();
}

class RuntimeBootstrap {
  const RuntimeBootstrap();

  static Future<void>? _servicesInitialization;
  static AivexusBridgeController? _bridgeController;
  static String _bridgeAppVersion = _versionFallback;

  /// Only present in the explicit internal Windows QA build.
  static AivexusBridgeController? get bridgeController => _bridgeController;

  // Only explicit internal Windows builds can expose the loopback bridge.
  // No normal release or OTA activates it by default.
  static const bool localTestBridgeEnabled =
      bool.fromEnvironment('AIVEXUS_LOCAL_TEST_BRIDGE', defaultValue: false);

  /// Enabled at build time for authorized beta/stable protected HYBRID.
  /// Runtime consent and user-selected LOCAL/CLOUD/HYBRID remain independent.
  /// It is not a user-configurable runtime switch.
  static const bool experimentalConsentGateEnabled =
      bool.fromEnvironment('AIVEXUS_EXPERIMENTAL_HYBRID_CONSENT_QA',
          defaultValue: false);

  static const String _versionFallback = '1.0.12+12';
  static const VersionParser _versionParser = VersionParser();

  Future<void> initialize() async {
    debugPrint('[BOOT] init begin');
    RuntimeEventLog.instance.emit('[FORENSIC_DIAGNOSTICS_PIPELINE_VERIFIED]');

    _servicesInitialization ??= _initializeServices();
    try {
      await _timed('services_total', () => _servicesInitialization!);
    } catch (_) {
      // A one-time service bootstrap failure must be retryable. Clear only the
      // failed Future; successful service initialization is preserved so Retry
      // does not register GetIt services a second time after a warmup failure.
      _servicesInitialization = null;
      rethrow;
    }

    await _timed('warmup_total', _runWarmupChecks);
    await _startLocalTestBridge();
    debugPrint('[BOOT] init complete');
  }

  Future<void> _startLocalTestBridge() async {
    if (!localTestBridgeEnabled || !Platform.isWindows) return;
    // The server no longer requires manually setting an environment variable:
    // users choose Enable from Settings. A persisted opt-in may resume.
    try {
      final controller = _bridgeController ??= AivexusBridgeController(
        allowed: true,
        buildHost: (token) => AivexusTestBridgeServer(
          token: token,
          appVersion: _bridgeAppVersion,
          runtimeSelfTest: di.sl<RuntimeSelfTestService>(),
          runtimeDiagnostics: di.sl<LocalRuntimeDiagnosticsService>(),
          localModels: di.sl<LocalAiRepository>(),
        ),
      );
      await controller.restore();
      RuntimeEventLog.instance.emit(
        '[TEST_BRIDGE] available enabled=${controller.isEnabled}',
      );
    } catch (_) {
      // Failure to access secure storage or bind loopback must not stop AIVEXUS.
      RuntimeEventLog.instance.emit(
        '[TEST_BRIDGE] unavailable reason=configuration_or_start_failure',
      );
    }
  }

  Future<void> _initializeServices() async {
    final appVersion = await _timed('package_info', _resolveAppVersion);
    _bridgeAppVersion = appVersion;

    const openAiApiKey = String.fromEnvironment('OPENAI_API_KEY');
    const geminiApiKey = String.fromEnvironment('GEMINI_API_KEY');
    const claudeApiKey = String.fromEnvironment('CLAUDE_API_KEY');
    const grokApiKey = String.fromEnvironment('GROK_API_KEY');
    const copilotApiKey = String.fromEnvironment('COPILOT_API_KEY');
    const groqApiKey = String.fromEnvironment('GROQ_API_KEY');
    const nvidiaNimApiKey = String.fromEnvironment('NVIDIA_NIM_API_KEY');
    const mistralApiKey = String.fromEnvironment('MISTRAL_API_KEY');
    const openRouterApiKey = String.fromEnvironment('OPENROUTER_API_KEY');

    // Custom provider metadata must be available before credential loading so
    // their encrypted API-key records are discovered by the same secure store
    // as built-in providers. A failure here is deliberately non-critical:
    // Local AI and built-in Cloud providers must remain usable.
    await _timed('custom_providers', _initializeCustomCloudProviders);

    await _timed('cloud_credentials', () => _initializeCloudCredentials(
      <String, String>{
        'openAi': openAiApiKey,
        'gemini': geminiApiKey,
        'claude': claudeApiKey,
        'grok': grokApiKey,
        'copilot': copilotApiKey,
        'groq': groqApiKey,
        'nvidiaNim': nvidiaNimApiKey,
        'mistral': mistralApiKey,
        'openRouter': openRouterApiKey,
      },
    ));

    await _timed('dependencies', () => di.initDependencies(
      openAiApiKey: openAiApiKey,
      geminiApiKey: geminiApiKey,
      claudeApiKey: claudeApiKey,
      grokApiKey: grokApiKey,
      copilotApiKey: copilotApiKey,
      appVersion: appVersion,
    ));
    await _timed('updater_setup', () => configurePlatformUpdateServices(
      di.sl,
      currentVersion: appVersion,
    ));

    di.sl<AbstractTelemetryService>().logEvent(
      'app_bootstrap_ready',
      parameters: <String, Object>{
        'app_version': appVersion,
      },
    );

    // Diagnostics remains the local/offline source of truth. From this point
    // onward only privacy-filtered health signals are mirrored to telemetry.
    DiagnosticsTelemetryBridge.instance.start(
      telemetry: di.sl<AbstractTelemetryService>(),
    );

    await _timed('routing', () => CloudRoutingBootstrap.configure(
      di.sl,
      enableConsentGatedAssistantCloud: experimentalConsentGateEnabled,
      // Reuse Cantiere's DNS-pinned HTTP transport for approved Assistant
      // web retrieval only. Never send model prompts or personal memory to
      // the destination or bind it to a global URL interceptor.
      publicWebReader: const AssistantWorkshopPublicWebReader(),
    ));
  }

  Future<void> _initializeCustomCloudProviders() async {
    try {
      await CustomCloudProviderStore.instance.initialize();
      debugPrint(
        '[CLOUD_CUSTOM_PROVIDERS] metadata store ready; '
        'profiles=${CustomCloudProviderStore.instance.profiles.length}',
      );
    } catch (error) {
      debugPrint(
        '[CLOUD_CUSTOM_PROVIDERS] metadata unavailable; '
        'continuing without custom providers: $error',
      );
    }
  }

  Future<void> _initializeCloudCredentials(
    Map<String, String> environmentFallbacks,
  ) async {
    try {
      await CloudCredentialStore.instance.initialize(
        environmentFallbacks: environmentFallbacks,
      );
      final configured = CloudCredentialStore.instance.snapshots
          .where((snapshot) => snapshot.configured)
          .length;
      debugPrint(
        '[CLOUD_CREDENTIALS] secure credential store ready; '
        'configuredProviders=$configured',
      );
    } catch (error) {
      // Cloud credential storage must never make Local mode unavailable.
      // Datasources still receive build-time values through DI as a dev/CI
      // fallback, without persisting those values or printing any secret.
      debugPrint(
        '[CLOUD_CREDENTIALS] secure storage unavailable; using '
        'non-persistent environment fallback when configured: $error',
      );
    }
  }

  Future<String> _resolveAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final rawVersion = info.version.isNotEmpty ? info.version : _versionFallback;
      final rawPackageVersion = rawVersion.contains('+')
          ? rawVersion
          : (info.buildNumber.isNotEmpty ? '$rawVersion+${info.buildNumber}' : rawVersion);
      final normalizedVersion =
          _versionParser.normalize(rawPackageVersion) ?? rawPackageVersion;
      debugPrint('[OTA] PackageInfo version resolved: $normalizedVersion');
      debugPrint('[OTA] PackageInfo raw: version=${info.version} buildNumber=${info.buildNumber}');
      return normalizedVersion;
    } catch (error) {
      const version = String.fromEnvironment(
        'APP_VERSION',
        defaultValue: _versionFallback,
      );
      final fallbackVersion = version.contains('+') ? version : '$version+0';
      final normalizedVersion =
          _versionParser.normalize(fallbackVersion) ?? fallbackVersion;
      debugPrint('[OTA] PackageInfo failed ($error), using fallback: $normalizedVersion');
      return normalizedVersion;
    }
  }

  Future<void> _runWarmupChecks() async {
    debugPrint('[WARMUP] startup checks begin');
    await Future.wait<void>([
      _critical('database', () async {
        final _ = await di.sl<DatabaseHelper>().database;
      }),
      _critical(
        'runtime_mode',
        () async {
          await di.sl<AiRuntimeSettingsService>().loadRuntimeMode();
        },
      ),
      _critical(
        'model_checks',
        () => prefetchSelectedModelBeforeStartup(
          isWeb: kIsWeb,
          platform: defaultTargetPlatform,
          prefetch: () async {
            await di.sl<LocalAiRepository>().getSelectedModel();
          },
        ),
      ),
    ]);

    // Optional preload checks should never crash startup.
    // Intentionally resolve singleton once to force lazy service construction.
    di.sl<PreferencesService>();
    await _guarded('orchestrator_boot', () async {
      // A failed Hannibal warmup must not make explicit Cloud chat unavailable.
      di.sl<Orchestrator>();
    });

    // Loud diagnostic: if the user selected local mode but the runtime is not
    // ready, emit a prominent log so CI logs and device logs make the gap
    // immediately visible.  This is a best-effort check and must never throw.
    await _guarded('local_runtime_startup_check', () async {
      final runtimeMode = await di.sl<AiRuntimeSettingsService>().loadRuntimeMode();
      if (runtimeMode != AiRuntimeMode.local) return;
      debugPrint('[STARTUP_WARN] AI mode=local — validating local runtime before first use…');
      final diagnostics = di.sl<LocalRuntimeDiagnosticsService>();
      // AppShell already calls validateOnStartup. On Android count the
      // awaited Local-mode check as that same startup validation, rather than
      // starting a second check when the shell mounts. Keep the readiness
      // barrier; an unawaited refresh could race the first inference.
      await _timed(
        'local_runtime_diagnostics',
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android
            ? diagnostics.validateForBootstrap
            : diagnostics.refresh,
      );
      final state = diagnostics.monitor.state;
      if (state.status == LocalRuntimeStatus.ffiMissing ||
          state.status == LocalRuntimeStatus.modelMissing ||
          state.status == LocalRuntimeStatus.failed ||
          state.status == LocalRuntimeStatus.runtimeUnavailable) {
        debugPrint(
          '[STARTUP_ERROR] LOCAL MODE SELECTED BUT RUNTIME NOT READY — '
          'status=${state.status.name} message="${state.message ?? "none"}"',
        );
      } else {
        debugPrint(
          '[STARTUP_OK] local runtime status=${state.status.name}',
        );
      }
    });
    debugPrint('[WARMUP] startup checks complete');
  }

  Future<void> _guarded(String label, Future<void> Function() task) async {
    try {
      await task();
    } catch (error, stackTrace) {
      debugPrint('[BOOTSTRAP] Warmup check failed ($label): $error');
      debugPrint('$stackTrace');
    }
  }

  Future<T> _timed<T>(String phase, Future<T> Function() task) =>
      timeBootPhase(phase, task, emit: RuntimeEventLog.instance.emit);

  Future<void> _critical(String label, Future<void> Function() task) async {
    try {
      await _timed(label, task);
    } catch (error) {
      throw StateError('Critical startup check failed ($label): $error');
    }
  }
}
