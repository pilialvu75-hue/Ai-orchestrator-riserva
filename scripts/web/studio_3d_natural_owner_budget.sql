-- Optional test/staging schema only. Not part of the production D1 migration
-- sequence. The disabled owner pilot cannot spend without this ledger.
CREATE TABLE IF NOT EXISTS web_cad_natural_owner_attempts (
  utc_day TEXT PRIMARY KEY NOT NULL,
  attempts INTEGER NOT NULL CHECK (attempts BETWEEN 1 AND 10)
);
