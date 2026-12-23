# Isolated OIDC Worker cooldown qualification — source-only

The signed-in owner dashboard on December 23 confirmed current **Workers Free
0 USD** (4 of 100,000 requests today, 10ms CPU/request, 4 workers/1 Pages),
D1 2/10 databases, 946.18kB of 5GB, 224/5M reads, 0/100k writes. These
are observed at that time, not a perpetual quota promise. Recheck before
commissioning; stop on upgrade/billing prompt, quota warning or permission
mismatch. No new service, deployment, provider requests, GitHub permissions,
production migration, token or Access policy in this source-only PR.

## Qualification only

The new Worker source `scripts/web/ai_coder_cooldown_qualification_worker.mjs`
reuses the #1512 pinned GitHub RS256 verifier and atomic D1 cooldown store. It
adds a stable hashed run identity (distinct from signed JWT JTI) and an
isolated stage table with exactly three possible operations. Actual output
contains only a phase, boolean eligibility and expiration time. No private
repo/code/prompts, bearer tokens, raw errors or model results are returned,
stored or logged. Fixed synthetic provider sentinel is named gemini but **no
Gemini or other provider is ever called**. Unknown route/payload/host, invalid
identity, missing configuration or uncertain state fails closed.

The endpoints, once commissioned:
- POST /v1/qualify/write — one fixed temporary synthetic status, TTL 600s.
- POST /v1/qualify/read — a *different signed run* within that TTL proves
  persisted ineligible state, does not extend expiry.
- POST /v1/qualify/expiry — optional third distinct run after expiry proves
  eligible again. Early/missing/repeated stages fail.
A stage claim is unique per phase and per authenticated run hash, even if a
new JWT is issued by the same run. Uncertain stage is left started/blocked;
administrator review required before a completely new isolated fixture.
This is not yet a distributed production quota/reservation mechanism.

## Exact staged commissioning (requires separate approval)

1. Verify signed-in account plan remains Free with capacity; owner has active
   Super Administrator role. Confirm new internet-facing machine-facing
   Worker is explicitly approved. Do NOT reconfigure existing protected
   Pages/preview Access or use an existing production DB, Worker, provider
   token, or service-auth credential. Create separate tiny qualification D1
   only if quota remains available. Apply ONLY the two reviewed test fixture
   SQL files `test/airlab/fixtures/ai_coder_provider_cooldown.sql` and
   `test/airlab/fixtures/ai_coder_cooldown_qualification.sql` to that isolated DB.
   Initialize its singleton clock once with current trusted UTC. Never copy
   these SQL fixtures to the operational migration directory.
2. Create/deploy dedicated qualification Worker using reviewed source only in
   an isolated configuration, no production route. Binding must be named
   `AI_CODER_QUALIFICATION_D1` and point to the newly created DB. Keep
   `AI_CODER_QUALIFICATION_ENABLED` absent/false initially, set exact HTTPS
   `AI_CODER_QUALIFICATION_ORIGIN`, caller/called names and full immutable
   commit pins only after review. No runtime secrets; dashboard owner session
   handles provisioning, not a new token in pilot. Set
   `AI_CODER_QUALIFICATION_FREE_VERIFIED=true` only after verifying Free again,
   and enable only after default-deny inspection. No other service may reuse
   this D1 or binding. Do not expose production Pages data.
3. In public synthetic pilot repository, first review/merge the fixed reusable
   workflow below at SHA A, then review/merge its fixed owner caller pinned
   to SHA A at SHA B, keeping pilot main frozen. Set trust configuration to
   caller file name `cooldown-pilot.yml` (B) and reusable file name
   `shared-cooldown.yml` (A). **Do not try to pin the caller's own SHA inside
   its source**. This depends on actual OIDC claims matching the strict
   immutable subject/refs/IDs; mismatch must block, never relax verifier
   blindly. No real token claim logging. Any observed mismatch is independently
   verified against official GitHub discovery and approved exact identity.
4. Trigger only owner-authorized fixed workflow_dispatch, main branch,
   first attempt, GitHub-hosted runner. Job-local `id-token: write` permits
   only OIDC minting, not repository write. No inherited secrets, no checkout
   or arbitrary commands. Run write once, then read in a distinct run within
   600s. Optionally third run after expiry. If delayed, report incomplete,
   do not extend/retry the prior run blindly. Both successful runs must
   show respective phase/result and shared expiration without raw tokens.
   An unauthenticated request must fail before D1 modification. Validate
   simulated wrong identity cases offline; never solicit real foreign tokens.
5. Check Worker CPU usage against Free 10ms per invocation and actual daily
   usage within hard quotas before and after the proof. If CPU/quota fails
   or account requests upgrade, stop and disable qualification, no payment.
   Even successful qualification remains isolated, not active routing.

