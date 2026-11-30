# AIVEXUS / AI Orchestrator — Engine Audit Report (Collaborazione ChatGPT / Antigravity)

- **Repository:** `pilialvu75-hue/Ai-orchestrator-riserva`
- **Commit analizzato (baseline):** `ce15c050314a67061df03698a277cb8154f9b090` (`main` / `local-dev`)
- **Branch di audit:** `antigravity/engine-audit`
- **Data audit:** 2026-11-30
- **Ambito:** Analisi e misurazione del motore di inferenza senza modifiche al codice di produzione.

---

## 1. Verifica delle correzioni alla prima analisi

| ID | Stato verificato | Note tecniche |
|----|------------------|---------------|
| **BUG-01** | **Confermato** | `lib/injection_container.dart:611` chiama `prefs.setString(key, nodeId)` senza `await`. |
| **BUG-02** | **Parzialmente confermato** | `lib/core/runtime/inference/inference_service.dart:31,150-158,318,383` usa `_runtimeLookupInProgress` solo per emettere `[RUNTIME_INIT_RECURSION]`; non blocca l'inferenza. |
| **BUG-03** | **Confermato (fallback)** | `lib/core/runtime/inference/inference_service.dart:1013` usa `WebSearchTool()` senza cache se `_webSearchTool == null`. In produzione `CloudRoutingBootstrap` inietta `assistantWebSearchTool` (con `ExpiringSearchCache`). |
| **BUG-04** | **Parzialmente confermato** | `lib/core/tools/search/expiring_search_cache.dart` (TTL 3 min, max 64, LRU) è usato da Assistant e Workshop. `InMemorySearchCache` globale (`lib/core/tools/search/search_cache.dart`) resta illimitata. |
| **BUG-05** | **Non dimostrato** | `OrchestratorStateEngine` è registrato come `registerFactory` e fornito via `BlocProvider` in `lib/main.dart:265`. Non convertire in singleton senza audit del ciclo di vita. |
| **BUG-06** | **Confermato** | `lib/injection_container.dart:615-618` usa XOR di timestamp invece di UUID v4. Preservare gli ID già salvati, usare `Uuid().v4()` solo per nuove installazioni. |
| **PERF-01** | **Confermato (condizionale)** | `lib/features/semantic_index/semantic_workspace_index.dart:59-98` carica fino a 4.000 righe + `jsonDecode` + cosine similarity, ma non gira su ogni turno chat ordinario. |
| **PERF-02** | **Confermato** | `lib/features/semantic_index/workspace_embedding_service.dart:11-19` chiama `embedText(text)` sincrono dentro `embedTextAsync`. |
| **CacheManager** | **Non dead code** | `lib/core/services/cache_manager.dart:9-11` è una protezione intenzionale per non cancellare `chat_history`. |
| **`_lastCompletedAssistantLocalModelId`** | **In uso** | Dichiarato a riga 32, letto a riga 1539 e aggiornato a riga 1543 di `inference_service.dart`. |
| **API keys (Groq, NVIDIA, Mistral, OpenRouter)** | **In uso** | Passate a `CloudCredentialStore.instance.initialize(...)` in `lib/app/runtime_bootstrap.dart:119-131`. |

---

## 2. Analisi dettagliata P0 (P0-A, P0-B, P0-C)

### P0-A — Selezione automatica LOCAL disabilitata da `CloudRoutingBootstrap` / `DirectiveAwareInferenceService`

- **Problema:** La selezione automatica del modello locale (`LocalModelOrchestrator`), la session affinity (`_localAffinity`), il tracking `trackLocalAutoAffinity` e il recovery automatico pre-first-token (`_streamLocalAutoWithRecovery`) risultano completamente disabilitati nell'app reale dopo il bootstrap.
- **File e righe interessate:**
  - `lib/injection_container.dart:508-536` (registrazione originale di `InferenceService` con `loadLocalModelSelectionMode` e `loadAvailableLocalModels`)
  - `lib/app/runtime_bootstrap.dart:159-165` (chiama `CloudRoutingBootstrap.configure(...)`)
  - `lib/core/runtime/inference/cloud_routing_bootstrap.dart:73, 176-203` (deregistra `InferenceService` e registra `DirectiveAwareInferenceService` **senza** passare `loadLocalModelSelectionMode` e `loadAvailableLocalModels`)
  - `lib/core/runtime/inference/directive_aware_inference_service.dart:31-100` (il costruttore di `DirectiveAwareInferenceService` non accetta affatto `loadLocalModelSelectionMode`, `loadAvailableLocalModels`, né `sampleResources`, e non li inoltra a `_ordinaryDefaultService`, `_localOnlyService` né a `super(...)`)
  - `lib/core/runtime/inference/inference_service.dart:210-273, 323-333` (il blocco `AUTO` è protetto da `_loadAvailableLocalModels != null && _loadLocalModelSelectionMode != null`, che risultano sempre `null`)
