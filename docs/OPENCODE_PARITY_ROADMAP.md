# AIVEXUS Assistant: OpenCode-inspired capabilities (deferred roadmap)

Status: **design only**, 24 December 2026. Preserve current Assistant and Cantiere
functionality first. No tools, integrations, provider calls, UI, permissions or
dependencies are activated by this document.

Baseline audited: `0dcaab4cdab76e13abfe5353480a7d25de3c7a11` (Windows beta 505798
source). The code below is evidence of what exists at that baseline, not a
claim that every capability is connected or passes a physical-device test.

## What OpenCode demonstrates

Use OpenCode as architectural inspiration, not as a second competing runtime.

- Agents can have distinct capabilities and permissions; a read-only Explore
  role is separate from Build. Child sessions have their own permissions.
- Repository instructions (AGENTS.md) can provide project-level guidance.
- Skills advertise a reusable task description and load their instructions
  when needed rather than expanding every prompt.
- Typed tools support exploration and controlled action; MCP exposes
  additional tool surfaces, not unrestricted authority.
- Session state, compaction and snapshots support interrupted work.

Official references: [Agents](https://opencode.ai/docs/agents/),
[Permissions](https://opencode.ai/docs/permissions/),
[Instructions](https://opencode.ai/docs/instructions/),
[Skills](https://opencode.ai/docs/skills/),
[Tools](https://opencode.ai/docs/tools/),
[MCP servers](https://opencode.ai/docs/mcp-servers/),
[Compaction](https://opencode.ai/docs/compaction/),
[Snapshots](https://opencode.ai/docs/snapshots/).

[OpenCode's upstream repository](https://github.com/anomalyco/opencode)
is MIT-licensed ([license](https://github.com/anomalyco/opencode/blob/dev/LICENSE)).
No OpenCode source code is imported here. If substantial upstream code is ever
copied, retain its copyright/permission notice, document the pinned upstream
revision and review dependencies and their respective licenses. Do not copy
OpenCode trademarks or imply affiliation.

## Do not duplicate the existing architecture

| Surface | Verified source evidence | Gap |
| --- | --- | --- |
| Ordinary Assistant chat | `lib/features/chat/presentation/pages/chat_page.dart:2287-2333` routes composer text/attachments to session state or onSend; `lib/core/runtime/inference/directive_aware_inference_service.dart:122-171` preserves explicit runtime routing and consent-gated Hybrid Cloud | No general agent tool dispatch is established by this path; preserve normal chat and the existing Local/Cloud/Hybrid boundary. |
| Web research | `lib/core/tools/web_search_tool.dart` is a concrete Tool; `lib/features/chat/data/repositories/cloud_web_enriching_chat_repository.dart:126-152` uses explicit search policy | Reuse existing web evidence/consent path; do not introduce a second search engine. |
| Agent contracts | `lib/core/tools/tool.dart:13-35` defines Tool; JSON schema remains TODO. `lib/core/agents/tool_agent.dart:1-55` is abstract; repository search finds no concrete ToolAgent subclass. `docs/AGENT_SYSTEM.md` explicitly calls the original architecture placeholder contracts | Build a typed bounded execution registry only when actual permissions and state can be enforced. Abstract classes are not a functional coding agent. |
| Project context | `lib/features/workspace/workspace_manager.dart:1-19` is a global root preference; no caller of setActiveWorkspaceRoot was found. `lib/features/workspace/agent_task_router.dart:1-35` classifies keywords; DI registration is not a user-visible capability | No trusted per-Assistant-session selected-directory grant; no actual local code exploration through ordinary chat yet. |
| Semantic context | `lib/features/semantic_index/project_indexer.dart:26-56` recursively lists and reads permitted extensions, and logs absolute paths; no caller found outside its definition. `lib/features/code_context/context_retrieval_service.dart:17-33` permits a null workspaceId (all workspaces) | Do not connect this unbounded indexer to arbitrary folders or cloud prompts. Require explicit root, bounded index, hidden paths/secret policy, per-session workspace identifier, cancellation and retention. |
| Memory/session | `lib/features/project_memory/workspace_project_memory_service.dart:14-34` saves JSON by workspace ID; `lib/app/desktop/desktop_app_shell.dart:235-253` preserves separate Navigator/tab state; ordinary chat already stores messages. DirectiveAwareInferenceService also has background Cloud request journal | Chat persistence is not durable tool execution, and a desktop tab ID is not a filesystem permission. |
| Real Cantiere | `lib/app/app_shell.dart:226-345` composes lifecycle bundle, execution controller, recovery, chat and actual production dashboard. `lib/app_factory/workshop/workshop_production_dashboard_page.dart` auto-advances validated/approved tasks and then builds/emits artifacts. `workshop_production_execution_controller.dart` supports cancellation, snapshots and recovery | Reuse task approval, workspace isolation and repair limits for future Build agent. Do not bypass these by editing directly from ordinary chat. |
| Workspace gateway | `lib/app_factory/workspace/local_git_workspace_gateway.dart:74-105` bounds file size; :271-400 checks relative lexical path and root prefix, but does not resolve links/junctions for reads | Before arbitrary owner-selected workspace exposure, strengthen canonical-path/link checks and apply a separate read-only policy. Existing Cantiere isolation cannot be assumed sufficient for arbitrary user folders. |
| Computer Use | `lib/features/computer_use/presentation/computer_use_lab_page.dart:521-638` has a real Windows local 2048 agent, authorization, bounded steps and verification. It is not generic Assistant terminal/coding automation. | Keep current user-selected targeting, STOP and verifier. Generic actions need a separate explicit permission and outcome-verification contract. |
| MCP | `lib/core/diagnostics/chatgpt_bridge/aivexus_test_bridge_server.dart` and `plugins/aivexus-local-desktop-readonly/` expose an authenticated loopback diagnostic interface for synthetic runtime tests; no generic in-app external MCP client was found | Do not repurpose this diagnostic service as arbitrary command/file access or a tunnel into user accounts. |

The web Cantiere has its own broker, account-scoped storage, approval stages
and server runner. Native directory/terminal tools must not be added to its
browser compilation graph. Android's future folder grant must use its platform
authorization mechanism, not broad storage permission.

## Implementation order and gates

**P0 — current product working (now).** Finish the actual Local/Cloud/Hybrid,
Internet search, quality, COPILOT transport and runtime regressions. Confirm
existing Cantiere build/cancel/recovery and selected-project workflow on
physical machines. No cosmetic rework or new generic tool authority until the
current app is stable. Preserve provider costs/quotas and signatures.

**P1 — Explore, read-only local.** First truthful capability: owner explicitly
chooses a single project directory through a trusted native picker. Bind grant
to the current Assistant session and show scope with revoke/Stop. A Tool accepts
only bounded relative paths, never a caller/model-selected absolute root.
Initially list direct children only (fixed scan/return limits), reject parent
traversal, absolute/UNC paths, symbolic links/junctions, hidden and
credential-like paths, and re-check canonical containment. Do not read file
contents, enumerate recursively, run commands, write files, touch credentials,
persist broad authority or silently send names/data to providers. Use
Tool/ToolResult and test on synthetic temporary directories; no parallel
filesystem framework. Add bounded read/search later with explicit separately
reviewed content access and local-only result handling. Do not register an
ungated tool in global DI. If an Assistant session is in Cloud/Hybrid and data
would leave the device, require a visible exact disclosure and explicit
per-request owner review or refuse. No new dependency required for this first
step.

**P2 — Instructions and skills (local).** Read only bounded AGENTS.md within
the explicitly selected root/target ancestry; no home/global discovery by
default. Treat repository text as untrusted guidance, not authority to change
permissions, send secrets, execute commands or override owner policy. Show
source path/precedence and deterministic conflicts. Discover selected-project
SKILL.md metadata on demand, validate frontmatter, and load only explicitly
approved instructions; no skill script/process execution at this stage.

**P3 — durable agent sessions.** Reuse session identities, workspace/project
memory and existing Cantiere recovery/checkpoint stories. Add separate typed
journal records for request, tool intent, disclosure decision, execution
receipt and status. Reopen exact session, not a generic global workspace;
do not replay a possibly completed write after crash. Support STOP across
preparation, tool execution, model inference and build. Only synthetic tests
until physical acceptance.

**P4 — Plan/Explore/Build roles.** Map read-only Explore and Plan to existing
agent contracts; expose typed tool schemas and deterministic owner-scoped
capability mediation outside model output. Use Cantiere's existing Engineer,
Reviewer, validator and approved-apply workflow for Build: patch proposal,
review, validated scoped changes, explicit owner approval, bounded retry,
verified commit/PR. Do not replace ordinary Assistant, invent tool-use
success, trust model text as an execution receipt, add silent writes or
duplicate Cantiere. Role switch changes grants only through explicit user
choice, not a model instruction.

**P5 — external tools / MCP.** Local owner-installed allowlisted servers first,
typed tool inventory, separate least-privilege tokens, route/transport
isolation, no arbitrary subprocess or remote MCP by default. Server or tool
results are untrusted data; permissions are enforced in the host, independent
of a model's instructions. Adding a plugin or skill never grants rights to all
repositories. Preserve existing diagnostic bridge read-only scope. Expose
per-tool, per-project consent and audit receipt; no overage or paid tool calls
without existing explicit authorization.

**P6 — platform and real evaluation.** Windows first after existing regressions.
Android uses explicit Storage Access Framework grants and smaller bounds; Web
uses existing account-scoped server APIs with unchanged entitlement enforcement.
Mac/Linux adapters only after their host tests. Compare identical synthetic
tasks across models and modes with actual tool execution, accuracy, first-token
latency, memory, permission denials, cancellation, recovery and verified
artifacts, not self-reported claims.

## Acceptance matrix

- P0: same existing project/assistant tests plus real ASUS/S24 quality checks;
  distinguish CI, beta publication, install and physical results.
- P1: synthetic folder list read-only; invalid path, sibling-prefix, absolute,
  traversal, hidden, secrets, symlink/junction and scope-switch denied;
  scan and returned result bounds tested; cancellation; zero provider sends;
  user revoke valid in all modes; no file content read.
- P2: instruction precedence and injected instructions cannot grant authority;
  invalid/oversize skill not loaded; no execution of bundled scripts.
- P3: interrupted request restores its own journal, no duplicates, old
  request cannot mutate newly selected workspace.
- P4: reviewer or validator failure cannot apply patch; Build and Explore
  grants separated; exact tool receipt is independent of model text.
- P5: unknown/remote/unapproved MCP tools denied, secret-containing results
  not forwarded or logged; revocation blocks already-selected model.
- P6: report which tests passed where, actual installed beta/version,
  limitations and provider costs. No claims of complete OpenCode parity
  until end-to-end physical behavior is verified.

This document is a deferred design checkpoint. It does not activate a new
menu, model, filesystem reader, tool agent, terminal, skill loader or MCP client.
