# Copilot authentication comparator (developer-only, opt-in)

This is not a production chat transport. It compares an explicit dedicated
Copilot fine-grained PAT against official SDK account authentication and account model
discovery. It never creates or resumes a session, sends a prompt, runs model
tools, or attaches repository content. A catalog result is not proof of
working chat inference, credit balance, or compatibility with the current
direct HTTP provider.

Use only an already provisioned, trusted `@microsoft/copilot-sdk@2.0.16`
as documented in the [tagged SDK README](https://github.com/microsoft/copilot-sdk/blob/v2.0.16/nodejs/README.md).
The verifier refuses other versions. It does not install dependencies or read
app credentials. A local secure secret injector can set
`AIVEXUS_COPILOT_DIAGNOSTIC_TOKEN` for one run only. Do not put its
value in arguments, the shell history, a config file, a screenshot, or chat.
No account credential is required for the fixtures.

- Run fixture: `node --test test/scripts/copilot_sdk_readonly_check_test.mjs`.
- Developer comparator: `node scripts/dev/copilot_sdk_readonly_check.mjs`
  (no arguments). Optionally set `AIVEXUS_COPILOT_DIAGNOSTIC_MODEL` to the
  exact model ID configured in the app. It defaults to `gpt-6.2-sol`.
  The chosen ID is not printed or passed to the SDK; only a fixed status
  and, on catalog success, an availability boolean are returned.
  Invalid identifiers exit before starting the SDK.
- `catalog_received` confirms only the SDK check; a false availability flag
  means the returned catalog did not offer that exact model ID.
- `not_authenticated` or `auth_failed` is not a signal to broaden repository
  permissions. Check account entitlement and credentials via official
  Copilot settings first.
- Other statuses preserve the distinction between local runtime,
  authentication, empty or failed catalog, and cleanup.
- The development comparator remains separate from the Flutter app and
  unattended jobs. No automated inference or credential migration is enabled.
