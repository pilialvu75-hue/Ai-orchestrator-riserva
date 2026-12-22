# Opt-in local Windows Copilot SDK transport (development only)

This draft implements one real official SDK text-call path, not a Flutter chat
integration or proof that HTTP 400 is fixed. It is not invoked by CI or by the
normal app. The offline contract tests use only mocked SDK and OAuth objects.

## Authentication and cost gate

The installed Node SDK must be exactly `@microsoft/copilot-sdk@2.0.16` with its
matching local runtime; the adapter never downloads or updates it. The caller
must obtain explicit user consent to sign in and use their Copilot subscription
for this specific inference request. The adapter refuses missing consent.

The application must first implement a trusted, official GitHub OAuth/GitHub App
user authorization flow. Its server-side authorization-code exchange and token
storage/refresh must follow [GitHub OAuth setup](https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth).
The developer-only function `completeOfficialWindowsCopilot` requires a
`getAuthorizedGitHubOAuth` callback supplied by that verified auth host,
returning an already-authorized `{source: 'official-github-user-oauth', accessToken}`
with a current OAuth user access token (gho_ or ghu_). The host must bind the
token to the signed-in user and check validity/expiry; token prefix checking alone
is not authentication. There is deliberately no built-in fake OAuth flow,
no token entry field, no PAT input, no terminal argument, no fallback to cached
CLI credentials, no ambient token or undocumented URL. Without the real
callback, the adapter fails closed without loading the SDK.

The pinned SDK's empty mode requires an explicit state directory and disables
the process-wide keytar store. See its [constructor and runtime setup source](https://raw.githubusercontent.com/microsoft/copilot-sdk/v2.0.16/nodejs/src/client.ts).
Do not repurpose the existing cached CLI profile, copy credentials, or force
plaintext CLI sign-in to work around that requirement. This adapter instead
passes the official OAuth token in memory to the documented SDK constructor
with logged-in-user fallback disabled. It creates fresh isolated working and
state directories and removes only those directories after the request.
The app-side credential storage must use the platform's secure storage or the
user-controlled OAuth backend; that storage/auth implementation is not part
of this draft.

## Model and text-only policy

The adapter authorizes no tools, extensions, repository hooks, skill loading,
host git actions, session scheduling, memory or autonomous continuations.
It requires the runtime to confirm manual permission mode before sending text;
every permission request is rejected. One exact, uniquely listed native Copilot
conversation model ID must be chosen by the user; aliases (auto/fusion),
unattributed/alternate providers, utility or missing models are rejected.
No automatic fallback or retry. SDK calls have an overall request deadline
(default 30 seconds; maximum 60), and timeout aborts an owned session before
disconnect/delete. Cleanup is separately bounded; a failed cleanup suppresses
the response. Only the request text is sent; no attached files, repository
content or user metadata. Unrecognized or tool-request replies are rejected.

The pinned API and protocol details are documented in
[SDK v2.0.16](https://github.com/microsoft/copilot-sdk/blob/v2.0.16/nodejs/README.md).
The user's owned OAuth account and exact model catalog still need validation
on the ASUS with the normal application's approval/cost policy. The tests
below do **not** make a live provider call and prove neither model availability
nor credits/inference success on the user's account.

```sh
node --test scripts/dev/copilot_windows_sdk_transport.test.mjs
```

## Next integration boundaries

Windows: connect a user-visible OAuth/account consent flow and explicit model
picker to a trusted local process hosting this adapter; return structured
failures to the regular chat and do not silently use the old direct endpoint.

Android: the local Windows transport is intentionally unavailable. Use the
official [SDK backend service architecture](https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/backend-services)
with per-user GitHub OAuth, authenticated app-to-backend requests, private
session isolation, server-side token expiry/revocation, no shared service-account
billing, and explicit cost authorization. No client secret goes into the APK.
Do not pass a PAT to the undocumented Copilot chat REST endpoint. The backend,
the actual OAuth user flow, and live device collaudo remain to be implemented.

No production default or release was changed; the existing HTTP 400 diagnosis
remains open.
