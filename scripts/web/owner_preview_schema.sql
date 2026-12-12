-- Schema only for the NEW empty owner preview D1. Never run on production.
CREATE TABLE web_project_approvals (
  owner_subject TEXT NOT NULL,
  project_id TEXT NOT NULL,
  product TEXT NOT NULL CHECK(product = 'aivexus-web'),
  status TEXT NOT NULL CHECK(status IN ('draft','proposal_ready','approved','revoked')),
  current_revision INTEGER NOT NULL CHECK(current_revision >= 1),
  approved_revision INTEGER,
  approved_spec_sha256 TEXT,
  approval_id TEXT,
  updated_at TEXT NOT NULL, proposal_spec_sha256 TEXT
  CHECK (
    proposal_spec_sha256 IS NULL OR (
      length(proposal_spec_sha256) = 64 AND
      proposal_spec_sha256 NOT GLOB '*[^0-9a-f]*'
    )
  ),
  PRIMARY KEY (owner_subject, project_id),
  CHECK (status != 'approved' OR
         (approved_revision = current_revision AND
          length(approved_spec_sha256) = 64 AND
          approval_id IS NOT NULL))
);

CREATE TABLE web_execution_reservations (
  idempotency_key TEXT PRIMARY KEY NOT NULL,
  product TEXT NOT NULL CHECK(product = 'aivexus-web'),
  owner_subject TEXT NOT NULL,
  project_id TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK(revision >= 1),
  approval_id TEXT NOT NULL,
  approved_spec_sha256 TEXT NOT NULL,
  execution_id TEXT NOT NULL UNIQUE,
  attempt_id TEXT NOT NULL UNIQUE,
  status TEXT NOT NULL DEFAULT 'reserved'
    CHECK(status IN ('reserved','running','review_required','failed','completed')),
  artifact_sha256 TEXT,
  created_at TEXT NOT NULL, journal_version INTEGER NOT NULL DEFAULT 0
  CHECK (journal_version >= 0), worker_token TEXT
  CHECK (worker_token IS NULL OR (
    length(worker_token) BETWEEN 16 AND 128 AND
    worker_token NOT GLOB '*[^a-zA-Z0-9_-]*'
  )), transition_at TEXT, artifact_storage_key TEXT, artifact_size_bytes INTEGER
  CHECK (artifact_size_bytes IS NULL OR artifact_size_bytes > 0), failure_kind TEXT
  CHECK (failure_kind IS NULL OR
    failure_kind IN ('preflight','build','test','storage','interrupted','reconciliation')),
  FOREIGN KEY (owner_subject, project_id)
    REFERENCES web_project_approvals(owner_subject, project_id)
);

CREATE INDEX web_execution_by_project
  ON web_execution_reservations(owner_subject, project_id, revision);

CREATE TABLE web_approval_audit (
  event_id INTEGER PRIMARY KEY AUTOINCREMENT,
  owner_subject TEXT NOT NULL,
  project_id TEXT NOT NULL,
  revision INTEGER NOT NULL,
  event_type TEXT NOT NULL CHECK(event_type IN ('approved', 'revoked')),
  proposal_spec_sha256 TEXT NOT NULL,
  approval_id TEXT NOT NULL,
  event_at TEXT NOT NULL
);

CREATE INDEX web_approval_audit_by_project
  ON web_approval_audit(owner_subject, project_id, event_id);

CREATE TRIGGER web_approval_guard_update
BEFORE UPDATE ON web_project_approvals
WHEN NEW.status = 'approved' AND (
  NEW.proposal_spec_sha256 IS NULL OR
  NEW.approved_spec_sha256 IS NOT NEW.proposal_spec_sha256 OR
  NEW.approved_revision IS NOT NEW.current_revision
)
BEGIN
  SELECT RAISE(ABORT, 'untrusted_web_approval');
END;

CREATE TRIGGER web_approval_guard_insert
BEFORE INSERT ON web_project_approvals
WHEN NEW.status = 'approved' AND (
  NEW.proposal_spec_sha256 IS NULL OR
  NEW.approved_spec_sha256 IS NOT NEW.proposal_spec_sha256 OR
  NEW.approved_revision IS NOT NEW.current_revision
)
BEGIN
  SELECT RAISE(ABORT, 'untrusted_web_approval');
END;

