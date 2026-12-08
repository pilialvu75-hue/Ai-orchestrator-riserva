# Private Studio pilot and multi-tester profile

## Legacy pilot (#1427, historical)

No UI or other customer authorization changes. The generic broker and comic story remain owner-only. Image Studio uses a separate endpoint; the existing comic image endpoint is unchanged. CAD stays project-subject scoped.

Before enabling: apply migration 017 to the existing Web D1 through the protected deployment process. Set Pages server-only AIVEXUS_WEB_TESTER_STUDIO_ENABLED=true only after CI and verified zero-cost capacity. Existing client access must be enabled. In the existing owner Gestione accessi screen select the verified accepted invitation for the approved tester using the 10+10 button. The single selection is stored in D1, not in Git; the signed subject and email must match that exact active invitation. Missing flags or grants deny new access. The owner can revoke only the pilot grant without touching normal access; invitation revocation or expiry and the operator flag also stop it.

10 image provider attempts and 10 new CAD runner claims per Paris calendar day, separately. Invalid input does not reserve a slot; a dispatched attempt may consume quota even if the upstream fails. CAD retries with the same ticket do not dispatch twice. Image requests use a unique idempotency header; a replay is rejected without another provider call. The image ledger stores no photo, prompt or result. Owner quotas remain unchanged. The pilot caps are not a guarantee of upstream capacity or zero billing: verify Workers AI free-only billing controls and GitHub runner capacity before enabling. No paid fallback is introduced. Generic self-test remains owner-only.

The protected private deploy can apply just 017 when the approved GitOps request has studioPilotMigration set to true. The preflight checks the existing production Pages D1 binding and schema and refuses an unexpected or partial schema. This does not activate the pilot or change any billing settings.

If the protected deployment cannot query D1, the migration now reports only HTTP status and numeric API error codes, never database contents or token values. It resolves the exact database UUID from the existing production Pages binding, retrieves its actual name, and uses standalone PRAGMA schema queries. For a Pages-only deployment token, configure a separate account-scoped D1 Write token in the protected `web-private-production` environment secret `CLOUDFLARE_D1_MIGRATION_TOKEN`; do not change the existing Pages token or enable paid services. If neither token is authorized, deployment stops before upload.

## Multi-tester profile (migration 018)

Migration `018_web_tester_studio_profiles.sql` moves the existing active,
accepted pilot grant into the new grant table. It retains all previous quota
attempts, empties the legacy pilot table so old code fails closed, and does not
grant standard access, modify any invitation, or add any new person.

The owner can explicitly enable or revoke the Tester profile per accepted
invitation in the existing Gestione accessi screen. An approved tester does not
replace any other tester. Each distinct verified subject has up to 10 Image
Studio attempts and 10 new 3D runner claims per Paris calendar day. The Studio
global ceilings independently protect verified shared capacity. Reissuing an
invitation or revoking and restoring the grant does not reset a subject's usage.

Keep the pilot disabled until the protected operator explicitly applies 018 via
the existing production database binding and verifies the no-invoice settings
and remaining shared capacity for **both** Workers AI and the CAD runner.
The 017-only helper does not apply 018. After isolated Preview/local validation
and a production recovery checkpoint, run **Web Private Deploy** on reviewed
`main` with operation `apply_tester_profiles_018` and explicit confirmation
`APPLY_TESTER_PROFILES_018`. It reuses the protected D1 token and requires the
tester and zero-cost flags off on both current production configuration and
the live canonical production deployment. It applies only 018, never deploys
Pages, and never enables a grant or changes Access/billing. It verifies the
exact grant transfer inside D1 and compares aggregate usage counts without
logging identities, quota values, or database secrets. A D1 receipt contains
only non-personal totals and prevents an unnoticed historical ledger loss. A separate verified
private deploy checks 018 before upload.

During rollback leave the pilot disabled on both the live and target
deployments. The legacy singleton is intentionally empty after 018, and
must not be reconstructed from current grants. The usage ledgers and
new profiles remain in D1; re-enable only with a compatible release and
fresh no-cost capacity verification.

New server-only flags (no defaults, checked at each request):

- `AIVEXUS_WEB_TESTER_ZERO_COST_VERIFIED=true` is an explicit operator
  attestation, not a way to change or verify vendor billing.
- `AIVEXUS_WEB_TESTER_IMAGE_DAILY_GLOBAL_CAP` and
  `AIVEXUS_WEB_TESTER_CAD_DAILY_GLOBAL_CAP` each accept an integer string
  from 1 to 20, and must be sized below independently verified free headroom
  including the owner's existing usage. Absent or invalid settings mean zero
  tester dispatches for that Studio. Use 20 only when two full allocations
  are safe; smaller caps can deny an attempt before a personal quota is used.
- Existing client, pilot and Studio-specific enable flags are still required.
  The owner can revoke grants even while the operator gate is closed.
  Existing owner routes and ordinary customer access are unchanged.

Neither a reservation nor an attestation guarantees cloud capacity; disable
the operator gate if free-only billing or headroom cannot be verified.
