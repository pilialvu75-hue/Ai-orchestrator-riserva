# Owner-only AI Coder Web pilot bridge (not commissioned)

This source-only slice enables review of an isolated Cloudflare Pages API contract. It does not expose a Web chat UI, native client authentication, arbitrary tasks, provider access, verified workflow/run status, or a Dudù service. No live operation is part of this PR.

## Contract v1

Same-origin HTTPS on the configured protected AIVEXUS Web origin, with verified existing Cloudflare Access JWT and matching existing owner subject/email. No bearer token, email or role from the client is accepted. POST requires the exact Origin header; cross-site requests fail closed. Native clients need a separately reviewed authentication transport.

```http
POST /api/cantiere/ai-coder/jobs
Content-Type: application/json
Origin: https://aivexus.pages.dev

{"requestId":"b2e1726e-a02c-44db-b87a-7b67be77c06e","task":"synthetic-addition","mode":"savings","command":"/ai correggi la somma in demo/calculator.py"}
```

Only `savings` (Risparmio) and `power` (Potenza) are valid. Both require the exact command above; backend maps power to the fixed `/ai-potenza correggi la somma in demo/calculator.py` command. The only possible remote action is one fixed issue-comment POST to the public synthetic calculator pilot issue #1. No caller-supplied path, repo, issue, command, credential or identity crosses to GitHub. No application source or user prompt goes to the public pilot.

GET the same route with exactly one query parameter, `requestId` or `jobId`, both UUIDv4. Only the authenticated owner's durable record is visible. A new accepted claim returns 202; a successful same-ID replay/status returns 200. Conflicting mode replay or busy/limited requests return 409. Input, auth, origin and commissioning failures are explicit 4xx/503 responses, never silently simulated.

The response has version 1, ok, requestId, jobId, fixed task, mode, state, optional created and verified githubCommentId/githubCommentUrl, ordered events with UTC Unix seconds, and workflowStatus = `not_verified`. State:
- `dispatching`: durable claim, outcome unknown.
- `comment_submitted`: exact 201 response, matching owner, issue, command, comment identity and reviewed main head independently verified. Not proof of a workflow start or provider result.
- `review_required`: uncertain response, moved head or other post-claim ambiguity; includes a comment ID only if independently confirmed by the response.

The two event actor labels identify who initiated the durable claim and the bridge's observed GitHub outcome. Neither represents model output or a response from Dudù. Event history can be rendered later in a three-party client without pretending model/run evidence exists. Future workflow status must correlate a verified comment with a specific trusted workflow run and artifact/PR.

## Commissioning remains intentionally disabled

This PR does not configure any production secrets, database migration, Access policy, deployment, provider, or actual comment. Separate commissioning must verify:
1. The existing stable private origin, cryptographic Access issuer/audience, and owner role are correctly bound. Do not relax Access or permit wildcard preview origins.
2. Apply only the reviewed `021_web_ai_coder_pilot_jobs.sql` migration to the existing protected production `AIVEXUS_WEB_D1` binding. Never provision the journal against a public/preview database. No auto migration is registered by this file.
3. Create a dedicated fine-grained owner PAT restricted to **only** the synthetic pilot repo: Issues write and mandatory metadata read, no general runner or provider credential. Keep the token solely in the protected server binding `AI_CODER_PILOT_TOKEN`. Neither token format nor the authenticated /user response alone proves permission scope; explicitly verify the selected repository and permissions in GitHub before setting `AI_CODER_PILOT_TOKEN_VERIFIED=true`.
4. Independently review the pilot main workflow, exact fixed commands, owner authorization, free/approved provider modes, and protected main. Set `AI_CODER_PILOT_EXPECTED_SHA` to that exact full commit, then enable intentionally via `AI_CODER_PILOT_ENABLED=true`. No shared runner key is accepted. Keep pilot main frozen during commissioning and dispatch; a GitHub issue-comment cannot be atomically pinned to a main SHA, so immediate before/after checks narrow but do not eliminate this race. Re-review and update the pin after any future main change.
5. Establish owner-only live verification and run/PR correlation separately. No proof of free quotas or provider result is supplied by the comment bridge itself.

Durable unique claims prevent repeated POSTs for the same owner/requestId, including concurrent submissions. One outstanding ambiguous or dispatching claim blocks new jobs; one claim per minute and ten claims per rolling day bound exposure. A lost response must be reconciled via the original requestId, not retried with a new UUID. Unknown or invalid GitHub response is never automatically retried. After a storage failure, the durable claim remains blocked. Only a separate reviewed reconciliation mechanism may resolve ambiguous records, with verifiable evidence of actual GitHub outcomes. Do not blindly clear them.

The journal stores only verified owner subject, request/job UUIDs, fixed task, selected mode, pinned SHA and bounded state/timestamps/comment ID; no raw prompt, token or upstream response. The route defaults to disabled, even with a broader runner key present; status of previously accepted work remains owner-only.

## Tests

`node --test test/airlab/web_ai_coder_pilot_bridge.mjs`

Node 24. Tests exercise actual signed Access JWTs, owner resolution, in-memory SQLite/D1 semantics and mocked GitHub responses. No real API credentials, network dispatch, providers or migrations.