CREATE TRIGGER web_approval_audit_transition
AFTER UPDATE OF status, approval_id ON web_project_approvals
WHEN NEW.status IN ('approved','revoked') AND (
  NEW.status IS NOT OLD.status OR NEW.approval_id IS NOT OLD.approval_id
)
BEGIN
  INSERT INTO web_approval_audit
    (owner_subject, project_id, revision, event_type,
     proposal_spec_sha256, approval_id, event_at)
  VALUES
    (NEW.owner_subject, NEW.project_id, NEW.current_revision, NEW.status,
     NEW.proposal_spec_sha256,
     CASE WHEN NEW.status = 'revoked' THEN OLD.approval_id
          ELSE NEW.approval_id END,
     NEW.updated_at);
END;

CREATE TRIGGER web_approved_identity_immutable
BEFORE UPDATE ON web_project_approvals
WHEN OLD.status = 'approved' AND (
  NEW.status NOT IN ('approved', 'revoked') OR
  (NEW.status = 'approved' AND (
    NEW.current_revision IS NOT OLD.current_revision OR
    NEW.approved_revision IS NOT OLD.approved_revision OR
    NEW.approved_spec_sha256 IS NOT OLD.approved_spec_sha256 OR
    NEW.proposal_spec_sha256 IS NOT OLD.proposal_spec_sha256 OR
    NEW.approval_id IS NOT OLD.approval_id
  )) OR
  (NEW.status = 'revoked' AND (
    NEW.current_revision IS NOT OLD.current_revision OR
    NEW.proposal_spec_sha256 IS NOT OLD.proposal_spec_sha256 OR
    NEW.approved_revision IS NOT NULL OR
    NEW.approved_spec_sha256 IS NOT NULL OR
    NEW.approval_id IS NOT NULL
  ))
)
BEGIN
  SELECT RAISE(ABORT, 'immutable_web_approved_revision');
END;

CREATE TRIGGER web_approval_audit_no_update
BEFORE UPDATE ON web_approval_audit
BEGIN
  SELECT RAISE(ABORT, 'immutable_web_approval_audit');
END;

CREATE TRIGGER web_approval_audit_no_delete
BEFORE DELETE ON web_approval_audit
BEGIN
  SELECT RAISE(ABORT, 'immutable_web_approval_audit');
END;

CREATE TABLE web_execution_journal_events (
  event_id INTEGER PRIMARY KEY AUTOINCREMENT,
  idempotency_key TEXT NOT NULL,
  execution_id TEXT NOT NULL,
  attempt_id TEXT NOT NULL,
  journal_version INTEGER NOT NULL,
  from_status TEXT,
  to_status TEXT NOT NULL,
  event_at TEXT NOT NULL,
  failure_kind TEXT,
  artifact_sha256 TEXT,
  UNIQUE(idempotency_key, journal_version),
  FOREIGN KEY (idempotency_key)
    REFERENCES web_execution_reservations(idempotency_key)
);

CREATE INDEX web_execution_journal_by_attempt
  ON web_execution_journal_events(attempt_id, event_id);

CREATE TABLE web_execution_artifact_receipts (
  idempotency_key TEXT PRIMARY KEY,
  execution_id TEXT NOT NULL UNIQUE,
  attempt_id TEXT NOT NULL UNIQUE,
  approved_spec_sha256 TEXT NOT NULL,
  artifact_sha256 TEXT NOT NULL
    CHECK (length(artifact_sha256) = 64 AND
      artifact_sha256 NOT GLOB '*[^0-9a-f]*'),
  artifact_storage_key TEXT NOT NULL UNIQUE,
  artifact_size_bytes INTEGER NOT NULL CHECK (artifact_size_bytes > 0),
  recorded_at TEXT NOT NULL,
  FOREIGN KEY (idempotency_key)
    REFERENCES web_execution_reservations(idempotency_key)
);

CREATE TRIGGER web_execution_insert_guard
BEFORE INSERT ON web_execution_reservations
WHEN NEW.status IS NOT 'reserved' OR NEW.journal_version IS NOT 0
  OR NEW.worker_token IS NOT NULL OR NEW.artifact_sha256 IS NOT NULL
  OR NEW.artifact_storage_key IS NOT NULL OR NEW.artifact_size_bytes IS NOT NULL
  OR NEW.transition_at IS NOT NULL OR NEW.failure_kind IS NOT NULL
BEGIN
  SELECT RAISE(ABORT, 'invalid_web_execution_reservation');