- **Causa dimostrata:** `CloudRoutingBootstrap.configure` sostituisce la registrazione `InferenceService` con `DirectiveAwareInferenceService`. Poiché `DirectiveAwareInferenceService` non espone né inoltra `loadLocalModelSelectionMode` e `loadAvailableLocalModels` ai delegati `InferenceService` interni (`_localOnlyService`, `_ordinaryDefaultService`, `super`), la condizione a `inference_service.dart:213-214` valuta sempre `false`. Di conseguenza:
  1. In modalità `LOCAL` con `LocalModelSelectionMode.automatic`, l'app ignora `LocalModelOrchestrator.decide(...)` e usa sempre e solo il modello manuale `loadSelectedModel()` (se presente) o fallisce se non ce n'è uno selezionato.
  2. `_localAffinity` non viene mai popolato (`trackLocalAutoAffinity` rimane `false`).
  3. `_streamLocalAutoWithRecovery` non viene mai invocato su errori di avvio locali (es. Samsung S24 FE).
  4. In modalità `HYBRID`, quando `Orchestrator` instrada su `localOnly`, la richiesta entra in `_localOnlyService` (`loadRuntimeMode: () async => AiRuntimeMode.local`) anch'esso privo di `AUTO`.
- **Test riproducibile:**
  1. Configurare `GetIt` tramite `initDependencies()` seguito da `CloudRoutingBootstrap.configure(sl)` con `LocalModelSelectionMode.automatic` e 2 modelli GGUF installati (es. `tinyllama` selezionato come fallback + `qwen3_4b` disponibile).
  2. Inviare una richiesta `InferenceRequest(sessionId: 's1', prompt: 'Traduci in italiano: hello')` senza `modelId` esplicito.
  3. Osservare che `[LOCAL_AUTO_ROUTE]` non viene mai emesso nei log e `LocalModelOrchestrator` non viene mai invocato; viene usato il solo modello di `loadSelectedModel()`.
