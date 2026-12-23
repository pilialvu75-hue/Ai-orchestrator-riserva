# Copilot in normal chat: transport boundary and acceptance

The current direct legacy REST adapter is not the documented Copilot SDK.
The parameters and token formats accepted by SDK/CLI are not evidence of
compatibility with the direct adapter. HTTP 400 is not a verified explanation
of missing scope, unavailable credit, an unsupported model, or a particular
parameter unless a structured allowlisted reason establishes it.

This change retains existing request bounds and explicit model selection. No
automatic alternate provider, model substitution, retry, credential creation,
request without an output limit, or spend authorization is added. A successful
fixture is not a successful live connection.

## Diagnostics

For an actual legacy direct Copilot HTTP 400, the existing consent-controlled
Diagnostics path can project a new closed receipt. The only possible reasons
are unknown, modelNotAvailable, temperatureRejected and maxTokensRejected.
No upstream error body, prompt, credential, account, endpoint, model ID or
request ID is exported by this receipt. Missing credentials and retired model
preflight do not produce an HTTP receipt. Do not publish raw diagnostic logs.

## Supported integration, not yet enabled

- Windows: evaluate the existing read-only official SDK catalog comparator
  (PR #1475) and text-only developer-opt-in SDK transport (PR #1498). Use an
  authenticated user's own entitlement, validate the exact explicitly chosen
  model and enforce account spending preferences and request/output bounds.
  The SDK session credit limit is soft; it is not a hard per-request token limit
  and cannot alone guarantee no extra cost. Until a suitable bounded transport
  is verified, keep live inference disabled. Existing assistant behavior must
  remain unchanged for other providers.
- Android: evaluate the official SDK behind an authenticated, user-controlled
  backend. Do not embed an app secret or privileged account token in the APK,
  claim a Flutter-native Copilot SDK without evidence, or route through a shared
  billed service. Require per-user authorization, isolated sessions, strict
  time/request limits, no tool permissions for normal chat and no automatic
  fallback on explicit selection. Qualify backend, account and transport
  separately before release.

Official references:
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/auth/authenticate
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/backend-services
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/troubleshooting/compatibility
- https://docs.github.com/en/copilot/how-tos/copilot-sdk/features/session-limits

CI uses only mocked HTTP and closed diagnostic fixtures. A real device and
authorized account test of the official transport remains necessary, with
no added spending and separate verification on Windows and Android.
