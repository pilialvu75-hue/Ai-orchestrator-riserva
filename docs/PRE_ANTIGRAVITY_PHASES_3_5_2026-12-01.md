# Pre-Antigravity follow-up — phases 3–5

Baseline: beta 505240, main cddc195e800a919878402d7f047b271fab7a11e1.

## Phase 3 — historical Web routing and regression evidence

- Historical #375 (7c0cc3481a69586c2688dbc6683f9d104dcb2d2d): keyless ranked search with fallback. The tool returned search summaries without page reads; the Orchestrator nevertheless injected evidence and invoked inference.
- #889 (96f486152e9d7eebe40b5e3345af634dc82891ce) enforced explicit offline requests. This safety boundary is preserved.
- #1330, #1332 and #1333 added fresh-evidence gating, separately authorized public retrieval and optional parallel verification/revision. Current WebSearchTool reads up to two pages in parallel after search; revision may invoke a second inference. These are additional costs, not proof of the regression's original cause.
- Fixed concrete provider-lifetime gap: fallback must not start after revocation/cancellation or outer search deadline; each provider also receives its own timeout. Redacted errors remain generic. No new transport destinations, broader query admission, or consent bypass.
- Existing in-flight HTTP operations are not actively aborted by the Future timeout. The old model-free complex-question path has not been demonstrated from the selected historical commits. Need exact working device logs/build and a trace comparison.

## Phase 4 — CPU/RAM and metrics

- Diagnostic buffer uses FIFO eviction instead of shifting a list at capacity; revision changes even at 600 entries. GPU status cache keyed by revision; bounded recent-log snapshot.
- Explicit nonterminal Android token telemetry and exact numeric token evaluation use bounded batching. Critical/unknown markers keep synchronous flush. Routine-only batches no longer force a disk sync; power loss can discard unflushed progress. No critical crash logging removed.
- Chat-file retrieval scopes the SQLite query before the 4000-row cap and projects only ID/title/text/timestamp; the app retains its existing secondary scope checks. No schema migration. Already validated UTF-8 is reused rather than read twice.

## Phase 5 — remaining embedding work

- Local document index/query embedding uses serialized native compute, 16 chunks per batch, same 96-dimensional algorithm; database replacement remains transactional. Test compares persisted vectors with the historical calculation. The Web compute path does not provide a separate isolate.
- Workspace semantic scoring still scans up to 4000 vectors and decodes JSON. No approximate index or DB migration introduced without benchmark evidence.
- CI includes the regression suites; physical measurements remain required. Compare cold/warm first token, throughput, peak RAM/commit, log writes, query latency, UI responsiveness and exact retrieval results on ASUS and S24 FE. Windows 7/8.1 compatibility and real model memory require separate tests. Recurring upstream SQLite binary checksum issue is not repaired by bypassing integrity checks.
- Computer Use functionality unchanged. No Stable publication.
