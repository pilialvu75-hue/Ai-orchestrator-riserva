# Native Windows x64 SDK host qualification (developer-only)

The pinned SDK's official Windows x64 platform package contains its local
runtime executable and native module. The adapter verifies its locked
package metadata, actual local package/artifact paths and nonempty files, then
imports the official SDK. No runtime process or provider is started in CI.
Node 26 is the initial Windows CI target. See official source:
https://github.com/microsoft/copilot-sdk/blob/v2.0.16/nodejs/src/runtimeArtifacts.ts
and https://github.com/github/copilot-cli/releases/tag/v1.0.129.

The POSIX adapter is unchanged. The unbound owner-loopback host selects the
native adapter on Windows only when its existing explicit owner and budget
gates permit setup. There is still no production listener or mobile route,
no real OAuth exchange, no no-overage proof, and no durable replay service.

## Dedicated Windows root

The caller must first provision a **new**, local, non-reparse owner-only
directory. This stage never changes any existing ACL, never uses a shared
workspace or broad profile, and does not provide commands to modify the
owner's machine. Production activation remains separate owner-authorized
work. The adapter uses Windows PowerShell's native .NET Directory.GetAccessControl security descriptor
and compares SID values rather than localized account names. The fixed ACL helper uses ordinary Windows system/profile path variables solely to initialize PowerShell without any credential environment; actual Copilot runtime paths remain isolated:
https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/get-acl.

It verifies that the root and every ancestor are real directories with no
reparse points, the root's DACL is protected, and its sole full-control
inheritable ACE is for the current Windows user. It creates fresh child
work/state directories with explicit protected owner-only ACLs atomically
using .NET DirectorySecurity. It refuses inherited/shared ACLs or path
resolution changes. It never trusts a caller-supplied cleanup path; only
an exact allocated object can remove the generated child, after verification
of its owner ACL and bounded no-reparse descendant scan. Failures are closed.
The SDK spawned runtime receives only Windows system paths and its freshly
allocated state dir as HOME/USERPROFILE/APPDATA/TEMP, not the ambient user
profile or provider credentials. This is not a sandbox against malicious
same-user processes or administrator access.

Hosted Windows CI uses only new synthetic temp roots, verifies rejection
of inherited/shared/reparse roots and forged cleanup, then tests mock text
and model cap behavior with actual Windows filesystem allocation. There is
no user device access, SDK login, provider call, public port, or cost.
Future real activation requires an independently verified owner host,
secure OAuth/token lifecycle, durable exact-request budget/no-overage
enforcement and approved secure pairing. Do not treat package import or
mock completion as proof of Copilot chat resolution.
