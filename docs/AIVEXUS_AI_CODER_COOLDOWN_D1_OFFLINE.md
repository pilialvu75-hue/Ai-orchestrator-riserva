# AI Coder cooldown: isolated D1 and GitHub identity contract (offline)

Source-only test candidate. There is **no endpoint, active machine route,
production migration, token, OIDC permission, live provider, deploy or spend**.
Existing protected Pages/preview Access boundary and existing Web pilot bridge
are unchanged. The SQLite reference in AI-Coder-Pilot PR #12 remains separate.

* `scripts/web/github_actions_oidc_cooldown.mjs`: pure RS256 verification
  against trusted server-provided GitHub JWKS. Exact issuer, custom audience,
  immutable subject, fixed pilot repo/owner/actor IDs, owner dispatched first
  attempt on main, GitHub-hosted runner, both caller and reusable workflow
  paths and immutable SHAs. Signed claim expiry/issuance/nbf enforced, malformed
  or untrusted header/key/signature fails closed. No URL from token is fetched.
  The caller must fetch JWKS from fixed HTTPS GitHub discovery and verify
  current immutable subject format from actual commissioning before setting
  a trust configuration (never accept trust settings from HTTP JSON). No real
  token claims have been collected; the fixtures are synthetic and the
  contract will reject mismatches rather than weakening checks.
* `test/airlab/fixtures/ai_coder_provider_cooldown.sql`: offline test schema,
  deliberately outside the production migration directory. It must not be copied
  into the production SQL folder before a separately reviewed migration. Existing
  021 pilot jobs and the local migration count contract are unchanged.
  Explicit initialization of singleton clock required; no implicit reset.
  State stores fixed provider IDs, typed status and UTC timestamps, plus
  hashes of JWT IDs for single-use receipts, no raw token, account secret,
  model output, prompt, repository code or error body. Receipt lifetime
  capped at 600s and expired entries pruned on valid operations.
* `scripts/web/d1_provider_cooldown_store.mjs`: one prepared D1 batch
  (atomic per Cloudflare API) including clock watermark, bounded cleanup,
  receipt insertion/trigger, and reads. Longest deadline wins under concurrent
  writers; ready does not clear an active cooldown. Missing/unavailable
  state, backward clock, unknown route/status, expired identity/replay or
  policy refusal cannot authorize a new operation. Refusal stops the
  operation, not a stored outage. A replay returns eligible=false. The
  store requires a verified identity and server-trusted typed provider outcome
  as internal inputs, not arbitrary request assertions. This is not a
  provider-quota/distributed admission reservation, and adding a new JWT
  from the same run is not prevented by JTI-only replay protection. Any
  actual service must also bind one operation ID to an authorized run/job
  and rate-limit legitimate callers, not grant repeated new work on replay.

## Verification

The read-only PR workflow runs generated-RSA JWT verification and D1-compatible
adapter tests backed by real in-memory SQLite (Node 24), then Python tests
extract the exact SQL from the adapter and verify concurrent separate
connections and replay against a real temporary database. No network provider
or cloud database is exercised. D1 batch transaction semantics are documented,
not a claim of a live Cloudflare integration.

## Commissioning blockers

GitHub OIDC tokens are not Cloudflare Access JWTs. The protected Pages origin
requires Access authentication; do not make a bypass route or disable Access.
A separately authorized machine-authenticated channel and least-privilege
broker are needed, with storage access restricted to that namespace and
exact workflow identity. The broker must derive provider outcomes from trusted
transport status; never trust arbitrary client/model-provided errors. Initially
only fixed synthetic pilot requests, no private source. Verify the account is
on Cloudflare Free plan with adequate quotas and no authorized extra spend;
separate D1 migration and deploy plus actual two-independent-run validation
must be performed explicitly and only after review. The free quota is shared
with current workloads, not a guarantee of continued availability. Until then,
no workflow dispatch or live cooldown routing is changed.

Official references:
- [GitHub OIDC claims and immutable subject](https://docs.github.com/en/actions/reference/security/oidc)
- [GH reusable workflow identity](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-with-reusable-workflows)
- [D1 transaction/batch and primary sessions](https://developers.cloudflare.com/d1/worker-api/d1-database/)
- [D1 Free pricing](https://developers.cloudflare.com/d1/platform/pricing/)
