# Official Copilot Android backend — offline-only contract

Status: draft, no route mounted, no server started, no app code changed.
The observed direct HTTP 400 still needs a supported transport. This is a
narrow text-only contract, not a released chat feature.

## Reuse and separation

The Windows developer draft #1498 already contains a pinned official SDK
stdio isolation policy. The portable host here adapts that policy independently
and deliberately does not modify the Windows draft or current Flutter app.
When both are reviewed and qualified, factor the common text-session policy
without changing the qualified Windows entry point.

- `scripts/dev/copilot_sdk_backend_host.mjs`: injected pinned
  `@microsoft/copilot-sdk@2.0.16` loader and owned-directory allocator, exact
  native Copilot model catalog, one explicit text request, no tools/skills/MCP/
  repo hooks/autonomous continuation, deny permission callbacks, no ambient
  credentials, bounded timeout and cleanup. Does not install/import the real
  SDK automatically. The future host must independently verify package
  integrity, runtime binary, operating system, and isolated directories.
- `scripts/dev/copilot_sdk_backend_contract.mjs`: in-memory owner/session
  contract, disabled by default, verified app session and rechecked official
  user OAuth, explicit budget approval/no-overage proof, one in-flight request
  per owner, idempotency digest, short lifetime and bounded per-session receipts.
  Unverified SDK cleanup quarantines that owner in this process; never retry it.
  Unknown or expired auth fails before SDK use. No HTTP listener, real OAuth
  endpoint, secret storage, production configuration or network call.
- `scripts/dev/copilot_sdk_backend_contract.test.mjs`: synthetic injected
  SDK, fake OAuth and budget/clock. No actual provider requests.

In-memory storage is only suitable for a disposable offline test. Before a
real host, implement durable owner-bound receipt reservation and tombstones
(use an atomic unique owner/session/request key; never reissue a timed-out
or already reserved turn). Do not persist private prompts or provider tokens
in logs, traces, receipts or ordinary application storage. Keep retained
answer access bound to the authenticated user and expiration. A host failure
must fail closed; an in-memory receipt does not prove restart-safe idempotency.

## App-facing flow (future, not mounted)

1. Android opens an official GitHub OAuth/GitHub App authorization in the
   system browser. The trusted backend verifies state, callbacks, identity,
   expiry and revocation and performs the server-side exchange. Use a
   one-time app-bound code/challenge; the native app receives only its own
   short-lived, audience-bound app session (secure platform storage), never
   a GitHub access token, PAT, client secret, service credential or raw CLI
   connection. Never trust a user-supplied owner ID. Separate explicit user
   sign-in and inference consent from any Cantiere/CodeRabbit permissions.
2. Model discovery calls the official authenticated SDK catalog. Exact,
   uniquely listed Copilot conversation models with recognized limits only:
   no hard-coded retired model IDs, no aliases, BYOK or utility model. Do not
   map authorization failure to a model list or claim catalog proves inference.
3. One text-only request with requestId, exact model, text, maxOutputTokens.
   No attachments, workspace content, tool requests, history covertly appended,
   or fallback. Do not enable the normal-chat route before qualifying the
   existing structured conversation behavior; the first real controlled
   verification is a single explicit user turn, then a second distinct turn
   with the required conversation/session policy. No silently dropped context.
4. Existing `AiRepositoryImpl` and `CopilotDataSource` are concrete legacy
   direct adapters; actual Flutter transport choice, DI, dynamic model picker
   and secure sign-in UI must be separate, reviewed opt-in work. Never route
   a failed official request back to the undocumented endpoint or another
   provider without the user's explicit configured routing policy. This draft
   does not change or disable any existing app route.

## Cost and security prerequisites

The pinned SDK's experimental `inference.capabilities.limits.max_output_tokens`
setting is forwarded by its typed RPC; the mock tests check a cap not larger
than request, budget grant, or catalog. `execution.maxToolTurns=1`,
`execution.limits.maxAiCredits` and the per-message turn limit are provided.
This is **not proof** of an upstream hard token cap, and the SDK credit limit is
explicitly soft: one call may exceed it before the next is blocked. No
temperature compatibility is asserted. Do not enable a live route until the
account-side no-overage budget (or an independently verified equivalent hard
stop) and the desired request limits are qualified with the owner. Do not
change any existing spending setting, infer a permission from a token prefix,
or use a shared service token.

The current Cloudflare Pages/Functions application is a Workers HTTP broker,
not an OS capable of running the pinned headless CLI. Cloudflare Containers
are a paid-plan option, not authorized here. The published Copilot CLI
v1.0.129 platform artifacts do not contain a documented Android runtime.
No existing always-on compatible host has been verified. A separate, already
authorized owner-controlled Linux host/private authenticated network would
be necessary; do not expose the ASUS or a raw CLI TCP listener. No live
host, package download/install, deployment, account login or cost change is
performed by this draft.

Official sources:
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/backend-services
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/multi-tenancy
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/in-process-runtime
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/features/session-limits
- https://github.com/microsoft/copilot-sdk/blob/v2.0.16/nodejs/src/types.ts
- https://github.com/microsoft/copilot-sdk/blob/v2.0.16/nodejs/src/generated/rpc.ts
- https://github.com/github/copilot-cli/releases/tag/v1.0.129
- https://developers.cloudflare.com/containers/platform/pricing/

Run the offline contract tests with:
```sh
node --test scripts/dev/copilot_sdk_backend_contract.test.mjs
```
