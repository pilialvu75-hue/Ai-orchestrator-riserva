# Pre-Antigravity — stress and final source checks

Depends on #1358 (phase 3–5 follow-up). Keep Computer Use unchanged and publish only an owner-authorized coordinated beta after exact main CI.

## Additional fixes and regression suites

- RuntimeSessionManager rejects stale sessions, deduplicates repeated lease acquisition, and resolves completed waiters. Stress suite covers 20 bursts of 40 competing sessions with cancellation, abandonment, replacement and FIFO completion. This is a deterministic mocked ownership test, not a simultaneous GGUF device workload.
- ExpiringSearchCache limits retained UTF-16 text to 512 KiB as well as 64 entries and the existing 3-minute TTL. This is a text budget, not an exact Dart heap bound. Oversized responses are returned normally but not retained. Clock rollback expires affected entries.
- Local/Hybrid exact binary integer arithmetic uses the existing narrow parser before subscribing to a model stream. Cloud routing is unchanged; unsupported expressions still go through existing inference.
- A typed local model-unavailable terminal with no generated text may return up to two retrieved page excerpts, explicitly labeled as unsynthesized/unverified. This reuses the already authorized retrieval, not a new external request. Protected Hybrid still checks the Web lease. Other errors and snippet-only results are unchanged. Explicit Web intents that use the legacy base Orchestrator are not fully covered. This is not a general model-free semantic answering system.
- Exact semantic ranking uses a single SQLite snapshot with projected ID/vector rows and loads text/path metadata only for the top-K. Scope precedes the existing 4000-row cap. Ties use timestamp descending then ID ascending for deterministic candidate ordering. No schema migration or approximate index. JSON scoring still examines the selected candidate vectors and CPU gain is not measured; the read transaction may briefly serialize other database work.
- Stress test inserts 4000 SQLite rows, scores 2000 within one scope and checks exactly six returned winners with no vector column. Timing is recorded without flaky speed thresholds.

## Remaining acceptance

- Test on ASUS / S24 FE: model load and unload, concurrent conversation switching, LOCAL/HYBRID public question, no-model fallback, memory pressure, device cold/warm latency, throughput, peak RAM and GPU state, update and rollback.
- Compare exact previous working version and device logs before assigning the historical model-free Internet regression to a specific PR. The inspected June and September general Web routes used inference; direct shopping/link paths are narrower.
- SQLite 3.7.0 native download hash mismatches have occurred on Linux and macOS. Retain the expected hashes and retry the failed job; do not disable verification or silently substitute a system library. Root cause remains unconfirmed.
- Antigravity independent audit requires the user's local environment/credits; a green CI is not that audit.