- **Soluzione proposta:**
  1. Aggiungere `loadAvailableLocalModels` e `loadLocalModelSelectionMode` (opzionali) al costruttore di `DirectiveAwareInferenceService` e inoltrarli **solo** ai delegati che possono eseguire LOCAL: `super(...)`, `_ordinaryDefaultService` e `_localOnlyService` (**NON** a `_cloudOnlyService` né a `_hybridCloudOnlyService`, per preservare l'isolamento hard Cloud-only).
  2. Aggiornare `CloudRoutingBootstrap.configure()` affinché passi `loadLocalModelSelectionMode: () => sl<AiRuntimeSettingsService>().loadLocalModelSelectionMode()` e `loadAvailableLocalModels` (da `sl<LocalAiRepository>().getAvailableModels()`, gestendo il `Left(failure)` esattamente come `injection_container.dart:523-531`).
- **Rischio di regressione:** Basso-Medio. Va verificato che `_cloudOnlyService` e `_hybridCloudOnlyService` continuino a NON ricevere mai loader locali e che i test di isolamento `Workshop` (`explicit modelId != null`) continuino a saltare `AUTO` (`inference_service.dart:211`). Inoltre su Samsung S24 FE, riattivare `AUTO` significa che `LocalModelOrchestrator` tornerà a selezionare modelli 3B/4B se la RAM è sufficiente (`> 8 GiB` o `<= 2.8 GB`): va verificato su dispositivo reale con `ResourceMonitor`.
- **Misurazioni disponibili:** Nessuna su S24 FE reale in questa sessione; su Windows unit test `directive_aware_inference_service_test.dart` conferma l'assenza dei parametri nel costruttore attuale.
- **Test necessari:**
  - Nuovo unit test in `directive_aware_inference_service_test.dart` che verifichi l'attivazione di `[LOCAL_AUTO_ROUTE]` e `_localAffinity` sia su `runtimeDefault` (LOCAL) che su `localOnly` (HYBRID), e che verifichi che `cloudOnly` continui a non toccare modelli locali.
  - Test E2E su Samsung S24 FE in modalità LOCAL AUTO e HYBRID.
- **Protezioni esistenti da preservare:**
  - Isolamento `Workshop` (`isolatedRequest.modelId == null && isolatedRequest.modelPath == null`).
  - Hard boundary `cloudOnly` e `_hybridCloudOnlyService` (`loadSelectedModel: () async => null`).
  - Guard RAM Android in `LocalModelOrchestrator` (`sizeBytes <= 1.9 GB` sotto pressione, `<= 2.8 GB` su telefoni `<= 8 GiB`).

---

### P0-B — Logging sincrono bloccante (`RuntimeCrashLogSink` + `RuntimeEventLog`)

- **Problema:** Ogni chiamata a `RuntimeEventLog.instance.emit(...)` esegue **sincronamente** sull'isolate chiamante (spesso l'UI isolate) una scrittura su disco con `flush: true` e subito dopo un `file.lengthSync()`. Durante l'inferenza, l'hot path emette decine di eventi pre-stream e almeno 1 evento per chunk/token.
- **File e righe interessate:**
  - `lib/core/runtime/inference/runtime_crash_log_sink.dart:90-168` (`append` chiama `file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true)` e `_enforceMaxSizeIfNeeded(file)` che chiama `file.lengthSync()` ad ogni riga)
  - `lib/core/runtime/inference/runtime_event_log.dart:100-122` (`emit` chiama `RuntimeCrashLogSink.instance.append(entry.toString())` ad ogni log)
  - `lib/core/runtime/inference/inference_service.dart:114-316, 935-945, 1447-1554` (circa 15-20 chiamate `_log()` per richiesta + 1 chiamata `[TOKEN_STREAM] local chunk` per ogni chunk ricevuto in `_streamLocalInference`)
  - `lib/core/runtime/inference/android/streaming/android_ffi_runtime_provider_polling.part.dart:93-110` (log throttled ma comunque frequenti nel polling loop)
- **Causa dimostrata:** Su Windows NTFS (e analogamente su Android F2FS/ext4), `flush: true` forza il flush sincrono dei buffer del kernel verso lo storage fisico ad **ogni singolo evento**. Il micro-benchmark reale eseguito su questo host Windows 11 (20 core, SSD) ha misurato:
  - **500 eventi con `writeAsStringSync(flush: true)` + `lengthSync()`:** `18.212 ms` (**36,42 ms per evento**)
  - **500 eventi con scrittura asincrona batched (batch = 32, `flush: false`):** `482 ms` (**0,96 ms per evento**, **37,8x più veloce**)
  - Impatto diretto su **TTFT (Time To First Token):** ~15 eventi pre-stream × ~36 ms ≈ **~540 ms di latenza aggiunta** prima ancora di contattare il runtime locale/cloud.
  - Impatto su **TPS (Tokens/s) e UI jank:** con 1 `[TOKEN_STREAM]` per chunk, il budget di un frame a 60 FPS (16,6 ms) viene superato del **220% ad ogni singolo token**, causando scatti UI e limitando artificialmente la velocità di drenaggio dello stream sotto i ~27 chunk/s su Windows.
