# Official owner GitHub App OAuth adapter (development only)

This implements the formerly missing actual HTTP exchange dependency in
the unbound #1514/#1515 developer host. It follows the official GitHub App
web flow; the Copilot SDK documentation explicitly supports GitHub App
user access tokens. No GitHub App is registered or credentials configured by
this code change, and no real authorization or external request is made in
CI. Android and the existing direct transport remain unchanged.

- The trusted local owner host must supply its registered GitHub App client
  ID and secret getter. The unbound host explicitly chooses this official
  route or its existing injected test interface, never both. It does not
  read ambient credentials, request a PAT, auto-login or reuse CLI auth.
- The owner controller uses exact registered loopback callback, one-use
  state, S256 PKCE, `scope=offline_access` for expiring tokens and
  `allow_signup=false`. The app registration must be owner-approved with
  the minimum permissions required by the official flow, not broad
  repository privileges. The exact numeric owner is a trusted host setting.
- The adapter only sends a POST to the official
  `https://github.com/login/oauth/access_token` with confidential app
  credentials and the original code and verifier. It refuses redirects,
  unexpected response URL/status/media type/size, malformed JSON, OAuth
  errors, PAT/other token types, nonexpiring tokens, and nonempty scope.
  It accepts documented expiring GitHub App user token type and lifetime
  only (`ghu_`, bearer, 28800 seconds, empty scope).
- Next it validates the numeric user identity via the official
  `https://api.github.com/user` endpoint before providing the access token
  to the existing owner controller. No arbitrary endpoint, automatic retry
  or refresh. An ambiguous exchange consumes its code and returns failure.
  Bounded timeout and body limits, no raw responses/errors/profile or
  refresh token emitted. Access token is never forwarded to Android.
  The controller limits its own app proof and in-memory credential use to
  15 minutes; reauthorization is required after expiry or revocation.

This removes one missing implementation, not the proof that a real owner
account can use a particular Copilot model. It does not register an app,
configure a secret, start a host/listener, enable Android debug transport
or run any provider. Actual activation still requires owner authorization,
verified account no-overage budget, durable exact-request reservation,
secure pairing/TLS, and process isolation qualification. The existing $5
setting is not evidence of no overage.

Official references:
- https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth

The tests use only synthetic injected fetch responses and inert fixture
strings. They check exact endpoints/headers/body/PKCE, identity, token
constraints, redirection/body/timeout refusal, no duplicate call, no late
network on secret timeout, no refresh/profile leakage and app-proof
separation. Existing loopback tests also run.
