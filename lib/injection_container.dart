import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_orchestrator/core/ai/model_manager.dart';
import 'package:ai_orchestrator/core/config/storage/config_repository.dart';
import 'package:ai_orchestrator/core/config/storage/preferences_service.dart';
import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/core/memory/context_window_manager.dart';
import 'package:ai_orchestrator/core/memory/assistant_durable_memory_capture_service.dart';
import 'package:ai_orchestrator/core/memory/assistant_natural_memory_consent_service.dart';
import 'package:ai_orchestrator/core/memory/assistant_relational_memory_consent_service.dart';
import 'package:ai_orchestrator/core/memory/assistant_durable_memory_service.dart';
import 'package:ai_orchestrator/core/memory/assistant_durable_memory_store.dart';
import 'package:ai_orchestrator/core/memory/fabric/memory_fabric_record.dart';
import 'package:ai_orchestrator/core/memory/fabric/memory_fabric.dart';
import 'package:ai_orchestrator/core/memory/fabric/local_crdt_memory_fabric_provider.dart';
import 'package:ai_orchestrator/core/orchestrator/execution_engine.dart';
import 'package:ai_orchestrator/core/orchestrator/intent_analyzer.dart';
import 'package:ai_orchestrator/core/orchestrator/orchestrator.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/orchestrator_state_engine.dart';
import 'package:ai_orchestrator/core/planner/planner_service.dart';
import 'package:ai_orchestrator/core/plugins/plugin_registry.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/runtime/chat_ui_preferences_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/cloud_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_diagnostics_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/local_runtime_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_self_test_service.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_session_manager.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_state_machine.dart';
import 'package:ai_orchestrator/core/runtime/language_service.dart';
import 'package:ai_orchestrator/core/runtime/llm_role_assignment_service.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/core/tools/search/duckduckgo_provider.dart';
import 'package:ai_orchestrator/core/tools/search/search_cache.dart';
import 'package:ai_orchestrator/core/tools/search/expiring_search_cache.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';
import 'package:ai_orchestrator/core/voice/isolated_kokoro_voice_engine.dart';
import 'package:ai_orchestrator/core/voice/sherpa_onnx_voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_engine.dart';
import 'package:ai_orchestrator/core/voice/voice_input_service.dart';
import 'package:ai_orchestrator/core/voice/stt_language_prompt.dart';
import 'package:ai_orchestrator/core/voice/voice_loop_manager.dart';
import 'package:ai_orchestrator/core/voice/live_local_runtime_provider.dart';
import 'package:ai_orchestrator/core/voice/voice_model_downloader.dart';
import 'package:ai_orchestrator/core/voice/voice_output_service.dart';
import 'package:ai_orchestrator/core/voice/voice_text_normalizer.dart';
import 'package:ai_orchestrator/core/services/cache_manager.dart';
import 'package:ai_orchestrator/core/sync/network/local_sync_client.dart';
import 'package:ai_orchestrator/core/sync/network/local_sync_server.dart';
import 'package:ai_orchestrator/core/sync/network/sync_discovery_service.dart';
import 'package:ai_orchestrator/core/sync/sync_manager.dart';
import 'package:ai_orchestrator/core/sync/sync_node_identity.dart';
import 'package:ai_orchestrator/core/system/update/update_checker.dart';
import 'package:ai_orchestrator/core/system/update/update_manager.dart';
import 'package:ai_orchestrator/core/system/update/version_comparator.dart';
import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/copilot_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/claude_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/gemini_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/grok_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/datasources/openai_datasource.dart';
import 'package:ai_orchestrator/features/cloud_ai/data/repositories/ai_repository_impl.dart';
import 'package:ai_orchestrator/features/cloud_ai/domain/repositories/ai_repository.dart';
import 'package:ai_orchestrator/features/cloud_ai/domain/usecases/send_ai_query.dart';
import 'package:ai_orchestrator/features/chat/data/datasources/chat_local_datasource.dart';
import 'package:ai_orchestrator/features/chat/data/repositories/chat_repository_impl.dart';
import 'package:ai_orchestrator/features/chat/domain/repositories/chat_repository.dart';
import 'package:ai_orchestrator/features/chat_memory/conversation_memory_service.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/memory_window_config.dart';
import 'package:ai_orchestrator/features/chat_memory/memory_window_manager.dart';
import 'package:ai_orchestrator/features/chat_memory/rolling_context_builder.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/token_estimator.dart';
import 'package:ai_orchestrator/features/coding_assistant/coding_assistant_agent_impl.dart';
import 'package:ai_orchestrator/features/coding_assistant/sequential_planning_strategy.dart';
import 'package:ai_orchestrator/features/document_intelligence/data/services/local_document_index_service.dart';
import 'package:ai_orchestrator/features/document_intelligence/offline_document_intelligence_plugin.dart';
import 'package:ai_orchestrator/features/local_ai/data/repositories/local_ai_repository_impl.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/bundled_model_registry_service.dart';
import 'package:ai_orchestrator/features/local_ai/data/services/model_download_service.dart';
import 'package:ai_orchestrator/features/local_ai/domain/repositories/local_ai_repository.dart';
import 'package:ai_orchestrator/features/local_ai/domain/usecases/local_ai_usecases.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_bloc.dart';
import 'package:ai_orchestrator/features/settings/model_management/model_management_service.dart';
import 'package:ai_orchestrator/features/settings/data/services/assistant_data_reset_service.dart';
import 'package:ai_orchestrator/features/multimodal/data/services/image_service.dart';
import 'package:ai_orchestrator/features/multimodal/data/services/screen_vision_service.dart';
import 'package:ai_orchestrator/features/multimodal/data/services/file_attachment_service.dart';
import 'package:ai_orchestrator/features/onboarding/data/datasources/model_registry_datasource.dart';
import 'package:ai_orchestrator/features/onboarding/presentation/bloc/onboarding_bloc.dart';
import 'package:ai_orchestrator/features/projects/data/datasources/project_memory_local_datasource.dart';
import 'package:ai_orchestrator/features/projects/data/repositories/project_memory_repository_impl.dart';
import 'package:ai_orchestrator/features/projects/domain/repositories/project_memory_repository.dart';
import 'package:ai_orchestrator/features/projects/domain/usecases/delete_all_project_memories.dart';
import 'package:ai_orchestrator/features/projects/domain/usecases/delete_project_memory.dart';
import 'package:ai_orchestrator/features/projects/domain/usecases/get_latest_project_memory.dart';
import 'package:ai_orchestrator/features/projects/domain/usecases/get_project_memories.dart';
import 'package:ai_orchestrator/features/projects/domain/usecases/save_project_memory.dart';
import 'package:ai_orchestrator/features/projects/domain/usecases/update_project_memory.dart';
import 'package:ai_orchestrator/features/projects/presentation/bloc/project_memory_bloc.dart';
import 'package:ai_orchestrator/features/project_memory/workspace_project_memory_service.dart';
import 'package:ai_orchestrator/features/code_context/code_chunker.dart';
import 'package:ai_orchestrator/features/code_context/context_retrieval_service.dart';
import 'package:ai_orchestrator/features/semantic_index/project_indexer.dart';
import 'package:ai_orchestrator/features/semantic_index/semantic_workspace_index.dart';
import 'package:ai_orchestrator/features/semantic_index/workspace_embedding_service.dart';
import 'package:ai_orchestrator/features/workspace/agent_task_router.dart';
import 'package:ai_orchestrator/features/workspace/file_tree_service.dart';
import 'package:ai_orchestrator/features/workspace/workspace_manager.dart';
import 'package:ai_orchestrator/native/platform/android_intent_handler.dart';
import 'package:ai_orchestrator/native/platform/bixby_handler.dart';
import 'package:ai_orchestrator/native/runtime/execution_engine_factory.dart';
import 'package:ai_orchestrator/native/runtime/local_runtime_provider_factory.dart';
import 'package:ai_orchestrator/core/app_legal/services/legal_storage_service.dart';
import 'package:ai_orchestrator/core/app_legal/services/eula_service.dart';
import 'package:ai_orchestrator/core/app_health/contracts/abstract_telemetry_service.dart';
import 'package:ai_orchestrator/core/app_health/contracts/abstract_feature_flags_service.dart';
import 'package:ai_orchestrator/core/app_health/contracts/abstract_remote_config_service.dart';
import 'package:ai_orchestrator/core/app_health/services/posthog_telemetry_service.dart';
import 'package:ai_orchestrator/core/app_health/services/default_feature_flags_service.dart';
import 'package:ai_orchestrator/core/app_health/services/noop_remote_config_service.dart';

