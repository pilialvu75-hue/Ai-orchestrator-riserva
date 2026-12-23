# Owner-loopback Copilot transport qualification (not enabled)

This is the next source-only stage after #1511 and #1513. The prepared host
creates an unbound Node HTTP server and a trusted local owner controller.
Nothing calls listen, starts the pinned runtime, exchanges an authorization
code, or sends a real prompt. Windows/Android apps and their legacy transport
are unchanged. CI only calls the synthetic handlers. 

## Trusted host and OAuth boundary

- Use an owner-controlled compatible POSIX environment. The existing pinned
  package loader and owner-only temp roots remain mandatory. ASUS is Windows;
  WSL2 availability is **not established** and Windows ACL qualification is
  still separate. Do not start a service or install tools on ASUS without
  approval. No public raw CLI port or public ASUS endpoint is necessary.
- The owner opens the official GitHub authorization URL returned by the
  trusted controller on the host. One-use five-minute state and PKCE S256,
  exact loopback callback, no query-string session bearer. A trusted
  `exchangeAndVerifyUser` adapter must implement the documented HTTPS code
  exchange with the OAuth app's configured secret, then verify the exact
  configured numeric GitHub account ID from GET /user. No static PAT or
  cached CLI login. The code only accepts the trusted adapter's validated
  token result and never forwards it to Android; the adapter is **not yet
  implemented** and no secret is configured.
- The owner controller can mint a 15-minute-or-shorter opaque app session
  proof only after login; it rotates old proofs and permits revocation.
  Future trusted local host UI must deliver the proof without logs, clipboard
  persistence, URL, or user-to-assistant messaging. A second secure-pairing
  UI/client integration is required, not implemented. Revocation suppresses
  future and in-flight response delivery; provider cancellation of a turn
  already sent is not guaranteed by this boundary.
- Native API accepts only exact loopback Host, loopback socket address,
  explicit app bearer and strict JSON. Rejects proxy headers, browser Origin,
  cookies, query-string proof, malformed body, and unpaired calls. The
  owner controller's pairing operation is not an HTTP endpoint. No permissive
  CORS. Keep host socket bound to 127.0.0.1 only if later authorized.
- OAuth callback returns only a status; no secret. GET /oauth/callback is not
  an Android login flow; native client never receives GitHub credentials.

## Cost and durable gate

Host construction is disabled unless a trusted host attestation callback and
budget authorizer are supplied. These are dependency interfaces, not an
implemented verification mechanism. No-overage must be verified against the
account, not inferred from a local credit figure. The budget service must
durably reserve exact owner/session/request ID/digest before each send, then
reconcile uncertain outcomes; the current #1511 receipt table is in-memory
and insufficient after a restart. No live startup while those dependencies
are absent. The SDK's per-session limits are not demonstrated hard billing
caps. Do not use any existing $5 setting as proof of free inference.

## Future owner-approved Android USB diagnostic path

Android documents ADB reverse over USB for a local development server.
Once the owner explicitly approves USB debugging/pairing and a compatible
host is verified, a dedicated development build could reach a bound
loopback host using that mechanism rather than exposing the laptop on Wi-Fi
or Internet. This is not a consumer deployment. The local callback is handled
by the host browser; the phone uses only the app proof. Before this test,
verify transport confidentiality (TLS with validated pin on the device, or
an equivalently reviewed protected channel); never relax global Android
cleartext restrictions or disable phone protections. No ADB commands,
port forwarding, certificate changes, host server startup or physical
phone tests were executed in this stage. Remove development forwarding
after the test. For durable normal chat, an authorized private authenticated
HTTPS service and persistent session/history handling remain necessary.
No automatic fallback if the user explicitly selects Copilot.

Official references:
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth
- https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/backend-services
- https://developer.android.com/develop/ui/views/layout/webapps/access-local-server

## Tests

Synthetic code exchange, PKCE state/replay/expiry, foreign account rejection,
revocation during callback, opaque app session proof, loopback and browser
input restrictions, and budget refusal before SDK completion. No network
listen, OAuth, actual CLI start, or provider call in CI.
