import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;

import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/core/ai/entities/ai_model.dart';
import 'package:ai_orchestrator/core/ai/providers/local_ai_repository.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/assistant_resident_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_session_manager.dart';
import 'package:ai_orchestrator/core/tools/search/duckduckgo_lite_provider.dart';
import 'package:ai_orchestrator/core/tools/search/duckduckgo_provider.dart';
import 'package:ai_orchestrator/core/tools/search/expiring_search_cache.dart';
import 'package:ai_orchestrator/core/tools/search/fallback_search_provider.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';

/// Builds the lightweight inference service used by one Workshop role/model.
///
/// The Workshop keeps its own logical model selection while sharing the
/// application-level runtime providers and session manager. This prevents an
/// explicit Workshop model from silently falling back to the Assistant model.
abstract final class WorkshopInferenceServiceFactory {
  static InferenceService create({
    required String modelId,
    AppAiRole role = AppAiRole.workshopOrchestrator,
    GetIt? locator,
  }) {
    final normalizedModelId = modelId.trim();
    if (normalizedModelId.isEmpty) {
      throw ArgumentError.value(
        modelId,
        'modelId',
        'Workshop model id cannot be empty.',
      );
    }

    final sl = locator ?? GetIt.instance;
    final descriptor = WorkshopModelCatalogue.findById(normalizedModelId);
    final isCloudModel = descriptor?.source == AiModelSource.cloud;

    // Only Windows bootstrap registers this admitted shared resident. The
    // role facade preserves Cantiere's own raw prompt and output contract.
    // Cloud-bound roles and other platforms keep their historical provider.
    final localRuntime = !isCloudModel &&
            sl.isRegistered<AssistantResidentLocalRuntimeProvider>()
        ? WorkshopResidentLocalRuntimeProvider(
            resident: sl<AssistantResidentLocalRuntimeProvider>(),
            role: role.id,
            windowsBackendPreference: () =>
                sl.isRegistered<AiRuntimeSettingsService>()
                    ? sl<AiRuntimeSettingsService>().workshopWindowsBackend
                    : WorkshopWindowsBackendPreference.inherit,
          )
        : sl<LocalRuntimeProvider>();

    return InferenceService(
      loadSelectedModel: isCloudModel
          ? () async => null
          : () => resolveInstalledModel(
                modelId: normalizedModelId,
                repository: sl<LocalAiRepository>(),
              ),
      // Cantiere owns its runtime decision. The Assistant's persisted
      // Local/Cloud/Hybrid preference must never leak into Workshop inference.
      // Local assignments use only the admitted local llama.cpp route, while an
      // explicitly selected Cloud descriptor switches only that Workshop role
      // to the shared CloudRuntimeProvider.
      loadRuntimeMode: () async =>
          isCloudModel ? AiRuntimeMode.cloud : AiRuntimeMode.local,
      runtimeProvider: localRuntime,
      cloudRuntimeProvider: sl<CloudRuntimeProvider>(),
      sessionManager: sl<RuntimeSessionManager>(),
      webSearchTool: _resolveWorkshopWebSearchTool(sl),
    );
  }

  /// Creates the Workshop-owned public Web stack.
  ///
  /// Ranked DuckDuckGo Lite results are preferred because Cantiere research
  /// needs ordinary Web pages, not only Instant Answers. The historical
  /// DuckDuckGo JSON provider remains a fallback, and the short-lived cache
  /// avoids repeating identical lookups while preventing dynamic evidence from
  /// staying stale for the lifetime of the app.
  ///
  /// This is deliberately separate from the Assistant bootstrap: Assistant and
  /// Cantiere share proven provider infrastructure but keep independent routing
  /// and research policies.
  static WebSearchTool createWorkshopWebSearchTool({
    required http.Client client,
  }) {
    return WebSearchTool(
      searchProvider: FallbackSearchProvider(
        primary: DuckDuckGoLiteProvider(
          client: client,
          includeErrorDetailsInDiagnostics: false,
        ),
        fallback: DuckDuckGoProvider(
          client: client,
          timeout: const Duration(seconds: 4),
          enableDetailedDebugLogging: false,
          includeErrorDetailsInDiagnostics: false,
        ),
        includeErrorDetailsInDiagnostics: false,
      ),
      searchCache: ExpiringSearchCache(),
      includeErrorDetailsInDiagnostics: false,
    );
  }

  static WebSearchTool? _resolveWorkshopWebSearchTool(GetIt sl) {
    if (sl.isRegistered<http.Client>()) {
      return createWorkshopWebSearchTool(client: sl<http.Client>());
    }

    // Keep reduced test/service-locator configurations compatible. Production
    // registers an HTTP client, but a caller that only wires the historical
    // WebSearchTool can still use it rather than losing Web capability.
    if (sl.isRegistered<WebSearchTool>()) {
      return sl<WebSearchTool>();
    }

    return null;
  }

  /// Resolves the exact Workshop model from the shared installed-model store.
  ///
  /// Matching by both catalogue id and effective runtime id keeps imported or
  /// aliased models compatible without consulting the Assistant selection.
  static Future<AiModel?> resolveInstalledModel({
    required String modelId,
    required LocalAiRepository repository,
  }) async {
    final normalizedModelId = modelId.trim();
    if (normalizedModelId.isEmpty) {
      return null;
    }

    final result = await repository.getAvailableModels();

    return result.fold(
      (failure) {
        debugPrint(
          '[WORKSHOP_MODEL_RESOLVE] model=$normalizedModelId '
          'status=repository_error error=${failure.message}',
        );
        return null;
      },
      (models) {
        for (final model in models) {
          if (model.id == normalizedModelId ||
              model.effectiveRuntimeModelId == normalizedModelId) {
            debugPrint(
              '[WORKSHOP_MODEL_RESOLVE] model=$normalizedModelId '
              'status=found downloaded=${model.isDownloaded} '
              "path=${model.localPath ?? 'none'}",
            );
            return model;
          }
        }

        debugPrint(
          '[WORKSHOP_MODEL_RESOLVE] model=$normalizedModelId status=not_found',
        );
        return null;
      },
    );
  }
}
