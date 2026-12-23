-- Offline-only qualification DB fixture, separate from all production migrations.
CREATE TABLE ai_coder_cooldown_qualification (
  phase TEXT PRIMARY KEY CHECK(phase IN ('write','read','expiry')),
  run_digest TEXT NOT NULL UNIQUE CHECK(length(run_digest)=64 AND run_digest NOT GLOB '*[^0-9a-f]*'),
  created INTEGER NOT NULL CHECK(created BETWEEN 1 AND 253402297199),
  status TEXT NOT NULL CHECK(status IN ('started','completed'))
);
