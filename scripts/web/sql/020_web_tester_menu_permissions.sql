-- Modern tester profiles have their own membership table. Legacy binaries
-- MUST NOT see these as accepted ordinary customers, even on rollback.
-- No existing invitation, grant or usage row is modified.
CREATE TABLE web_tester_profile_invitations (
  invitation_id TEXT PRIMARY KEY CHECK(length(invitation_id) = 36),
  owner_subject TEXT NOT NULL,
  recipient_email TEXT NOT NULL CHECK(length(recipient_email) BETWEEN 5 AND 254),
  customer_subject TEXT,
  status TEXT NOT NULL CHECK(status IN ('pending', 'accepted', 'revoked')),
  created_at INTEGER NOT NULL DEFAULT (unixepoch()),
  expires_at INTEGER NOT NULL, -- pending link only; acceptance does not expire
  accepted_at INTEGER,
  last_seen_at INTEGER,
  tester_menu_mask INTEGER NOT NULL CHECK(typeof(tester_menu_mask)='integer'
    AND tester_menu_mask BETWEEN 0 AND 31),
  CHECK(expires_at > created_at),
  CHECK((status='pending' AND customer_subject IS NULL AND accepted_at IS NULL)
    OR (status='accepted' AND customer_subject IS NOT NULL AND accepted_at IS NOT NULL)
    OR status='revoked')
);
CREATE INDEX web_tester_profiles_owner ON web_tester_profile_invitations(owner_subject,created_at DESC);
CREATE INDEX web_tester_profiles_active ON web_tester_profile_invitations(customer_subject,recipient_email,status);

-- After this cutover all newly issued invites must be modern tester
-- profiles. Existing legacy pending/accepted rows remain untouched.
-- A downgraded legacy UI cannot issue a new ordinary customer invitation.
CREATE TRIGGER web_tester_profile_no_legacy_insert
 BEFORE INSERT ON web_client_invitations
 BEGIN SELECT RAISE(ABORT,'tester_profiles_required'); END;
CREATE TRIGGER web_tester_profile_no_legacy_claim
 BEFORE UPDATE OF status ON web_client_invitations
 WHEN NEW.status='accepted' AND EXISTS (SELECT 1 FROM web_tester_profile_invitations p
   WHERE p.owner_subject=NEW.owner_subject AND p.recipient_email=NEW.recipient_email
   AND (p.status='accepted' OR (p.status='pending' AND p.expires_at>unixepoch())))
 BEGIN SELECT RAISE(ABORT,'tester_profile_conflict'); END;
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