END;

CREATE TRIGGER web_execution_transition_guard
BEFORE UPDATE ON web_execution_reservations
WHEN NOT (
  NEW.idempotency_key IS OLD.idempotency_key AND
  NEW.product IS OLD.product AND
  NEW.owner_subject IS OLD.owner_subject AND
  NEW.project_id IS OLD.project_id AND
  NEW.revision IS OLD.revision AND
  NEW.approval_id IS OLD.approval_id AND
  NEW.approved_spec_sha256 IS OLD.approved_spec_sha256 AND
  NEW.execution_id IS OLD.execution_id AND
  NEW.attempt_id IS OLD.attempt_id AND
  NEW.created_at IS OLD.created_at AND
  NEW.journal_version = OLD.journal_version + 1 AND
  NEW.transition_at IS NOT NULL AND
  (
    (OLD.status = 'reserved' AND NEW.status = 'running' AND
      OLD.worker_token IS NULL AND NEW.worker_token IS NOT NULL AND
      NEW.failure_kind IS NULL) OR
    (OLD.status = 'reserved' AND NEW.status = 'failed' AND
      NEW.worker_token IS NULL AND NEW.failure_kind = 'preflight') OR
    (OLD.status = 'running' AND NEW.status = 'review_required' AND
      NEW.worker_token IS OLD.worker_token AND
      NEW.failure_kind = 'interrupted') OR
    (OLD.status = 'running' AND NEW.status = 'failed' AND
      NEW.worker_token IS OLD.worker_token AND
      NEW.failure_kind IN ('build','test','storage')) OR
    (OLD.status = 'review_required' AND NEW.status = 'failed' AND
      NEW.worker_token IS OLD.worker_token AND
      NEW.failure_kind = 'reconciliation') OR
    (OLD.status = 'running' AND NEW.status = 'completed' AND
      NEW.worker_token IS OLD.worker_token AND
      NEW.failure_kind IS NULL AND
      NEW.artifact_sha256 IS NOT NULL AND
      length(NEW.artifact_sha256) = 64 AND
      NEW.artifact_sha256 NOT GLOB '*[^0-9a-f]*' AND
      NEW.artifact_size_bytes > 0 AND
      NEW.artifact_storage_key =
        'web-artifacts/' || NEW.execution_id || '/' ||
        NEW.artifact_sha256 || '.zip')
  ) AND
  (
    NEW.status = 'completed' OR
    (NEW.artifact_sha256 IS NULL AND
     NEW.artifact_storage_key IS NULL AND NEW.artifact_size_bytes IS NULL)
  )
)
BEGIN
  SELECT RAISE(ABORT, 'invalid_web_execution_transition');
END;

CREATE TRIGGER web_execution_initial_event
AFTER INSERT ON web_execution_reservations
BEGIN
  INSERT INTO web_execution_journal_events (
    idempotency_key, execution_id, attempt_id, journal_version,
    from_status, to_status, event_at, failure_kind, artifact_sha256
  ) VALUES (
    NEW.idempotency_key, NEW.execution_id, NEW.attempt_id, 0,
    NULL, 'reserved', NEW.created_at, NULL, NULL
  );
END;

CREATE TRIGGER web_execution_transition_event
AFTER UPDATE ON web_execution_reservations
BEGIN
  INSERT INTO web_execution_journal_events (
    idempotency_key, execution_id, attempt_id, journal_version,
    from_status, to_status, event_at, failure_kind, artifact_sha256
  ) VALUES (
    NEW.idempotency_key, NEW.execution_id, NEW.attempt_id,
    NEW.journal_version, OLD.status, NEW.status, NEW.transition_at,
    NEW.failure_kind, NEW.artifact_sha256
  );
END;

CREATE TRIGGER web_execution_complete_receipt
AFTER UPDATE ON web_execution_reservations
WHEN NEW.status = 'completed' AND OLD.status IS NOT 'completed'
BEGIN
  INSERT INTO web_execution_artifact_receipts (
    idempotency_key, execution_id, attempt_id, approved_spec_sha256,
    artifact_sha256, artifact_storage_key, artifact_size_bytes, recorded_at
  ) VALUES (
    NEW.idempotency_key, NEW.execution_id, NEW.attempt_id,
    NEW.approved_spec_sha256, NEW.artifact_sha256,
    NEW.artifact_storage_key, NEW.artifact_size_bytes, NEW.transition_at
  );
