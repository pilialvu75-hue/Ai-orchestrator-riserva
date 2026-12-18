-- Apply before deploying the Pages code that reads this table.
CREATE TABLE IF NOT EXISTS web_tester_image_failures (
  subject TEXT NOT NULL,
  request_id TEXT NOT NULL,
  PRIMARY KEY (subject, request_id)
);