final sl = GetIt.instance;

Future<void> initDependencies({
  String openAiApiKey = '',
  String geminiApiKey = '',
  String claudeApiKey = '',
  String grokApiKey = '',
  String copilotApiKey = '',
  String appVersion = '1.0.0',
}) async {
  // ── External ──────────────────────────────────────────────────────────────
  final sharedPreferences = await SharedPreferences.getInstance();
  final nodeId = await resolveSyncNodeId(
    read: () => sharedPreferences.getString('sync_node_id'),
    persist: (id) => sharedPreferences.setString('sync_node_id', id),
    reload: sharedPreferences.reload,
    generate: generateSyncNodeId,
  );
  sl.registerLazySingleton<http.Client>(() => http.Client());
  sl.registerSingleton<SharedPreferences>(sharedPreferences);
  sl.registerLazySingleton<PreferencesService>(
    () => PreferencesService(sl<SharedPreferences>()),
  );
  sl.registerLazySingleton<ConfigRepository>(
    () => ConfigRepository(sl<PreferencesService>()),
  );
  sl.registerLazySingleton<AiRuntimeSettingsService>(
    () => AiRuntimeSettingsService(configRepository: sl<ConfigRepository>()),
  );
  sl.registerLazySingleton<ChatUiPreferencesService>(
    () => ChatUiPreferencesService(configRepository: sl<ConfigRepository>()),
  );
  sl.registerLazySingleton<LlmRoleAssignmentService>(
    () => LlmRoleAssignmentService(configRepository: sl<ConfigRepository>()),
  );
  final languageService = LanguageService(configRepository: sl<ConfigRepository>());
  await languageService.loadSavedLanguage();
  sl.registerSingleton<LanguageService>(languageService);

  // ── App Health / Observability Foundation ────────────────────────────────
  // PostHog's project token is a public client token. The compile-time flag
  // allows fully disabling remote telemetry without changing app code.
  // PostHog project tokens are public client identifiers intended to ship
  // inside client applications. This default binds release builds to the
  // AI-Orchestrator EU project while still allowing build-time override.
  const postHogProjectToken = String.fromEnvironment(
    'POSTHOG_PROJECT_TOKEN',
    defaultValue: 'phc_wzjHnUpiN3mfyQspHndqJ2nzdcp6Fa6Teseu9aLw5PW8',
  );
  const postHogTelemetryEnabled = bool.fromEnvironment(
    'POSTHOG_TELEMETRY_ENABLED',
    defaultValue: true,
  );
  final telemetryService = await PostHogTelemetryService.create(
    projectToken: postHogProjectToken,
    enabled: postHogTelemetryEnabled,
    // Native telemetry setup is optional and must not gate Android startup.
    waitForSetup: kIsWeb || defaultTargetPlatform != TargetPlatform.android,
  );
  sl.registerSingleton<AbstractTelemetryService>(telemetryService);
  sl.registerLazySingleton<AbstractFeatureFlagsService>(() => const DefaultFeatureFlagsService());
  sl.registerLazySingleton<AbstractRemoteConfigService>(() => const NoopRemoteConfigService());

  // ── AppLegalCore ──────────────────────────────────────────────────────────
  sl.registerLazySingleton<LegalStorageService>(() => LegalStorageService(sl<PreferencesService>()));
  sl.registerLazySingleton<EulaService>(() => EulaService(storageService: sl<LegalStorageService>()));

  // ── Core ──────────────────────────────────────────────────────────────────
  sl.registerSingleton<DatabaseHelper>(DatabaseHelper.instance);
  sl.registerLazySingleton<AssistantDurableMemoryStore>(
    () => AssistantDurableMemoryStore(
      persistence: SqliteAssistantDurableMemoryPersistence(
        databaseHelper: sl<DatabaseHelper>(),
      ),
    ),
  );
  sl.registerLazySingleton<AssistantDurableMemoryService>(
    () => AssistantDurableMemoryService(
      store: sl<AssistantDurableMemoryStore>(),
    ),
  );
  sl.registerLazySingleton<AssistantDurableMemoryCaptureService>(
    () => AssistantDurableMemoryCaptureService(
      memoryService: sl<AssistantDurableMemoryService>(),
    ),
  );
  sl.registerLazySingleton<AssistantNaturalMemoryConsentService>(
    () => AssistantNaturalMemoryConsentService(
      preferences: sl<SharedPreferences>(),
    ),
  );
  sl.registerLazySingleton<AssistantRelationalMemoryConsentService>(
    () => AssistantRelationalMemoryConsentService(
      preferences: sl<SharedPreferences>(),
    ),
  );
  sl.registerLazySingleton<LocalDocumentIndexService>(
    () => LocalDocumentIndexService(databaseHelper: sl<DatabaseHelper>()),
  );
  sl.registerLazySingleton<AndroidIntentHandler>(() => AndroidIntentHandler());
  sl.registerLazySingleton<BixbyHandler>(() => const BixbyHandler());
  sl.registerLazySingleton<CacheManager>(() => const CacheManager());
  sl.registerLazySingleton<OfflineDocumentIntelligencePlugin>(
    () => OfflineDocumentIntelligencePlugin(indexService: sl<LocalDocumentIndexService>()),
  );

  if (PluginRegistry.instance.get(OfflineDocumentIntelligencePlugin.pluginId) == null) {
    await PluginRegistry.instance.register(sl<OfflineDocumentIntelligencePlugin>());
  }
  sl.registerLazySingleton<VersionComparator>(() => const VersionComparator());
  sl.registerLazySingleton<UpdateChecker>(
    () => UpdateChecker(
      httpClient: sl<http.Client>(),
      preferences: sl<SharedPreferences>(),
      comparator: sl<VersionComparator>(),
      manifestUrl: AppConstants.updateManifestUrl,
      githubOwner: AppConstants.updateGitHubOwner,
      githubRepo: AppConstants.updateGitHubRepo,
    ),
  );
  sl.registerLazySingleton<UpdateManager>(
    () => UpdateManager(
      updateChecker: sl<UpdateChecker>(),
      comparator: sl<VersionComparator>(),
      preferences: sl<SharedPreferences>(),
      intentHandler: sl<AndroidIntentHandler>(),
      currentVersion: appVersion,
      // Android PackageInfo has no prerelease suffix: compare opted-in Beta
      // APKs using their monotonic build codes when base version matches.
      enableAndroidBetaBuildNumberComparison:
          !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
    ),
  );
  sl.registerLazySingleton<ContextWindowManager>(
    () => ContextWindowManager(databaseHelper: sl<DatabaseHelper>()),
  );
  sl.registerLazySingleton<WorkspaceManager>(
    () => WorkspaceManager(preferencesService: sl<PreferencesService>()),
  );
  sl.registerLazySingleton<FileTreeService>(() => FileTreeService());
  sl.registerLazySingleton<AgentTaskRouter>(() => AgentTaskRouter());
  sl.registerLazySingleton<CodeChunker>(() => const CodeChunker());

  sl.registerLazySingleton<ITokenEstimator>(() => const CharacterLengthEstimator());

  sl.registerFactory<MemoryWindowConfig>(() => sl<AiRuntimeSettingsService>().memoryWindowConfig);

  sl.registerLazySingleton<MemoryWindowManager>(
   () => MemoryWindowManager(
     tokenEstimator: sl<ITokenEstimator>(),
     configProvider: () => sl<MemoryWindowConfig>(),
   ),
  );
  sl.registerLazySingleton<RollingContextBuilder>(
    () => RollingContextBuilder(windowManager: sl<MemoryWindowManager>()),
  );
  sl.registerLazySingleton<WorkspaceEmbeddingService>(() => const WorkspaceEmbeddingService());
  sl.registerLazySingleton<SemanticWorkspaceIndex>(
    () => SemanticWorkspaceIndex(databaseHelper: sl<DatabaseHelper>()),
  );
  sl.registerLazySingleton<ProjectIndexer>(
    () => ProjectIndexer(
      codeChunker: sl<CodeChunker>(),
      embeddingService: sl<WorkspaceEmbeddingService>(),
      semanticIndex: sl<SemanticWorkspaceIndex>(),
    ),
  );
  sl.registerLazySingleton<ContextRetrievalService>(
    () => ContextRetrievalService(
      index: sl<SemanticWorkspaceIndex>(),
      embeddingService: sl<WorkspaceEmbeddingService>(),
    ),
  );
  sl.registerLazySingleton<ConversationMemoryService>(
    () => ConversationMemoryService(
      rollingContextBuilder: sl<RollingContextBuilder>(),
      semanticWorkspaceIndex: sl<SemanticWorkspaceIndex>(),
      embeddingService: sl<WorkspaceEmbeddingService>(),
    ),
  );
  sl.registerLazySingleton<AssistantDataResetService>(
    () => AssistantDataResetService(
      databaseHelper: sl<DatabaseHelper>(),
      conversationMemoryService: sl<ConversationMemoryService>(),
      contextWindowManager: sl<ContextWindowManager>(),
      memoryCaptureService: sl<AssistantDurableMemoryCaptureService>(),
    ),
  );
  sl.registerLazySingleton<WorkspaceProjectMemoryService>(
    () => WorkspaceProjectMemoryService(databaseHelper: sl<DatabaseHelper>()),
  );

  // ── Sync / Local-First (CRDT) ─────────────────────────────────────────────
  sl.registerSingleton<SyncManager>(
    SyncManager(
      databaseHelper: sl<DatabaseHelper>(),
      nodeId: nodeId,
    ),
  );
  sl.registerLazySingleton<LocalCrdtMemoryFabricProvider>(
    () => LocalCrdtMemoryFabricProvider(
      syncManager: sl<SyncManager>(),
    ),
  );
  sl.registerLazySingleton<MemoryFabric>(
    () => MemoryFabric(
      <MemoryFabricNode>[
        MemoryFabricNode(
          provider: sl<LocalCrdtMemoryFabricProvider>(),
          role: MemoryFabricNodeRole.primary,
        ),
      ],
    ),
  );
  sl.registerLazySingleton<LocalSyncServer>(
    () => LocalSyncServer(
      syncManager: sl<SyncManager>(),
      deviceName: 'AI-Orchestrator',
      port: AppConstants.syncDefaultPort,
    ),
  );
  sl.registerLazySingleton<LocalSyncClient>(
    () => LocalSyncClient(
      syncManager: sl<SyncManager>(),
      httpClient: sl<http.Client>(),
    ),
  );
  sl.registerLazySingleton<SyncDiscoveryService>(
    () => SyncDiscoveryService(
      deviceId: sl<SyncManager>().nodeId,
      deviceName: 'AI-Orchestrator',
      syncPort: AppConstants.syncDefaultPort,
    ),
  );

  // ── Core AI ────────────────────────────────────────────────────────────────
  sl.registerLazySingleton<ModelManager>(() => const ModelManager());
  sl.registerLazySingleton<RuntimeSessionManager>(() => RuntimeSessionManager());
  sl.registerLazySingleton<RuntimeStateMachine>(() => RuntimeStateMachine());
  sl.registerLazySingleton<LocalRuntimeProvider>(
    () => createLocalRuntimeProvider(
      runtimeStateMachine: sl<RuntimeStateMachine>(),
      developerModeProvider: () => sl<AiRuntimeSettingsService>().developerMode,
    ),
  );

  // ── AI data sources ────────────────────────────────────────────────────────
  sl.registerLazySingleton<OpenAiDataSource>(() => OpenAiDataSource(apiKey: openAiApiKey, httpClient: sl<http.Client>()));
  sl.registerLazySingleton<GeminiDataSource>(() => GeminiDataSource(apiKey: geminiApiKey, httpClient: sl<http.Client>()));
  sl.registerLazySingleton<ClaudeDataSource>(() => ClaudeDataSource(apiKey: claudeApiKey, httpClient: sl<http.Client>()));
  sl.registerLazySingleton<GrokDataSource>(() => GrokDataSource(apiKey: grokApiKey, httpClient: sl<http.Client>()));
  sl.registerLazySingleton<CopilotDataSource>(() => CopilotDataSource(apiKey: copilotApiKey, httpClient: sl<http.Client>()));

  // ── Project memory ─────────────────────────────────────────────────────────
  sl.registerLazySingleton<ProjectMemoryLocalDataSource>(() => ProjectMemoryLocalDataSourceImpl(databaseHelper: sl<DatabaseHelper>()));
  sl.registerLazySingleton<ProjectMemoryRepository>(() => ProjectMemoryRepositoryImpl(localDataSource: sl<ProjectMemoryLocalDataSource>()));

  // ── Chat ───────────────────────────────────────────────────────────────────
  sl.registerLazySingleton<ChatLocalDataSource>(() => ChatLocalDataSourceImpl(databaseHelper: sl<DatabaseHelper>()));

  // ── Onboarding ─────────────────────────────────────────────────────────────
  sl.registerLazySingleton<ModelRegistryDataSource>(() => const ModelRegistryDataSource());

  // ── Local AI (offline model download / selection) ──────────────────────────
  sl.registerLazySingleton<BundledModelRegistryService>(() => const BundledModelRegistryService());
  sl.registerLazySingleton<ModelDownloadService>(
    () => ModelDownloadService(bundledModelRegistryService: sl<BundledModelRegistryService>()),
  );
  sl.registerLazySingleton<LocalAiRepository>(
    () => LocalAiRepositoryImpl(downloadService: sl<ModelDownloadService>()),
  );
  sl.registerLazySingleton<LocalRuntimeDiagnosticsService>(
    () => LocalRuntimeDiagnosticsService(
      runtimeProvider: sl<LocalRuntimeProvider>(),
      localAiRepository: sl<LocalAiRepository>(),
    ),
  );
  sl.registerLazySingleton<RuntimeSelfTestService>(
    () => RuntimeSelfTestService(
      runtimeProvider: sl<LocalRuntimeProvider>(),
      localAiRepository: sl<LocalAiRepository>(),
      chatRepository: sl<ChatRepository>(),
    ),
  );
  sl.registerLazySingleton(() => GetAvailableModels(sl<LocalAiRepository>()));
  sl.registerLazySingleton(() => DownloadModel(sl<LocalAiRepository>()));
  sl.registerLazySingleton(() => ImportLocalModel(sl<LocalAiRepository>()));
  sl.registerLazySingleton(() => DownloadModelFromUrl(sl<LocalAiRepository>()));
  sl.registerLazySingleton(() => CheckForUpdates(sl<LocalAiRepository>()));
  sl.registerLazySingleton(() => SelectModel(sl<LocalAiRepository>()));
  sl.registerLazySingleton(() => GetSelectedModel(sl<LocalAiRepository>()));

  // ── Voice ─────────────────────────────────────────────────────────────────
  // The concrete Sherpa engine remains the single STT/native delegate.
  // Read once at application dependency initialization: a Settings change
  // affects the next app start, never an existing native recognizer.
  final endpointProfile = AsrEndpointPreference.read(
    AsrEndpointPreferenceStore.fromPreferences(sharedPreferences),
    isWindows: !kIsWeb && defaultTargetPlatform == TargetPlatform.windows,
  );
  sl.registerLazySingleton<SherpaOnnxVoiceEngine>(
    () => SherpaOnnxVoiceEngine(
      endpointProfile: endpointProfile,
      languageCode: () => sl<LanguageService>().currentLocale.languageCode,
    ),
  );

  sl.registerLazySingleton<VoiceTextNormalizer>(
    () => const VoiceTextNormalizer(),
  );

  // All normal TTS output goes through the isolate-backed decorator so
  // synchronous sherpa_onnx Kokoro generation cannot block the UI isolate.
  sl.registerLazySingleton<VoiceEngine>(
    () => IsolatedKokoroVoiceEngine(
      delegate: sl<SherpaOnnxVoiceEngine>(),
      languageCode: () => sl<LanguageService>().currentLocale.languageCode,
    ),
  );

  sl.registerLazySingleton<VoiceInputService>(
    () => VoiceInputService(
      engine: sl<VoiceEngine>(),
      normalizer: sl<VoiceTextNormalizer>(),
      sttLocaleId: () => configuredSttLocale(sl<LanguageService>().selectedLanguage),
    ),
  );

  sl.registerLazySingleton<VoiceOutputService>(
    () => VoiceOutputService(
      engine: sl<VoiceEngine>(),
      normalizer: sl<VoiceTextNormalizer>(),
    ),
  );

  sl.registerLazySingleton<VoiceModelDownloader>(
    () => VoiceModelDownloader(),
  );

  sl.registerLazySingleton<ModelManagementService>(
    () => ModelManagementService(
      localAiRepository: sl<LocalAiRepository>(),
      voiceModelDownloader: sl<VoiceModelDownloader>(),
    ),
  );

  sl.registerLazySingleton<VoiceLoopManager>(
    () => VoiceLoopManager(
      engine: sl<VoiceEngine>(),
      runtimeProvider: createLiveLocalRuntimeProvider(sl,
        windowsNative: !kIsWeb && defaultTargetPlatform == TargetPlatform.windows),
      localAiRepository: sl<LocalAiRepository>(),
      sttLocaleId: () => configuredSttLocale(sl<LanguageService>().selectedLanguage),
    ),
  );

  // ── Multimodal ────────────────────────────────────────────────────────────
  sl.registerLazySingleton<ImageService>(() => ImageService());
  sl.registerLazySingleton<ScreenVisionService>(
    () => ScreenVisionService(imageService: sl<ImageService>()),
  );
  sl.registerLazySingleton<FileAttachmentService>(() => FileAttachmentService());

  // ── Orchestrator components ───────────────────────────────────────────────
  sl.registerLazySingleton<IntentAnalyzer>(() => const IntentAnalyzer());
  sl.registerLazySingleton<ExecutionEngine>(() => createExecutor());

  // ── Planning engine (TaskWeaver-inspired) ─────────────────────────────────
  sl.registerLazySingleton<PlannerService>(
    () => PlannerService(inferenceService: sl<InferenceService>()),
  );
  sl.registerLazySingleton<SequentialPlanningStrategy>(
    () => SequentialPlanningStrategy(plannerService: sl<PlannerService>()),
  );
  sl.registerLazySingleton<CodingAssistantAgentImpl>(
    () => CodingAssistantAgentImpl(
      plannerService: sl<PlannerService>(),
      inferenceService: sl<InferenceService>(),
    ),
  );

  // ── Repositories ───────────────────────────────────────────────────────────
  sl.registerLazySingleton<AiRepository>(
    () => AiRepositoryImpl(
      openAiDataSource: sl<OpenAiDataSource>(),
      geminiDataSource: sl<GeminiDataSource>(),
      claudeDataSource: sl<ClaudeDataSource>(),
      grokDataSource: sl<GrokDataSource>(),
      copilotDataSource: sl<CopilotDataSource>(),
    )..setProvider(sl<AiRuntimeSettingsService>().activeProvider),
  );
  sl.registerLazySingleton<CloudRuntimeProvider>(
    () => CloudRuntimeProvider(
      sendQuery: (provider, request) async {
        final result = await sl<AiRepository>().sendQueryWithProvider(provider, request);
        return result.fold(
          (failure) => throw failure,
          (response) => response,
        );
      },
      supportedProviders: () => sl<AiRepository>().supportedProviders,
      isProviderAvailable: (provider) => sl<AiRepository>().isProviderAvailable(provider),
      providerDisplayName: ([providerName]) =>
          sl<AiRepository>().providerDisplayName(providerName),
    ),
  );
  sl.registerLazySingleton<InferenceService>(
    () => InferenceService(
      loadSelectedModel: () async {
        final result = await sl<LocalAiRepository>().getSelectedModel();
        return result.fold(
          (failure) {
            debugPrint('[RUNTIME] model selection failed: ${failure.message}');
            return null;
          },
          (model) => model,
        );
      },
      loadRuntimeMode: () => sl<AiRuntimeSettingsService>().loadRuntimeMode(),
      loadLocalModelSelectionMode: () =>
          sl<AiRuntimeSettingsService>().loadLocalModelSelectionMode(),
      loadAvailableLocalModels: () async {
        final result = await sl<LocalAiRepository>().getAvailableModels();
        return result.fold(
          (failure) => throw StateError(
            'LOCAL model catalogue unavailable: ${failure.message}',
          ),
          (models) => models,
        );
      },
      runtimeProvider: sl<LocalRuntimeProvider>(),
      cloudRuntimeProvider: sl<CloudRuntimeProvider>(),
      sessionManager: sl<RuntimeSessionManager>(),
    ),
  );
  sl.registerLazySingleton<SearchProvider>(
    () => DuckDuckGoProvider(client: sl<http.Client>()),
  );
  sl.registerLazySingleton<SearchCache>(() => ExpiringSearchCache());
  sl.registerLazySingleton<WebSearchTool>(
    () => WebSearchTool(
      searchProvider: sl<SearchProvider>(),
      searchCache: sl<SearchCache>(),
    ),
  );
  sl.registerLazySingleton<Orchestrator>(
    () => Orchestrator(
      intentAnalyzer: sl<IntentAnalyzer>(),
      executor: sl<ExecutionEngine>(),
      inferenceService: sl<InferenceService>(),
      plannerService: sl<PlannerService>(),
      webSearchTool: sl<WebSearchTool>(),
    ),
  );
  sl.registerLazySingleton<ChatRepository>(
    () => ChatRepositoryImpl(
      localDataSource: sl<ChatLocalDataSource>(),
      orchestrator: sl<Orchestrator>(),
      conversationMemoryService: sl<ConversationMemoryService>(),
    ),
  );

  // ── Use cases ──────────────────────────────────────────────────────────────
  sl.registerLazySingleton(() => GetProjectMemories(sl<ProjectMemoryRepository>()));
  sl.registerLazySingleton(() => GetLatestProjectMemory(sl<ProjectMemoryRepository>()));
  sl.registerLazySingleton(() => SaveProjectMemory(sl<ProjectMemoryRepository>()));
  sl.registerLazySingleton(() => UpdateProjectMemory(sl<ProjectMemoryRepository>()));
  sl.registerLazySingleton(() => DeleteProjectMemory(sl<ProjectMemoryRepository>()));
  sl.registerLazySingleton(() => DeleteAllProjectMemories(sl<ProjectMemoryRepository>()));
  sl.registerLazySingleton(() => SendAiQuery(sl<AiRepository>()));

  // ── BLoCs ──────────────────────────────────────────────────────────────────
  sl.registerFactory(
    () => ProjectMemoryBloc(
      getProjectMemories: sl<GetProjectMemories>(),
      getLatestProjectMemory: sl<GetLatestProjectMemory>(),
      saveProjectMemory: sl<SaveProjectMemory>(),
      updateProjectMemory: sl<UpdateProjectMemory>(),
      deleteProjectMemory: sl<DeleteProjectMemory>(),
      deleteAllProjectMemories: sl<DeleteAllProjectMemories>(),
    ),
  );
  sl.registerFactory(
    () => OrchestratorStateEngine(
      chatRepository: sl<ChatRepository>(),
    ),
  );
  sl.registerFactory(
    () => OnboardingBloc(modelRegistryDataSource: sl<ModelRegistryDataSource>()),
  );
  sl.registerFactory(
    () => ModelDownloadBloc(
      getAvailableModels: sl<GetAvailableModels>(),
      downloadModel: sl<DownloadModel>(),
      importLocalModel: sl<ImportLocalModel>(),
      downloadModelFromUrl: sl<DownloadModelFromUrl>(),
      checkForUpdates: sl<CheckForUpdates>(),
      selectModel: sl<SelectModel>(),
      getSelectedModel: sl<GetSelectedModel>(),
      repository: sl<LocalAiRepository>(),
    ),
  );
}