END;

CREATE TRIGGER web_execution_event_insert_guard
BEFORE INSERT ON web_execution_journal_events
WHEN NOT EXISTS (
  SELECT 1 FROM web_execution_reservations AS r
  WHERE r.idempotency_key = NEW.idempotency_key
    AND r.execution_id = NEW.execution_id
    AND r.attempt_id = NEW.attempt_id
    AND r.journal_version = NEW.journal_version
    AND r.status = NEW.to_status
)
BEGIN SELECT RAISE(ABORT, 'untrusted_web_execution_event'); END;

CREATE TRIGGER web_execution_receipt_insert_guard
BEFORE INSERT ON web_execution_artifact_receipts
WHEN NOT EXISTS (
  SELECT 1 FROM web_execution_reservations AS r
  WHERE r.idempotency_key = NEW.idempotency_key
    AND r.execution_id = NEW.execution_id
    AND r.attempt_id = NEW.attempt_id
    AND r.approved_spec_sha256 = NEW.approved_spec_sha256
    AND r.status = 'completed'
    AND r.artifact_sha256 = NEW.artifact_sha256
    AND r.artifact_storage_key = NEW.artifact_storage_key
    AND r.artifact_size_bytes = NEW.artifact_size_bytes
    AND r.transition_at = NEW.recorded_at
)
BEGIN SELECT RAISE(ABORT, 'untrusted_web_artifact_receipt'); END;

CREATE TRIGGER web_execution_no_delete
BEFORE DELETE ON web_execution_reservations
BEGIN SELECT RAISE(ABORT, 'immutable_web_execution_history'); END;

CREATE TRIGGER web_execution_events_no_update
BEFORE UPDATE ON web_execution_journal_events
BEGIN SELECT RAISE(ABORT, 'immutable_web_execution_history'); END;

CREATE TRIGGER web_execution_events_no_delete
BEFORE DELETE ON web_execution_journal_events
BEGIN SELECT RAISE(ABORT, 'immutable_web_execution_history'); END;

CREATE TRIGGER web_execution_receipts_no_update
BEFORE UPDATE ON web_execution_artifact_receipts
BEGIN SELECT RAISE(ABORT, 'immutable_web_execution_receipt'); END;

CREATE TRIGGER web_execution_receipts_no_delete
BEFORE DELETE ON web_execution_artifact_receipts
BEGIN SELECT RAISE(ABORT, 'immutable_web_execution_receipt'); END;

CREATE TABLE web_counter_artifacts (
  storage_key TEXT PRIMARY KEY NOT NULL,
  zip_bytes BLOB NOT NULL
    CHECK (typeof(zip_bytes) = 'blob' AND length(zip_bytes) BETWEEN 1 AND 65536)
);

CREATE TABLE web_counter_dispatch (
  execution_id TEXT PRIMARY KEY NOT NULL
    REFERENCES web_execution_reservations(execution_id),
  ticket TEXT NOT NULL UNIQUE,
  head_sha TEXT NOT NULL CHECK(length(head_sha) = 40 AND head_sha NOT GLOB '*[^0-9a-f]*'),
  state TEXT NOT NULL CHECK(state IN ('dispatching', 'submitted', 'review_required')),
  github_run_id INTEGER UNIQUE,
  CHECK (
    (state = 'submitted' AND github_run_id IS NOT NULL AND github_run_id > 0) OR
    (state IN ('dispatching', 'review_required') AND github_run_id IS NULL)
  )
);

CREATE TABLE web_app_generations (
  owner_subject TEXT NOT NULL,
  generation_id TEXT NOT NULL,
  prompt_sha256 TEXT NOT NULL CHECK(length(prompt_sha256) = 64),
  created_at INTEGER NOT NULL DEFAULT (unixepoch()),
  status TEXT NOT NULL CHECK(status IN ('generating', 'generated', 'failed')),
  result_json TEXT, project_id TEXT, base_generation_id TEXT, revision_instruction TEXT, revision_number INTEGER NOT NULL DEFAULT 1 CHECK(revision_number > 0),
  PRIMARY KEY (owner_subject, generation_id),
  CHECK (
    (status = 'generated' AND result_json IS NOT NULL AND length(result_json) <= 65536) OR
    (status IN ('generating', 'failed') AND result_json IS NULL)
  )
);

CREATE INDEX web_app_generations_owner_recent ON web_app_generations (owner_subject, created_at);

