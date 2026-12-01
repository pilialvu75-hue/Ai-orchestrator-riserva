# Craft Anything audit intake

Baseline AIVEXUS: 47115a8b249fa4ad852df1d48ac5f125e323d09a (PR #1358).
Upstream inspected: [Craft Anything README](https://github.com/storytold/craft-anything/blob/5eb87e3054d17131b8433beebda273595a3c7a78/README.md), [evidence schema](https://github.com/storytold/craft-anything/blob/5eb87e3054d17131b8433beebda273595a3c7a78/crates/evidence/src/lib.rs), [bundle export](https://github.com/storytold/craft-anything/blob/5eb87e3054d17131b8433beebda273595a3c7a78/crates/engine/src/tools/session_tools.rs).
Upstream workspace declares MIT OR Apache-2.0, early alpha, Rust 1.97 and pinned craft-libs git dependencies. This change is an original Dart adapter for the documented JSON format, not a vendored upstream implementation.

## Scope

The intake inspects bytes supplied by a caller and returns counts of external claims (observed/derived/inferred, incomplete coverage, limitations and unresolved-or-other unknown entries). It does not retain source text, identifiers or target contents; it does not invoke subprocesses, network, inference, or apply changes. It does not verify upstream canonical evidence hashes or provenance. Even an apparently complete export cannot certify a build. No UI, model defaults, HYBRID, existing MCP bridge, Computer Use, or release workflows change.

## Next validation gates

- Run the targeted Flutter test and existing Workshop suites; run platform regression and ordinary signed beta builds.
- Obtain real evidence bundles from owned Android and Windows builds with known artifact digests. Check the actual installed Craft CLI version, bounded input behavior, and upstream hash verification against fixtures.
- Use existing Workshop verification/build/repair and Library intake boundaries rather than a parallel pipeline. Do not equate reported confidence or a binary difference with a verified regression.
- Evaluate the read-only CLI/MCP tools core_target_triage, core_archives_compare, core_evidence_exports_compare and app_builds_line_up separately, with explicit executable provenance, time/output limits and platform gating. No arbitrary command or AI tool forwarding.
- For Assistant reuse, expose only verified, scoped facts via existing tool boundaries; never send raw external evidence as instructions. No automatic provider calls.
- No new Rust dependency on legacy Windows, Android or other app targets until compatibility, licenses and transitive dependencies are reviewed. Keep unsupported tools unavailable.
- Do not advertise integration or ship a new ordinary beta until tests, artifact signing and real compatibility evidence meet existing release gates.
