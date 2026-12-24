# AI Orchestrator ↔ AIVEXUS AI Coder participant, offline qualification

Status: source/CI prototype, **not enabled in existing releases**. The first
qualified mode is LOCAL only; CLOUD and HYBRID are intentionally unsupported
until distinct owner consent, privacy and verified no-overage provider policy.
Do not describe synthetic tests as a successful physical paired installation.

The AIO build requires the separate explicit compile-time flag
`AIVEXUS_CODER_LOCAL_PARTICIPANT=true` (default false). A Windows owner opens
Settings → AI Coder — partecipante locale (test) and explicitly authorizes one
temporary session; the in-process server listens only on 127.0.0.1:47942.
The owner copies the independent 256-bit pairing key to the native Coder
client. It is not the diagnostics MCP bearer, not persisted, not logged and
cannot be restored after app exit. Owner revocation closes the listener and
requests cancellation, waiting for runtime cleanup. Coder must present an
explicit Send action for the exact owner-reviewed prompt and selected model;
do not infer authorization to disclose repository code, prior chat, documents
or credentials from an open session.

Authenticated native protocol (no browser Origin/CORS, no redirects, no LAN):
- GET /v1/participant/instance: protocol aio-participant-v1, instance identity,
  enabled_modes [local], unsupported_modes [cloud, hybrid], current model ID,
  max_prompt_chars 2048. Model paths are never returned.
- POST /v1/participant/requests: exact JSON keys request_id (16–80 characters
  from ASCII alphanumeric, underscore or hyphen), mode, prompt, expected_model_id.
  Local only; cloud/hybrid return 422 mode_not_enabled. One active request.
  Duplicate exact identity+payload reports prior status, changed payload 409;
  max 32 IDs for a pairing, no eviction/replay.
- GET /v1/participant/requests/{id}: exactly that request status/receipt.
- POST /v1/participant/requests/{id}/cancel: bodyless, cooperative Stop.
  No immediate completion claim; status remains cancel_requested until cleanup.
- Completed answer only; no partial answers, no raw error text, no logs or paths.
  All state and answer text are bounded and memory-only.

Production wiring uses the already registered Assistant InferenceService
with explicit localOnly, isOffline=true, allowWebSearchTool=false,
allowCloudProviderFailover=false, empty context, selected model identity and
path bound at execution, distinct pairing/request session, bounded 256 output
tokens. No ChatRepository, Workshop/Cantiere, external tools or custom service
deployment. A genuine paired device test remains mandatory before enabling a
release: confirm model identity and normal RAM admission, one user-approved
synthetic prompt, response, duplicate request, cancel+cleanup, revocation,
and denied Cloud/Hybrid. This does not establish a remote network or Android
bridge; those need a separately reviewed transport.