- **Test riproducibile:** Eseguire con Dart VM (`dart run`) uno loop di 500 `writeAsStringSync(mode: FileMode.append, flush: true)` + `lengthSync()` su file temporaneo e confrontarlo con scrittura batched asincrona.
- **Soluzione proposta (preservando Diagnostics e la crash-forensics):**
  1. **Classificazione dual-tier in `RuntimeCrashLogSink` / `RuntimeEventLog`:**
     - **Eventi critici pre-crash / lifecycle** (es. `FORENSIC_*`, `NATIVE_MODEL_LOAD_*`, `NATIVE_CONTEXT_*`, `FFI_INIT`, `GENERATION_START`, `GENERATION_ERROR`, `TERMINAL_STATE`, `STALL*`, `ASYNC_FATAL`, `INFERENCE_ERROR`, `BOOT`, `WARMUP`): continuano a scrivere **sincronamente con `flush: true`** prima di chiamate FFI/native rischiose, così un `SIGSEGV` nativo trova sempre l'ultimo marker su disco.
     - **Eventi ordinari ad alta frequenza** (`TOKEN_STREAM`, `TOKEN_LOOP`, `GENERATION_STEP`, `GENERATION_ALIVE`, `FIRST_TOKEN_WAIT`, `RUNTIME_LOOKUP`, `ASSISTANT_RESIDENT_PHASE`): accumulati in una coda in memoria e svuotati **asincronamente in batch** (es. ogni 250 ms o ogni 32 righe) senza `flush: true` per singola riga, con flush finale a fine generazione (`GENERATION_END` / `INFERENCE_FINISHED`).
  2. **Controllo dimensione file ammortizzato:** tenere traccia di `_estimatedBytes += line.length + 1` in memoria ed eseguire `lengthSync()` / rotazione solo quando `_estimatedBytes >= _maxFileBytes` (o ogni N scritture), evitando `stat()`/`lengthSync()` ad ogni riga.
  3. **Rimozione del log per-token non throttled** a `inference_service.dart:935` (o campionamento/throttle come già fatto nel polling Android).
- **Rischio di regressione:** Basso. La diagnosi post-SIGSEGV rimane intatta perché tutti i marker pre-FFI, errore, caricamento e chiusura restano sincroni con `flush: true`. L'unico rischio riguarda la perdita degli ultimi eventi `TOKEN_STREAM` ad alta frequenza in caso di crash improvviso di processo, che sono comunque recuperabili dal contatore `GENERATION_START` / `GENERATION_ALIVE` periodico.
- **Misurazioni disponibili:** Benchmark sintetico reale su questo host Windows 11: `36,42 ms/evento` (attuale) vs `0,96 ms/evento` (batched).
- **Test necessari:**
  - Unit test per `RuntimeCrashLogSink` che verifichi: (a) eventi critici scritti e visibili su disco immediatamente; (b) eventi ordinari scaricati dal timer/batch e a `flush()`; (c) rotazione `_maxFileBytes` preservata.
  - Benchmark comparativo TTFT e TPS prima/dopo su Windows 11 e Android S24 FE.
