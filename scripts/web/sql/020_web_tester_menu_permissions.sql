-- Additive, no existing invitation or usage row is modified.
-- NULL identifies a legacy invitation. A new accepted invitation keeps its
-- explicit mask until revocation; pending invite expires_at remains bounded.
ALTER TABLE web_client_invitations ADD COLUMN tester_menu_mask INTEGER
  CHECK(tester_menu_mask IS NULL OR (typeof(tester_menu_mask) = 'integer'
    AND tester_menu_mask BETWEEN 0 AND 31));

-- A separately authorized legacy tester can be added to comics without
-- changing their current image/CAD grant or expiration.
CREATE TABLE web_tester_legacy_comic_grants (
  invitation_id TEXT PRIMARY KEY NOT NULL
);
-- Keep paid/provider data and generated content out of the quota ledger.
-- Attempts count even if the provider fails, to bound actual dispatches.
CREATE TABLE web_tester_comic_usage (
  subject TEXT NOT NULL,
  request_id TEXT NOT NULL,
  quota_day TEXT NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('story','portrait','panel')),
  panel_count INTEGER NOT NULL DEFAULT 0 CHECK(panel_count BETWEEN 0 AND 8),
  story_ready INTEGER NOT NULL DEFAULT 0 CHECK(story_ready IN (0,1)),
  PRIMARY KEY(subject, request_id)
);
CREATE INDEX web_tester_comic_quota ON web_tester_comic_usage(quota_day, kind, subject);
