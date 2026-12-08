CREATE TABLE web_tester_image_usage (
  quota_day TEXT NOT NULL,
  subject TEXT NOT NULL,
  request_id TEXT NOT NULL,
  PRIMARY KEY (subject, request_id)
);
CREATE INDEX web_tester_image_quota_day ON web_tester_image_usage(quota_day);
ALTER TABLE web_cad_jobs ADD COLUMN tester_quota_day TEXT;
CREATE INDEX web_cad_tester_quota_day ON web_cad_jobs(tester_quota_day)
  WHERE tester_quota_day IS NOT NULL;

CREATE TABLE web_tester_studio_pilot (
  singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
  invitation_id TEXT NOT NULL
);