CREATE INDEX web_app_generations_recent ON web_app_generations (created_at);

CREATE TABLE web_app_verifications (
  owner_subject TEXT NOT NULL,
  generation_id TEXT NOT NULL,
  ticket TEXT NOT NULL UNIQUE,
  head_sha TEXT NOT NULL CHECK(length(head_sha) = 40),
  job_sha256 TEXT NOT NULL CHECK(length(job_sha256) = 64),
  source_sha256 TEXT NOT NULL CHECK(length(source_sha256) = 64),
  status TEXT NOT NULL CHECK(status IN ('dispatching', 'submitted', 'importing', 'review_required', 'verified', 'failed', 'unavailable')),
  updated_at INTEGER NOT NULL DEFAULT (unixepoch()),
  run_id INTEGER UNIQUE CHECK(run_id > 0),
  import_id TEXT,
  receipt_json TEXT,
  source_json TEXT,
  zip_sha256 TEXT CHECK(length(zip_sha256) = 64),
  zip_bytes BLOB CHECK(length(zip_bytes) <= 73728),
  PRIMARY KEY (owner_subject, generation_id),
  FOREIGN KEY (owner_subject, generation_id) REFERENCES web_app_generations(owner_subject, generation_id),
  CHECK (status NOT IN ('submitted', 'importing', 'verified', 'failed', 'unavailable') OR run_id IS NOT NULL),
  CHECK (status != 'importing' OR import_id IS NOT NULL),
  CHECK (status != 'verified' OR (receipt_json IS NOT NULL AND source_json IS NOT NULL
    AND zip_sha256 IS NOT NULL AND zip_bytes IS NOT NULL))
);

CREATE TABLE web_client_invitations (
  invitation_id TEXT PRIMARY KEY CHECK(length(invitation_id) = 36),
  owner_subject TEXT NOT NULL,
  recipient_email TEXT NOT NULL CHECK(length(recipient_email) BETWEEN 5 AND 254),
  customer_subject TEXT,
  status TEXT NOT NULL CHECK(status IN ('pending', 'accepted', 'revoked')),
  created_at INTEGER NOT NULL DEFAULT (unixepoch()),
  expires_at INTEGER NOT NULL,
  accepted_at INTEGER, last_seen_at INTEGER,
  CHECK(expires_at > created_at),
  CHECK(
    (status = 'accepted' AND customer_subject IS NOT NULL AND accepted_at IS NOT NULL) OR
    (status = 'pending' AND customer_subject IS NULL AND accepted_at IS NULL) OR
    (status = 'revoked')
  )
);

CREATE INDEX web_client_invitations_owner
 ON web_client_invitations(owner_subject, created_at DESC);

CREATE INDEX web_client_invitations_active
 ON web_client_invitations(customer_subject, recipient_email, status, expires_at);

CREATE INDEX web_client_invitations_claim
 ON web_client_invitations(invitation_id, recipient_email, status, expires_at);

CREATE INDEX web_app_generations_project_order ON web_app_generations
  (owner_subject, project_id, created_at DESC, generation_id DESC);

CREATE TABLE web_app_project_selection (
  owner_subject TEXT NOT NULL,
  project_id TEXT NOT NULL,
  generation_id TEXT NOT NULL,
  PRIMARY KEY (owner_subject, project_id),
  FOREIGN KEY (owner_subject, project_id) REFERENCES web_app_generations(owner_subject, generation_id),
  FOREIGN KEY (owner_subject, generation_id) REFERENCES web_app_generations(owner_subject, generation_id)
);

CREATE TABLE web_app_invites (
  token_sha256 TEXT PRIMARY KEY NOT NULL CHECK(length(token_sha256) = 64),
  project_owner TEXT NOT NULL,
  project_id TEXT NOT NULL,
  generation_id TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  member_subject TEXT,
  FOREIGN KEY (project_owner, project_id) REFERENCES web_app_generations(owner_subject, generation_id),
  FOREIGN KEY (project_owner, generation_id) REFERENCES web_app_generations(owner_subject, generation_id)
);

CREATE INDEX web_app_membership_scope ON web_app_invites (member_subject, project_owner, project_id);

CREATE INDEX web_app_generations_member_lookup ON web_app_generations (generation_id, owner_subject, project_id);

