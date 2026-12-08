-- Wrangler applies this migration in one D1 transaction. Freeze one cutoff,
-- verify the exact transferred invitation set inside D1, and never expose IDs.
CREATE TABLE web_tester_studio_018_receipt (
  singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
  cutoff INTEGER NOT NULL,
  verified INTEGER NOT NULL DEFAULT 0 CHECK(verified IN (0, 1)),
  transferred INTEGER NOT NULL DEFAULT 0 CHECK(transferred IN (0, 1)),
  initial_image_usage INTEGER NOT NULL CHECK(initial_image_usage >= 0),
  initial_cad_usage INTEGER NOT NULL CHECK(initial_cad_usage >= 0)
);
INSERT INTO web_tester_studio_018_receipt(singleton, cutoff, initial_image_usage, initial_cad_usage)
  SELECT 1, unixepoch(), (SELECT COUNT(*) FROM web_tester_image_usage),
    (SELECT COUNT(*) FROM web_cad_jobs WHERE tester_quota_day IS NOT NULL);

CREATE TABLE web_tester_studio_grants (
  invitation_id TEXT PRIMARY KEY NOT NULL
);
INSERT INTO web_tester_studio_grants (invitation_id)
  SELECT p.invitation_id FROM web_tester_studio_pilot p
  JOIN web_client_invitations i ON i.invitation_id = p.invitation_id
  CROSS JOIN web_tester_studio_018_receipt a
  WHERE i.status = 'accepted' AND i.customer_subject IS NOT NULL AND i.expires_at > a.cutoff;

-- Abort the transaction if either direction of the set comparison differs.
UPDATE web_tester_studio_018_receipt SET verified = CASE WHEN NOT EXISTS (
  WITH expected AS (
    SELECT p.invitation_id FROM web_tester_studio_pilot p
    JOIN web_client_invitations i ON i.invitation_id = p.invitation_id
    CROSS JOIN web_tester_studio_018_receipt a
    WHERE i.status = 'accepted' AND i.customer_subject IS NOT NULL AND i.expires_at > a.cutoff
  ), missing AS (
    SELECT invitation_id FROM expected EXCEPT SELECT invitation_id FROM web_tester_studio_grants
  ), extra AS (
    SELECT invitation_id FROM web_tester_studio_grants EXCEPT SELECT invitation_id FROM expected
  )
  SELECT 1 FROM missing UNION ALL SELECT 1 FROM extra
)
  THEN 1 ELSE 2 END, transferred = (SELECT COUNT(*) FROM web_tester_studio_grants);

-- Prevent an old binary from regaining access on rollback. Leave quota ledgers
-- untouched: old per-subject attempts must survive both rollout and rollback.
DELETE FROM web_tester_studio_pilot;

CREATE INDEX web_tester_image_subject_quota_day ON web_tester_image_usage(subject, quota_day);
CREATE INDEX web_cad_tester_subject_quota_day ON web_cad_jobs(owner_subject, tester_quota_day)
  WHERE tester_quota_day IS NOT NULL;