## Source templates for the two pilot workflow commits (not installed)

Reusable workflow at A, caller at B. Replace URL and SHA placeholders only
with verified immutable values. All tests are offline until explicit
commissioning approval and exact reviewed real workflow deployment.

```yaml
# .github/workflows/shared-cooldown.yml (template, not active)
name: Isolated cooldown qualification
on:
  workflow_call:
    inputs:
      phase:
        type: string
        required: true
permissions: {}
jobs:
  qualify:
    if: >-
      github.repository == 'pilialvu75-hue/AIVEXUS-AI-Coder-Pilot' &&
      github.repository_id == '1508533537' &&
      github.event.repository.private == false &&
      github.event.repository.owner.id == 277179741 &&
      github.actor_id == '277179741' &&
      github.event.sender.id == 277179741 &&
      github.ref == 'refs/heads/main' &&
      github.event_name == 'workflow_dispatch' &&
      github.run_attempt == '1' &&
      (inputs.phase == 'write' || inputs.phase == 'read' || inputs.phase == 'expiry')
    runs-on: ubuntu-latest
    timeout-minutes: 2
    permissions:
      id-token: write
    steps:
      - name: Call only fixed qualification endpoint
        env:
          PHASE: ${{ inputs.phase }}
          QUALIFICATION_ORIGIN: "https://REPLACE_WITH_REVIEWED_WORKER_HOST"
        run: |
          python3 -B - <<'PY'
          import json, os, urllib.request, urllib.parse
          class NoRedirect(urllib.request.HTTPRedirectHandler):
              def redirect_request(self,*a,**kw):
                  raise RuntimeError("redirect refused")
          def main():
              phase = os.environ["PHASE"]
              assert phase in ("write","read","expiry")
              origin = os.environ["QUALIFICATION_ORIGIN"]
              assert origin.startswith("https://") and "REPLACE_" not in origin
              opener=urllib.request.build_opener(NoRedirect())
              url=os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"]
              parts=urllib.parse.urlsplit(url)
              assert parts.scheme=="https" and parts.hostname.endswith(".actions.githubusercontent.com")
              qs=urllib.parse.parse_qsl(parts.query,keep_blank_values=True)
              assert not any(k=="audience" for k,v in qs)
              q=urllib.parse.urlencode(qs+[("audience","aivexus-ai-coder-cooldown-v1")])
              request_url=urllib.parse.urlunsplit(parts._replace(query=q))
              req=urllib.request.Request(request_url,headers={"Authorization":"Bearer "+os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]})
              with opener.open(req,timeout=10) as response:
                  raw=response.read(32769)
              assert len(raw)<=32768
              oidc=json.loads(raw)["value"]
              assert isinstance(oidc,str) and len(oidc)<=20000
              req=urllib.request.Request(origin+"/v1/qualify/"+phase,method="POST",
                  headers={"Authorization":"Bearer "+oidc})
              with opener.open(req,timeout=15) as response:
                  raw=response.read(1025)
              assert len(raw)<=1024
              result=json.loads(raw)
              assert set(result)=={"ok","phase","eligible","expires"} and result["ok"] is True
              assert result["phase"]==phase and result["eligible"] is (phase=="expiry")
              assert type(result["expires"]) is int
              print("QUALIFICATION_PASS",phase,result["eligible"],result["expires"])
          try:
              main()
          except Exception:
              print("QUALIFICATION_FAILED_CLOSED")
              raise SystemExit(1)
          PY
```

```yaml
# .github/workflows/cooldown-pilot.yml (template, not active)
name: Owner-only cooldown proof
on:
  workflow_dispatch:
    inputs:
      phase:
        type: choice
        required: true
        options: [write, read, expiry]
permissions: {}
jobs:
  call:
    if: >-
      github.repository == 'pilialvu75-hue/AIVEXUS-AI-Coder-Pilot' &&
      github.repository_id == '1508533537' &&
      github.event.repository.private == false &&
      github.event.repository.owner.id == 277179741 &&
      github.actor_id == '277179741' &&
      github.event.sender.id == 277179741 &&
      github.ref == 'refs/heads/main' &&
      github.run_attempt == '1'
    permissions:
      id-token: write
    uses: pilialvu75-hue/AIVEXUS-AI-Coder-Pilot/.github/workflows/shared-cooldown.yml@REPLACE_WITH_FULL_SHA_A
    with:
      phase: ${{ inputs.phase }}
```

The GitHub token request URL host condition is intentionally fail-closed and
must be checked against the actual platform-provided URL during commissioning,
never by printing the token or request URL containing job authentication.
No authorization to deploy, enable or alter credentials is granted by this
document.