CREATE TABLE "web_app_records" (
  project_owner TEXT NOT NULL,
  project_id TEXT NOT NULL,
  user_subject TEXT NOT NULL,
  collection_name TEXT NOT NULL,
  record_id TEXT NOT NULL,
  record_version INTEGER NOT NULL CHECK(record_version > 0),
  data_json TEXT NOT NULL CHECK(length(data_json) <= 16384),
  updated_at INTEGER NOT NULL DEFAULT (unixepoch()),
  PRIMARY KEY (project_owner, project_id, user_subject, collection_name, record_id),
  FOREIGN KEY (project_owner, project_id) REFERENCES web_app_generations(owner_subject, generation_id)
);

CREATE TABLE web_app_release_events (
  release_id TEXT NOT NULL,
  revision INTEGER NOT NULL CHECK(revision > 0),
  project_owner TEXT NOT NULL,
  project_id TEXT NOT NULL,
  generation_id TEXT NOT NULL,
  action TEXT NOT NULL CHECK(action IN ('publish', 'rollback')),
  created_at INTEGER NOT NULL DEFAULT (unixepoch()),
  PRIMARY KEY (release_id, revision),
  UNIQUE (project_owner, project_id, revision),
  FOREIGN KEY (project_owner, project_id) REFERENCES web_app_generations(owner_subject, generation_id),
  FOREIGN KEY (project_owner, generation_id) REFERENCES web_app_generations(owner_subject, generation_id)
);

CREATE TABLE web_cad_revisions (
  owner_subject TEXT NOT NULL,
  project_id TEXT NOT NULL,
  revision_id TEXT NOT NULL,
  base_revision_id TEXT,
  revision_number INTEGER NOT NULL CHECK(revision_number >= 1),
  manifest_json TEXT NOT NULL CHECK(length(manifest_json) BETWEEN 2 AND 4096),
  scad_bytes BLOB NOT NULL CHECK(typeof(scad_bytes) = 'blob' AND length(scad_bytes) BETWEEN 1 AND 65536),
  stl_bytes BLOB NOT NULL CHECK(typeof(stl_bytes) = 'blob' AND length(stl_bytes) BETWEEN 1 AND 65536),
  PRIMARY KEY (owner_subject, project_id, revision_id),
  UNIQUE (owner_subject, project_id, revision_number),
  FOREIGN KEY (owner_subject, project_id, base_revision_id)
    REFERENCES web_cad_revisions(owner_subject, project_id, revision_id),
  CHECK ((revision_number = 1 AND base_revision_id IS NULL) OR
         (revision_number > 1 AND base_revision_id IS NOT NULL))
);

CREATE TABLE web_cad_project_selection (
  owner_subject TEXT NOT NULL,
  project_id TEXT NOT NULL,
  revision_id TEXT NOT NULL,
  PRIMARY KEY (owner_subject, project_id),
  FOREIGN KEY (owner_subject, project_id, revision_id)
    REFERENCES web_cad_revisions(owner_subject, project_id, revision_id)
);

CREATE TABLE web_cad_jobs (
  owner_subject TEXT NOT NULL,
  project_id TEXT NOT NULL,
  revision_id TEXT NOT NULL,
  base_revision_id TEXT,
  head_sha TEXT NOT NULL,
  job_sha256 TEXT NOT NULL,
  parameters_json TEXT NOT NULL,
  photo_estimates_json TEXT NOT NULL DEFAULT '[]',
  status TEXT NOT NULL CHECK(status IN ('dispatching','submitted','review_required','failed','verified')),
  run_id INTEGER,
  created_at INTEGER NOT NULL DEFAULT (unixepoch()), tester_quota_day TEXT,
  PRIMARY KEY (owner_subject, project_id, revision_id)
);

CREATE UNIQUE INDEX web_cad_active_job ON web_cad_jobs(owner_subject)
  WHERE status IN ('dispatching','submitted');

CREATE TABLE web_tester_image_usage (
  quota_day TEXT NOT NULL,
  subject TEXT NOT NULL,
  request_id TEXT NOT NULL,
  PRIMARY KEY (subject, request_id)
);

CREATE INDEX web_tester_image_quota_day ON web_tester_image_usage(quota_day);

CREATE INDEX web_cad_tester_quota_day ON web_cad_jobs(tester_quota_day)
  WHERE tester_quota_day IS NOT NULL;

CREATE TABLE web_tester_studio_pilot (
  singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
  invitation_id TEXT NOT NULL
);

