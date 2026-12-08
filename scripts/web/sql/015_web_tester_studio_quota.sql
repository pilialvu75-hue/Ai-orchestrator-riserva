CREATE TABLE web_tester_image_usage (
  quota_day TEXT PRIMARY KEY NOT NULL,
  used INTEGER NOT NULL CHECK(used BETWEEN 1 AND 10)
);
ALTER TABLE web_cad_jobs ADD COLUMN tester_quota_day TEXT;
CREATE INDEX web_cad_tester_quota_day ON web_cad_jobs(tester_quota_day)
  WHERE tester_quota_day IS NOT NULL;
