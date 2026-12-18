-- Dedicated owner-only ledger. Production application requires the protected
-- CAD budget migration operation. A missing ledger prevents inference.
CREATE TABLE IF NOT EXISTS web_cad_natural_owner_attempts (
  utc_day TEXT PRIMARY KEY NOT NULL,
  attempts INTEGER NOT NULL CHECK (attempts BETWEEN 1 AND 10)
);
