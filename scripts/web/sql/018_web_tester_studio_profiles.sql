-- Existing quota attempts must survive rollout. Migrate only the PILOT scope,
-- never customer access. A legacy deployment then fails closed on rollback.
CREATE TABLE web_tester_studio_grants (
  invitation_id TEXT PRIMARY KEY NOT NULL
);
INSERT INTO web_tester_studio_grants (invitation_id)
  SELECT p.invitation_id FROM web_tester_studio_pilot p
  JOIN web_client_invitations i ON i.invitation_id = p.invitation_id
  WHERE i.status = 'accepted' AND i.customer_subject IS NOT NULL AND i.expires_at > unixepoch();
DELETE FROM web_tester_studio_pilot;

CREATE INDEX web_tester_image_subject_quota_day ON web_tester_image_usage(subject, quota_day);
CREATE INDEX web_cad_tester_subject_quota_day ON web_cad_jobs(owner_subject, tester_quota_day)
  WHERE tester_quota_day IS NOT NULL;
