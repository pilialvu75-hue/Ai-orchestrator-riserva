# Craft Anything audit intake

Original AIVEXUS baseline: 47115a8b249fa4ad852df1d48ac5f125e323d09a (PR #1358). Reapplied to main 416437b23dbd7993a076b772119cd48148980d93 (Image Studio merge) without overwriting subsequent changes.
Upstream inspected: [Craft Anything README](https://github.com/storytold/craft-anything/blob/5eb87e3054d17131b8433beebda273595a3c7a78/README.md), [evidence schema](https://github.com/storytold/craft-anything/blob/5eb87e3054d17131b8433beebda273595a3c7a78/crates/evidence/src/lib.rs), [bundle export](https://github.com/storytold/craft-anything/blob/5eb87e3054d17131b8433beebda273595a3c7a78/crates/engine/src/tools/session_tools.rs).
Upstream workspace declares MIT OR Apache-2.0, early alpha, Rust 1.97 and pinned craft-libs git dependencies. This change is an original Dart adapter for the documented JSON format, not a vendored upstream implementation.

## Scope

The intake inspects bytes supplied by a caller and returns counts of external claims (observed/derived/inferred, incomplete coverage, limitations and unresolved-or-other unknown entries). It does not retain source text, identifiers or target contents; it does not invoke subprocesses, network, inference, or apply changes. It does not verify upstream canonical evidence hashes or provenance. Even an apparently complete export cannot certify a build. The Cantiere drawer now offers Audit Craft Anything: an explicit JSON file picker and local counts-only viewer. No model defaults, HYBRID, existing MCP bridge, Computer Use or release workflows change. The picker rejects files exceeding 2 MiB and platforms without readable streams; the viewer clears prior counts on a new selection, cancellation or error. Widget tests use injected loaders; native picker acceptance and real upstream exports remain unverified.

## Next validation gates

- Run the targeted Flutter test and existing Workshop suites; run platform regression and ordinary signed beta builds.
- Obtain real evidence bundles from owned Android and Windows builds with known artifact digests. Check the actual installed Craft CLI version, bounded input behavior, and upstream hash verification against fixtures.
- Use existing Workshop verification/build/repair and Library intake boundaries rather than a parallel pipeline. Do not equate reported confidence or a binary difference with a verified regression.
- Evaluate the read-only CLI/MCP tools core_target_triage, core_archives_compare, core_evidence_exports_compare and app_builds_line_up separately, with explicit executable provenance, time/output limits and platform gating. No arbitrary command or AI tool forwarding.
- For Assistant reuse, expose only verified, scoped facts via existing tool boundaries; never send raw external evidence as instructions. No automatic provider calls.
- No new Rust dependency on legacy Windows, Android or other app targets until compatibility, licenses and transitive dependencies are reviewed. Keep unsupported tools unavailable.
- Do not advertise integration or ship a new ordinary beta until tests, artifact signing and real compatibility evidence meet existing release gates.

## CI checkpoint

PR #1361: seven of nine workflows passed, including Cantiere First App APK. Assistant Android Source Validation failed during sqlite3 native asset building; Windows release failed during build_hooks native asset generation. Windows unit tests passed. These failures are not yet proven to be unrelated to the candidate. Main advanced 51 commits; re-run all relevant gates on the new baseline. Do not waive failures or publish an unverified ordinary beta.

## Native comparison and repair replacement

The existing Craft CLI is now used directly on supported desktop hosts for `core_evidence_exports_compare` (upstream [implementation](https://github.com/storytold/craft-anything/blob/5eb87e3054d17131b8433beebda273595a3c7a78/crates/engine/src/tools/compare_tools.rs) and [CLI](https://github.com/storytold/craft-anything/blob/5eb87e3054d17131b8433beebda273595a3c7a78/apps/craft-anything-cli/src/main.rs)). The user explicitly selects the installed trusted CLI and two v1 JSON files. AIVEXUS validates bounded snapshots (2 MiB / 2000 records per export), invokes only the fixed comparison command, without shell or --allow-run, with a limited inherited environment, 45-second output/exit deadline and capped stdout/stderr (4 MiB each). The result projects only validated aggregate counts; it never certifies builds or starts AI repair. Temporary copies are removed on a best-effort basis. The CLI is trusted external executable code; it may load its own settings and plugins, so this is not an OS sandbox or a guarantee of no external traffic. It is not started at app launch or on mobile/web. No upstream Rust code, additional packages, models or installer changes. The existing JSON viewer remains usable without the CLI.

The existing WorkshopBuildRepairPlanner classification is replaced in place: only terminal failures whose nonempty error list consists entirely of recognized project codes can authorize source repair; success with nonzero exit is contradictory. This follows the upstream typed-error distinction, while preserving existing project-specific codes and successful repair paths. Mixed infrastructure/project failures and nonterminal results no longer waste inference. This is an AIVEXUS correction inspired by Craft, not a port of its Rust error module. Unit tests cover the changed policy and comparison JSON protocol; genuine native CLI and resource measurements on Windows/Linux/macOS are still required. No claim of platform parity or release readiness.
