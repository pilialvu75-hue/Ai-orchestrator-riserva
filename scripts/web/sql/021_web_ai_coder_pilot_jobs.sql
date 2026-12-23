-- Source-only proposal for an isolated, owner-authorized AI Coder pilot journal.
-- No automatic migration or credential setup is registered by this file.
-- The production migration must be reviewed and applied separately to the
-- existing protected AIVEXUS_WEB_D1 binding, never to a public/preview DB.
CREATE TABLE IF NOT EXISTS web_ai_coder_pilot_jobs (
  owner_subject TEXT NOT NULL CHECK(length(owner_subject) BETWEEN 1 AND 256),
  request_id TEXT NOT NULL CHECK(length(request_id) = 36),
  job_id TEXT NOT NULL UNIQUE CHECK(length(job_id) = 36),
  task TEXT NOT NULL CHECK(task = 'synthetic-addition'),
  mode TEXT NOT NULL CHECK(mode IN ('savings','power')),
  expected_head_sha TEXT NOT NULL CHECK(length(expected_head_sha) = 40
    AND expected_head_sha NOT GLOB '*[^0-9a-f]*'),
  state TEXT NOT NULL CHECK(state IN ('dispatching','comment_submitted','review_required')),
  github_comment_id INTEGER UNIQUE CHECK(github_comment_id IS NULL OR github_comment_id > 0),
  created_at INTEGER NOT NULL DEFAULT (unixepoch()) CHECK(created_at > 0),
  outcome_at INTEGER CHECK(outcome_at IS NULL OR outcome_at >= created_at),
  PRIMARY KEY(owner_subject, request_id),
  CHECK(
    (state = 'dispatching' AND outcome_at IS NULL AND github_comment_id IS NULL) OR
    (state = 'comment_submitted' AND outcome_at IS NOT NULL AND github_comment_id IS NOT NULL) OR
    (state = 'review_required' AND outcome_at IS NOT NULL)
  )
);
CREATE INDEX IF NOT EXISTS web_ai_coder_pilot_owner_state
  ON web_ai_coder_pilot_jobs(owner_subject, state, created_at);
CREATE INDEX IF NOT EXISTS web_ai_coder_pilot_owner_time
  ON web_ai_coder_pilot_jobs(owner_subject, created_at);
