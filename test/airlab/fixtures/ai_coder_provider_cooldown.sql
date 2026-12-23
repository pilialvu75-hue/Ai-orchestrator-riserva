-- Offline test schema only. Intentionally outside scripts/web/sql; never a production migration.
CREATE TABLE ai_coder_cooldown_clock (
  id INTEGER PRIMARY KEY CHECK(id=1),
  watermark INTEGER NOT NULL CHECK(watermark BETWEEN 1 AND 253402297199)
);
-- Explicit commissioning initializes the singleton with trusted server UTC.
CREATE TRIGGER ai_coder_cooldown_clock_no_rollback
BEFORE UPDATE ON ai_coder_cooldown_clock WHEN NEW.watermark < OLD.watermark
BEGIN SELECT RAISE(ABORT,'clock rollback'); END;

CREATE TABLE ai_coder_provider_cooldowns (
  provider TEXT PRIMARY KEY CHECK(provider IN ('copilot','gemini','nvidia-kimi','nvidia-nemotron','openrouter-nemotron','openrouter-particle','openrouter-flint','groq-gpt-oss-120b','groq-qwen-27b','groq-gpt-oss-20b')),
  status TEXT NOT NULL CHECK(status IN ('rate_limited','temporary')),
  observed INTEGER NOT NULL CHECK(observed BETWEEN 1 AND 253402297199),
  expires INTEGER NOT NULL,
  CHECK(expires-observed BETWEEN CASE status WHEN 'rate_limited' THEN 300 ELSE 60 END AND 3600)
);
CREATE TABLE ai_coder_cooldown_receipts (
  digest TEXT PRIMARY KEY CHECK(length(digest)=64 AND digest NOT GLOB '*[^0-9a-f]*'),
  provider TEXT NOT NULL CHECK(provider IN ('copilot','gemini','nvidia-kimi','nvidia-nemotron','openrouter-nemotron','openrouter-particle','openrouter-flint','groq-gpt-oss-120b','groq-qwen-27b','groq-gpt-oss-20b')),
  status TEXT NOT NULL CHECK(status IN ('ready','rate_limited','temporary')),
  ttl INTEGER NOT NULL CHECK((status='ready' AND ttl=0) OR (status='temporary' AND ttl BETWEEN 60 AND 3600) OR (status='rate_limited' AND ttl BETWEEN 300 AND 3600)),
  observed INTEGER NOT NULL CHECK(observed BETWEEN 1 AND 253402297199),
  token_expires INTEGER NOT NULL CHECK(token_expires > observed AND token_expires-observed <= 600)
);
-- Only newly inserted receipts can extend state. Duplicate JWT identities do not
-- re-run this trigger; a late response never clears or shortens an existing TTL.
CREATE TRIGGER ai_coder_cooldown_apply_once
AFTER INSERT ON ai_coder_cooldown_receipts WHEN NEW.status != 'ready'
BEGIN
  INSERT INTO ai_coder_provider_cooldowns(provider,status,observed,expires)
  VALUES(NEW.provider,NEW.status,NEW.observed,NEW.observed+NEW.ttl)
  ON CONFLICT(provider) DO UPDATE SET
    status=excluded.status, observed=excluded.observed, expires=excluded.expires
  WHERE excluded.expires > ai_coder_provider_cooldowns.expires;
END;
