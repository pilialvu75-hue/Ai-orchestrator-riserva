# Pinned Copilot backend host: installation and isolation (developer-only)

Stacked on the offline backend contract PR #1511. No listener, mobile API,
credential provisioning, provider call or production launch is included.
The Windows opt-in PR #1498 is unchanged.

The official published `@microsoft/copilot-sdk@2.0.16` package is a dependency
of a standalone development package, locked with registry tarball SHA512
integrities for exact transitive/platform dependencies. `npm ci
--ignore-scripts --no-audit --no-fund` verifies these on install. The loader
reads the local installed package metadata, checks the exact resolved entry
is inside that package, and imports the official exports. This is not a
general tamperproof verification of an already-installed directory. The
host must use a clean immutable installation and trusted registry.

The adapter provides the allocator/loader interface for
`createPinnedCopilotSdkHost`. It refuses to enable by default and requires
a dedicated clean POSIX process with a pre-provisioned existing, non-symlink,
owner-only mode 0700 root. Each call creates two fresh mode 0700 directories
and deletes only the exact allocated object. Linux is the CI target; macOS
requires independent actual-host qualification; Windows ACL qualification
remains separate. These checks are a configuration/isolation boundary, not
an OS sandbox against untrusted same-UID processes.
No SDK boot, real OAuth, or LLM call executes in CI. CI imports the actual
installed SDK and tests owner isolation using synthetic injected SDK
objects and real temporary directories. The owner/budget contract tests
remain independent.

Future authorized host must wire the three dependency functions into
`createPinnedCopilotSdkHost` and that host into
`createCopilotBackendContract` only after all auth, budget, durable replay,
process/container isolation and cleanup requirements in #1511 are satisfied.
Do not enable using the existing $5 preference as proof of no overage.
SDK settings/output limits are not demonstrated hard billing enforcement.
Do not expose a raw CLI or copy GitHub tokens into Android. A compatible
owner-controlled host and official OAuth/budget verification remain missing.