- **Protezioni esistenti da preservare:**
  - Fail-safe silenzioso di `RuntimeCrashLogSink` (mai lanciare eccezioni verso l'app).
  - Redazione PII `RuntimeEventLog.redactSensitiveFields` prima della persistenza su disco.
  - Cap su disco `1 MB` (`_maxFileBytes`) e cap in RAM (`maxEntries = 600`).

---

### P0-C — Concorrenza e cancellazione globale in `RuntimeSessionManager`

- **Problema:** `RuntimeSessionManager` mantiene un singolo puntatore `_activeSession`. L'avvio di qualsiasi nuova richiesta su `InferenceService` (da Assistente, Planner, CodingAssistant o Workshop) chiama `_sessionManager.startSession(sessionId)` che cancella forzatamente la sessione precedente, indipendentemente dal `sessionId` o dal chiamante.
- **File e righe interessate:**
  - `lib/injection_container.dart:350` (`sl.registerLazySingleton<RuntimeSessionManager>(() => RuntimeSessionManager())`)
  - `lib/core/runtime/inference/runtime_session_manager.dart:4-39` (`_activeSession?.cancellationToken.cancel()` cancella qualunque sessione precedente anche con `sessionId` diverso)
  - `lib/core/runtime/inference/inference_service.dart:160-161` (`_sessionManager.startSession(isolatedRequest.sessionId)`)
  - `lib/core/runtime/inference/directive_aware_inference_service.dart:45-100` (tutti i 5 sub-`InferenceService` condividono lo stesso `sessionManager`)
  - `lib/app_factory/workshop/workshop_inference_service_factory.dart:42-60` (crea `InferenceService` per i ruoli Workshop passando `sl<RuntimeSessionManager>()`)
  - `lib/core/planner/planner_service.dart` / `lib/features/coding_assistant/coding_assistant_agent_impl.dart` (usano `sl<InferenceService>()`)
  - `lib/core/runtime/inference/resident_completion_runtime.dart:59, 102` (Windows resident server ha `_busy` booleano globale: seconda chiamata concorrente lancia `ResidentRuntimeBusy`)
  - `lib/core/runtime/inference/android/helpers/android_ffi_runtime_provider_concurrency_manager.part.dart:31-45` (Android FFI accoda serialmente su `_inferenceTail` con `_maxActiveNativeSessions = 1`)
  - `lib/features/computer_use/computer_use_aivexus_local_decision_model.dart:40, 73` (Computer Use chiama direttamente `LocalRuntimeProvider.streamInference`, quindi **bypassa** `RuntimeSessionManager`, ma su Android entra nella stessa coda `_inferenceTail` di `AndroidFfiRuntimeProvider` e su Windows usa il runtime delegato o residente).
- **Causa dimostrata:**
  1. **Interferenza cross-feature (Chat vs Workshop vs Planner):** Se un'esecuzione Workshop (`WorkshopInferenceServiceFactory.create(...)`) è in corso (es. generazione multi-step in background) e l'utente invia un messaggio nella Chat Assistente (o viceversa), `RuntimeSessionManager.startSession` annulla il `CancellationToken` dell'altra feature solo perché c'è un solo slot `_activeSession` globale.
  2. **Asimmetria tra Cloud e Local:** Per richieste **Cloud-only**, la cancellazione globale non ha alcuna giustificazione fisica (le chiamate HTTP sono naturalmente concorrenti e isolate per `sessionId`).
  3. **Sovraccarico sul runtime locale singolo-slot:** Su **Windows** (`ResidentCompletionRuntime`), se due chiamate locali cercano di partire in parallelo senza passare da una coda, la seconda riceve `ResidentRuntimeBusy`. Su **Android** (`AndroidFfiRuntimeProvider`), la coda seriale `_inferenceTail` gestisce già l'accesso al modello nativo, quindi la cancellazione globale di `RuntimeSessionManager` uccide inutilmente task legittimi di sessioni diverse invece di lasciarli accodare o separare per scope.
- **Test riproducibile:**
  1. Avviare uno stream lungo su `WorkshopInferenceServiceFactory.create(modelId: ...)` con `sessionId: 'workshop-1'`.
  2. Dopo 100 ms avviare una richiesta su `sl<InferenceService>().stream(...)` con `sessionId: 'assistant-chat-1'`.
  3. Osservare che `'workshop-1'` riceve immediatamente `cancellationToken.isCancelled == true` e termina con errore di cancellazione.
- **Soluzione proposta:**
  1. **Scoped session tracking (`Map<String, RuntimeSession>` per `sessionId`):** `RuntimeSessionManager.startSession(sessionId)` deve cancellare **solo** un'eventuale sessione precedente con **lo stesso `sessionId`** (re-entry / retry sullo stesso thread di conversazione), **non** sessioni di altri `sessionId` o altri sottosistemi.
  2. **Gestione esplicita della contesa hardware locale:**
     - **Cloud:** esecuzione concorrente libera per `sessionId` distinti.
     - **Local Android (`AndroidFfiRuntimeProvider`):** mantenere la coda seriale `_inferenceTail` + `_maxActiveNativeSessions = 1` già presente; valutare priorità/preemption esplicita solo se l'utente interagisce in foreground mentre un task background a bassa priorità gira.
     - **Local Windows (`ResidentCompletionRuntime`):** aggiungere una coda seriale asincrona leggera (analoga a `_inferenceTail`) o un `ResidentProcessPool`/slot per evitare `ResidentRuntimeBusy` su richieste legittime ravvicinate (es. preparazione + chat o Computer Use + chat).
- **Rischio di regressione:** Medio. Esistono test in `inference_service_test.dart` (es. `"starting a new inference cancels the previous session"`) che testano esplicitamente il comportamento attuale di cancellazione. Prima di modificare, distinguere chiaramente i test di cancellazione intra-sessione vs cross-sessione.
- **Misurazioni disponibili:** Confermato da `inference_service_test.dart` (passato in questa sessione) che il test `"starting a new inference cancels the previous session"` verifica attualmente la cancellazione globale.
- **Test necessari:**
  - Test di non-interferenza tra `sessionId` diversi (Assistente + Workshop + Cloud parallelo).
  - Test di cancellazione garantita per lo stesso `sessionId` (re-entry / edit message / nuova richiesta nella stessa chat).
- **Protezioni esistenti da preservare:**
  - `OrchestratorStateEngine` reentrancy guard (`_activeSend`).
  - `ChatRepositoryImpl._activeSendSessions` per singolo `sessionId`.
  - `_inferenceTail` serial queue in `AndroidFfiRuntimeProvider` (previene corruzione KV cache e OOM nativo su Android).

---

## 3. Analisi approfondita del motore

### 3.1 Percorso completo dalla richiesta all'ultimo token

1. **UI / State:** `ChatPage` → `OrchestratorStateEngine._sendMessage` (`lib/core/orchestrator/state_engine/orchestrator_state_engine.dart:151`)
2. **Repository Decorator Chain** (registrata da `CloudRoutingBootstrap`):
   - `PromptResolvingChatRepository` → applica system prompt + eventuale memoria durevole (solo in `LOCAL`, mai in `HYBRID`/`CLOUD` prima del routing)
   - `CloudWebEnrichingChatRepository` → arricchimento Web in `CLOUD` esplicito
   - `ChatRepositoryImpl` (`lib/features/chat/data/repositories/chat_repository_impl.dart`) → salva messaggio user in SQLite, costruisce rolling context (`ConversationMemoryService` + `RollingContextBuilder`), instrada:
     - Se `CLOUD` esplicito: chiama direttamente `InferenceService.stream()` bypassando `Orchestrator`.
     - Se `LOCAL` o `HYBRID`: chiama `Orchestrator.handleStream()` (`AssistantWebAwareOrchestrator` → `Orchestrator`).
3. **Orchestrator (`lib/core/orchestrator/orchestrator.dart:101`):**
   - `IntentAnalyzer.analyze(input)` (saltato se `documentContext == true`)
   - Instrada verso `_executeCommand`, `_executePlan`, `_handleWebSearchStream`, oppure `InferenceService.stream(request)`.
   - In `HYBRID`, `_routeRequest` consulta `CloudRuntimeProvider.shouldPreferCloudFor` / `recommendProviderFor` e imposta `routeDirective` (`localOnly` o `cloudOnly`).
4. **InferenceService (`DirectiveAwareInferenceService` → `InferenceService.stream`, `inference_service.dart:70`):**
   - Aggiunge contesto temporale (`Device system time`) al `systemPrompt`.
   - Chiama `_sessionManager.startSession(...)` (**P0-C**).
   - Carica `runtimeMode`, risolve modello (`_resolveModelForRequest`, dove **P0-A** blocca `AUTO`), costruisce `localRequest`.
   - Wrappa lo stream con `_guardInferenceStream` (idle timeout + max 4096 chunks) e `_streamWithRetryAndGuards` (1 retry su Cloud per errori transitori).
5. **Esecuzione Provider:**
   - **Windows Resident (`AssistantResidentLocalRuntimeProvider` → `ResidentCompletionRuntime`):**
     - `llama-server.exe` su `127.0.0.1:<port>` con API key random per sessione, `--parallel 1`, `--no-slots`, `cache_prompt: true`.
     - Preferenza backend: `runtime-cuda/llama-server.exe` (solo se `AIVEXUS_WINDOWS_CUDA_QA=true` + Win10/11 + VRAM headroom `>= modelBytes + 2048 MiB`) → `runtime-vulkan/llama-server.exe` (Win10/11 + VRAM headroom `>= modelBytes + 1536 MiB`) → `runtime-modern/llama-server.exe` (CPU resident) → fallback `LocalRuntimeProvider` CLI (`llama-completion.exe`).
   - **Android FFI (`AndroidFfiRuntimeProvider` → `runtime_core.dart` → `libllama_bridge.so`):**
     - Coda seriale `_inferenceTail`, `_maxActiveNativeSessions = 1`, `ResourceProfile.select()` per dimensionare `n_ctx` (1536/2048/4096), `batch` (64/128/512) e `microBatch` (16/32/128) su RAM dispositivo.
     - Polling loop in Dart (`llb_session_poll_token`) con yield `Duration.zero` ogni 100 iterazioni.
   - **Cloud (`CloudRuntimeProvider`):**
     - Cache LRU fino a 40 entry (disabilitata in `consentGated`), backoff per rate-limit (2m), quota (15m), errori temporanei (20s), contesto troncato a `ConversationContextLimits.safeCrossRuntimeTurns`.

### 3.2 Inizializzazioni ripetute & operazioni bloccanti

1. **Doppia registrazione in startup:** `injection_container.dart` registra `InferenceService`, `PlannerService`, `Orchestrator`, `ChatRepository`, e subito dopo `CloudRoutingBootstrap.configure()` li **deregistra** (`_unregisterIfPresent`) e li **ri-registra** (`cloud_routing_bootstrap.dart:69-74`). In più `RuntimeBootstrap._runWarmupChecks()` risolve `Orchestrator` e `LocalRuntimeDiagnosticsService.refresh()`.
2. **Logging sincrono su disco (P0-B):** ~540 ms di blocco I/O per richiesta prima del primo token su Windows 11, e ~36 ms per singolo chunk emesso in `_streamLocalInference`.
3. **Embedding sincrono (`PERF-02`):** `WorkspaceEmbeddingService.embedTextAsync` esegue `embedText` sul thread chiamante (misurato: 1.24 ms per 500 char, 1.90 ms per 4000 char; su indicizzazioni di decine/centinaia di file di progetto blocca i frame UI).
4. **Semantic search brute-force (`PERF-01`):** `SemanticWorkspaceIndex.search` legge fino a 4.000 righe da SQLite, fa 4.000 `jsonDecode` e 4.000 cosine similarity in pure Dart (misurato: **183 ms** per la sola decodifica JSON + calcolo su 4.000 vettori da 192 dim, escluso il tempo query SQLite).

### 3.3 Confronto pre e post beta `504990` (CUDA vs regressioni)

Dall'analisi della cronologia Git (`git log`):
- **`4eadb421` / `74d08566` / `dd970b4a` / `4c41c66f`:** Integrazione CUDA Windows (`runtime-cuda/llama-server.exe` con `WindowsCudaDevice.select`, `batchSize: 512`, `ubatchSize: 256`, `flashAttention: true` e fallback a Vulkan/CPU).
- **`2d10f240` (`#1273`, 2026-11-22):** `fix(chat): improve AUTO model quality and Italian reply behavior` — aggiorna i pesi di `LocalModelOrchestrator` (penalizza `tinyllama` -22, premia `qwen3_4b` +16) e `AssistantReplyLanguagePolicy`. Tuttavia, a causa di **P0-A**, in produzione `LocalModelOrchestrator` non viene proprio raggiunto dopo `CloudRoutingBootstrap`.
- **`7c891a99` (`#1272`, 2026-11-22) = tag `v1.0.16-beta+504990`:** `feat(chat): functional HYBRID header and proven model provenance`.
- **Commit successivi a `v1.0.16-beta+504990` fino a `ce15c050`:**
  - `5d5a3905` (`#1278`): ripristina campionamento RAM, working set e system CPU su Windows via `MethodChannel('com.aiorchestrator/resources')` in `windows/runner/flutter_window.cpp`.
  - `ce15c050` (`#1280`): cattura statistiche native di generazione (`predicted_n`, `predicted_ms`, `predicted_per_second`) in `ResidentCompletionRuntime`.
  - `7659cd1b`, `50cc856b`, `1b88b2b0`: UI tastiera Samsung, catalogo moduli, manifest OTA.
- **Conclusione sul confronto:** I commit post-504990 (`5d5a3905`, `ce15c050`) sono solo di telemetria/metriche e **non** hanno toccato la pipeline di inferenza CUDA o `DirectiveAwareInferenceService`. Le problematiche strutturali (`P0-A`, `P0-B`, `P0-C`) erano **già presenti** al commit `v1.0.16-beta+504990` (`7c891a99`) e prima di esso. Nota importante: la build CUDA su Windows usa `AIVEXUS_WINDOWS_CUDA_QA=true` (flag compile-time); le build senza questo flag ignorano `runtime-cuda` e usano Vulkan o CPU!

### 3.4 Confronto con AIVEXUS VoiceBridge

- **Stato verifica:** Il codice sorgente di **AIVEXUS VoiceBridge** non è presente in questo repository né nel filesystem locale accessibile su questa macchina. Non è quindi possibile effettuare un confronto tecnico verificato.

---

## 4. Misurazioni raccolte (stato attuale al commit `ce15c050`)

> **Distinzione metodologica:** Tutte le misurazioni reali eseguite finora riguardano **Windows 11 Home (20 core, NVIDIA GeForce RTX 4060 Laptop 8 GB)** tramite suite di test automatici Flutter e micro-benchmark Dart VM. **Nessun collaudo su hardware reale** è stato eseguito in questa sessione per modelli GGUF caricati, Android (S24 FE), Windows 7, Windows 8.1 o macOS.

| Metrica | Windows 11 (reale - questa sessione) | Windows 7 | Windows 8.1 | Android (S24 FE) | macOS |
|---|---|---|---|---|---|
| **Unit test core runtime** | **PASS** (`57 passed, 5 skipped` su 5 file test runtime) | Non collaudato | Non collaudato | Non collaudato | Non collaudato |
| **Logging sync (`P0-B`, 500 ev.)** | **Misurato (bench Dart):** `18.212 ms` (`36,42 ms/ev`) vs `482 ms` batched (`0,96 ms/ev`) | Non collaudato | Non collaudato | Non collaudato | Non collaudato |
| **Embedding `embedText` (`PERF-02`)** | **Misurato (bench Dart):** `1,24 ms` (500 ch), `1,90 ms` (4000 ch) | Non collaudato | Non collaudato | Non collaudato | Non collaudato |
| **Semantic scan 4000x192 (`PERF-01`)** | **Misurato (bench Dart):** `183 ms` (solo jsonDecode + cosine) | Non collaudato | Non collaudato | Non collaudato | Non collaudato |
| **Tempo avvio app** | Non misurato (nessuna app buildata/avviata) | Non collaudato | Non collaudato | Non collaudato | Non collaudato |
| **Caricamento modello / TTFT / TPS** | Non misurato (nessun `.gguf` / `llama-server.exe` nel checkout) | Non collaudato | Non collaudato | Non collaudato | Non collaudato |
| **RAM / VRAM reale in inferenza** | GPU rilevata: RTX 4060 Laptop 8188 MiB (7957 MiB free) | Non collaudato | Non collaudato | Non collaudato | Non collaudato |

---

## 5. Piano di intervento consigliato (senza modifiche premature)

1. **Fase 1 — Fix mirati ad altissimo ROI e basso rischio:**
   - **P0-A:** Propagare `loadLocalModelSelectionMode` e `loadAvailableLocalModels` attraverso `DirectiveAwareInferenceService` e `CloudRoutingBootstrap` (mantenendo `cloudOnly` isolato).
   - **P0-B:** Introdurre scrittura batched asincrona per gli eventi ordinari in `RuntimeCrashLogSink`, mantenendo `writeAsStringSync(flush: true)` per i soli eventi critici/pre-FFI, e ammortizzare `lengthSync()`.
   - **BUG-01 / BUG-06:** `await` su `prefs.setString` in `_resolveNodeId` + `Uuid().v4()` per nuove installazioni.
2. **Fase 2 — Concorrenza e baseline hardware:**
   - **P0-C:** Passare da cancellazione globale in `RuntimeSessionManager` a tracking per `sessionId`, introducendo una coda asincrona su `ResidentCompletionRuntime` per evitare `ResidentRuntimeBusy`.
   - Raccogliere la baseline reale (TTFT, TPS, RAM, VRAM, startup) su Windows 11 (CUDA/Vulkan/CPU) e Samsung S24 FE (Android FFI) **prima** di qualsiasi refactoring strutturale di `InferenceService`.
3. **Fase 3 — Ottimizzazioni verificate:**
   - Valutare `PERF-02` (`compute()` solo sopra una soglia minima di testo, es. >2000 char, per evitare l'overhead di spawn/serializzazione su messaggi brevi), `PERF-01` (cache vettori decodificati in RAM per workspace) e SQLite WAL **solo** dopo verifica di compatibilità su Windows 7 / Android / macOS.
