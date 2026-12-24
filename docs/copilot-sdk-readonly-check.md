# Copilot authentication comparator (developer-only, opt-in)

This is not a production chat transport. It compares an explicit dedicated
Copilot fine-grained PAT or an explicitly selected Windows Copilot sign-in
against official SDK account authentication and model discovery. It never creates or resumes a session, sends a prompt, runs model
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

## Windows: use the existing Copilot sign-in, not an app token

For a developer at the Windows console, first confirm that the intended
account is already signed in via the official Copilot CLI. For a one-time
comparison, set `AIVEXUS_COPILOT_DIAGNOSTIC_WINDOWS_SIGNIN=1` and set
`AIVEXUS_COPILOT_DIAGNOSTIC_MODEL` to the exact app model ID, then run the
same comparator. Unset the diagnostic environment variables afterward.
Do not set `AIVEXUS_COPILOT_DIAGNOSTIC_TOKEN` for this mode.

The pinned SDK starts a local subprocess using stdio in an empty working
directory. Its official auth path uses the Windows profile; unlike the
isolated PAT mode, the runtime can consult its own sign-in configuration.
No application token, environment token, runtime override, or custom proxy
setting is forwarded. Only auth status and exact model availability are
returned. Do not copy the CLI account information into chat. Stop if your
account is not authenticated; this tool does not sign in or migrate credentials.

Even a successful catalog check does not send an inference request and cannot
establish live chat success or the cause of the existing HTTP 400 error.
