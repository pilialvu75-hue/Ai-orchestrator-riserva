# Owner Copilot durable request journal — offline qualification only

The owner-bound GitHub App OAuth adapter still does not activate a provider,
register credentials, bind a socket, change Android/desktop startup, or prove
zero billing risk. This change removes the missing durable exact-request
reservation component from the developer host.

## Contract

- Commission a **new** local current-user-only storage root, independent from
  any disposable SDK work/state directory, with a unique random 256-bit
  journal identity recorded in the trusted owner host configuration.
  Explicit initialization is separate from startup and refuses any existing
  database/sidecar. There is deliberately no production setup invocation,
  automatic repair, reset, prune, deletion, or creation on login.
- The owner host still requires independent process isolation and no-overage
  attestation. Its trusted durable replay attestation must bind the exact
  commissioned root and journal identity. It reopens that existing database
  only; missing/wrong identity, shared storage, path redirection, corruption,
  unknown schema, lock or transaction failure deny execution before budget or
  SDK work. POSIX requires owner mode 0700 / private files; native Windows
  checks the existing protected current-SID ACL and non-reparse ancestors,
  plus the journal file and known sidecars' owner and effective allow rules.
  Windows setup uses atomic CreateNew with an explicit current-SID owner and
  protected file ACL, not the elevated token's default owner and never a
  repair of existing ACLs.
  Filesystem path/file identity is checked before storage transactions.
- Durable reserve uses the same owner + stable request ID across process
  restarts and renewed app proofs, with a digest of exact model, text and
  output cap. The persistent database holds only HMACs of owner, request ID
  and digest, a random reservation handle, journal metadata, and bounded state
  values. No prompt, response text, model name, raw request ID, raw prompt hash,
  bearer/OAuth credential, user profile or usage telemetry is stored by this
  journal. A caller must reuse the stable request ID when retrying, not generate
  a fresh ID for the same retry.
- SQLite uses a bounded lock wait, BEGIN IMMEDIATE and rollback journal
  with FULL synchronization on local durable storage. The new reservation
  is committed before budget or SDK work starts. A live duplicate cannot
  send twice; different text/cap/model under that ID conflicts. Another
  request is blocked while any reservation remains unresolved. An exact
  completed duplicate can read its prior result only from the same
  authenticated in-memory session; after restart or new app proof,
  `request_replay_unavailable` explicitly reports no retained response and
  no second provider call. Prior prompt/answer text is never loaded from disk.
- If the process dies after reservation, the owner remains blocked from new
  sends; same receipt is in progress/uncertain, never auto-reissued.
  Timeout, cleanup failure or ambiguous/invalid upstream result after entry
  into the SDK leaves the owner durably quarantined. Known pre-send outcomes
  and a verified valid successful response can settle the claim; no claim can
  be re-used. Storage failure at finalization suppresses response text.
  Recheck app authorization after budget work before dispatching.
- The journal's 4,096 receipt capacity stops further requests rather than
  pruning prior IDs or inferring new allowances. Reconciliation, retention
  migration, device pairing/TLS, actual root provisioning/restoration, and
  verified owner live tests are separate, still-unimplemented steps.
  This protects against process interruption and ordinary storage failure,
  not a compromised same-user OS, a deliberately replaced/rolled-back database
  or a filesystem that violates SQLite durability guarantees. The trusted
  host must attest and preserve the original root/identity, including no
  rollback from backup. No user data or real account is accessed by CI.

## Why this is not billing authorization

GitHub documents the SDK's session limits as soft limits checked after a model
call; neither that setting nor a $5 budget proves zero additional charges.
The independent exact-request budget gate remains mandatory and fail-closed;
no fake spending counters, assumed free model or new billing API is introduced.
Real deployment requires documented, verified account-level no-overage
eligibility, secure owner-approved credentials and two real device turns
with this separate prerequisite satisfied.

References:
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/features/session-limits
- https://docs.github.com/en/billing/concepts/budgets-and-alerts
- https://nodejs.org/api/sqlite.html
- https://www.sqlite.org/atomiccommit.html

## Qualification

Linux Node 24 fixture exercises file-backed SQLite with multiple connections,
real child process terminating after reserve, reopened database/new login, budget
denial, owner quarantine, no private text persisted, lock failure, capacity,
symlink/mode/lost storage failures, and revocation without actual inference.
Existing Windows Node 26 native ACL suite adds real protected file-backed
journal, reopen/replay and rejection of broadened ACL on a temporary fixture
only. Existing synthetic owner/OAuth/SDK tests stay intact.
