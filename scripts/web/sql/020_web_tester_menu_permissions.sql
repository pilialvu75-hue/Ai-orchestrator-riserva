-- Receipt is counts only, captured and verified within the migration transaction.
CREATE TABLE web_tester_menu_020_receipt (
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  cutoff INTEGER NOT NULL,
  legacy_invites INTEGER NOT NULL CHECK(legacy_invites>=0),
  legacy_grants INTEGER NOT NULL CHECK(legacy_grants>=0),
  legacy_image_usage INTEGER NOT NULL CHECK(legacy_image_usage>=0),
  legacy_image_failures INTEGER NOT NULL CHECK(legacy_image_failures>=0),
  legacy_cad_usage INTEGER NOT NULL CHECK(legacy_cad_usage>=0),
  verified INTEGER NOT NULL DEFAULT 0 CHECK(verified IN (0,1))
);
INSERT INTO web_tester_menu_020_receipt(singleton,cutoff,legacy_invites,legacy_grants,
  legacy_image_usage,legacy_image_failures,legacy_cad_usage)
  SELECT 1,unixepoch(),(SELECT COUNT(*) FROM web_client_invitations),
    (SELECT COUNT(*) FROM web_tester_studio_grants),
    (SELECT COUNT(*) FROM web_tester_image_usage),
    (SELECT COUNT(*) FROM web_tester_image_failures),
    (SELECT COUNT(*) FROM web_cad_jobs WHERE tester_quota_day IS NOT NULL);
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

-- A failed check violates the receipt constraint and aborts this file. No
-- legacy record, grant or usage counter is changed by the 020 migration.
UPDATE web_tester_menu_020_receipt SET verified=CASE WHEN
  legacy_invites=(SELECT COUNT(*) FROM web_client_invitations)
  AND legacy_grants=(SELECT COUNT(*) FROM web_tester_studio_grants)
  AND legacy_image_usage=(SELECT COUNT(*) FROM web_tester_image_usage)
  AND legacy_image_failures=(SELECT COUNT(*) FROM web_tester_image_failures)
  AND legacy_cad_usage=(SELECT COUNT(*) FROM web_cad_jobs WHERE tester_quota_day IS NOT NULL)
  AND NOT EXISTS(SELECT 1 FROM web_tester_profile_invitations)
  AND NOT EXISTS(SELECT 1 FROM web_tester_legacy_comic_grants)
  AND NOT EXISTS(SELECT 1 FROM web_tester_comic_usage)
THEN 1 ELSE 2 END;
