# First iOS qualification (same AI Orchestrator repository)

Source base: `968a7258dd389afe685e70c6f9e7c063daa68be2`. The iOS local runtime was previously
routed to the desktop command-line engine. The explicit refusal adapter is a
first foundation only; it does not implement local inference or alter any
Cloud selection/consent/spending preference.

## Proposed first build

Use the existing pinned Flutter 3.47.5 (`6a19cca56475dbfba1478ee68d7bd0c2ef891da1`, verified from the official release tag) and locked dependencies on a macOS-15
host with Xcode. The focused same-repository PR workflow builds and process-smokes the simulator bundle and
uses read-only repository permissions; no secrets, physical-device install,
Apple account, signing, upload, distribution or release. It uses a disposable
exact-commit detached worktree (the original checkout stays clean, including
on failure). When iOS is absent it generates an iOS Runner in a temporary
Flutter project and copies only the iOS target into that worktree. It checks
tracked files after target generation, dependency resolution, tests, and build.
Flutter's pinned project tooling regenerates plugin registrants for existing
host directories, as observed again in job 161117629022 (Android/Linux/Windows).
Each Flutter command now runs in an iOS-only projection of the disposable
worktree: Android, Linux, macOS, Windows and Web host roots are temporarily
moved to a sibling staging directory and restored before every source guard.
Shared Dart sources, assets and vendored packages remain present. Unexpected
recreation of an excluded host, including an ignored path or broken symlink,
fails rather than being overwritten; the original checkout is never projected.
The analyzer migration for this projection allows only the exact candidate
blob with `build/**` and `ios/**` excludes (derived from the pinned migration
logic and the observed bytes in job 161101246570), plus the single byte-equivalent
`url_launcher` hash quote normalization in the lockfile. No other tracked
change, unexpected untracked path outside iOS, or mode/path change is allowed.
The detached HEAD and submodule initialization state are rechecked every phase;
`--enforce-lockfile` remains. The
application entrypoint remains `lib/main.dart`, not a separate app. The
generated bundle identifier is a simulator fixture, not a registered or
approved App Store identity. The workflow retains no binary artifact.

After the unsigned build and source guard, a bounded process smoke selects a
compatible available iPhone device type from installed runtimes using
`simctl list ... -j`. It selects only the runtime matching the active Xcode
`iphonesimulator` SDK version, while still requiring the bundle's minimum
OS version, then creates a fresh disposable simulator (not an existing
device). No fallback to a newer/different runtime or runtime download. Its receipt must be confirmed by inventory against a unique name,
runtime, device type and new UUID in Shutdown state before any device action. It checks the built plist and exact executable installed, boots,
launches by bundle ID, and verifies the returned PID identifies the installed
Runner with the same start time and eligible runnable/sleeping/idle state at 5
and 15 seconds. Stopped, zombie, dead or unknown states fail. Only after the
new simulator ownership is verified, cleanup attempts shutdown and deletion
by that identifier even on test failure; cleanup failure also fails the job.
No runtime downloads, UI interaction, screenshots, credential access, prompt
submission or artifact upload. A missing runtime or unobservable process
fails the smoke. This is process-liveness evidence, not interactive UI QA.
Job 161156103809 built and installed Runner, verified its executable, then
`simctl launch` timed out at the 60-second receipt deadline. The prior
AIVEXUS Pet job 151940789403 successfully launched on a different, existing
simulator; its install and launch together took about 127 seconds after
boot completion, with no separate launch duration. Neither result identifies
an AI Orchestrator bootstrap hang or a runner/launch-service cause.
Job 161386715365 then built (223.8s), booted and installed Runner with an
exact executable hash, yet launch again timed out (60.1s) and the one
post-timeout observation found zero exact Runner processes. Its toolchain
was Xcode 16.4 (iOS SDK 18.5), while the previous newest-runtime selector
chose iOS 26.2. The exact runner image listing includes both 18.5 and 26.2.
Matching the active SDK removes that test-variable mismatch; it does not
prove the mismatch caused the timeout or qualify newer iOS runtimes.
Sources:
https://developer.apple.com/documentation/xcode-release-notes/xcode-16_4-release-notes
https://github.com/actions/runner-images/blob/macos-15-arm64/20261215.0602/images/macos/macos-15-arm64-Readme.md
Keep the same deadline and fail without receipt; report bounded phase timings
and, only on launch timeout, make one process metadata observation for the
exact installed Runner executable. Binary output is bounded to 128 KiB and
2048 rows within ten seconds, stderr discarded; on failure the owned ps child
is killed if necessary and a bounded reap attempted. Malformed output and
unavailable observation never replace the original launch timeout. Only
counts of exact matches and eligible process states are logged, not process
paths/arguments, UI, logs or app data.
Even an eligible process observation is not a successful launch receipt or
proof of Dart startup. No launch retry or relaxed success gate.
Apple command-line simulator guidance:
https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line .

A successful simulator build proves native compilation, not a working
Cloud chat, plugin behavior, or a signed physical-device installation. The
source tests prove only that the iOS provider cannot claim a local runtime or
stream fabricated tokens, and its communication self-test refuses before model
lookup or diagnostic chat reset; existing Hybrid routing may use only its already
applicable Cloud consent and spending rules. For first user-facing Cloud QA,
explicitly select Cloud and the approved provider/model in existing settings;
never silently migrate Local or Hybrid settings or add a credential.

## Further native qualification needed before release

- Retain the successful generated Runner as a reviewed native target, with an
  approved bundle identity and complete iOS permission/PrivacyInfo and plugin
  integration. No network/security exceptions or permissions bypass.
- Locked dependencies contain iOS implementations for sqflite, secure storage,
  image picker, URL launcher, permission handler, record and sherpa_onnx. This
  is dependency metadata, not build/link/runtime evidence. The vendored
  cantiere_local_image_vision explicitly declares only Android plugin support.
  Verify iOS plugin linkage, keychain/storage, lifecycle, audio permissions and
  all requested native functions on an actual device. Add purpose strings only
  for the feature and permission actually implemented and reviewed.
- Cloud text/chat, storage, and consent/failure handling first; then image,
  Live, Cantiere and Computer Use independently. Native iOS executable-process
  tools, Android intents and Windows execution must not be emulated or claimed
  operational. A future local FFI/Metal backend requires separate native
  integration, memory admission, local cancellation and device QA; Hybrid
  local fallback cannot be qualified before that. No existing platform is
  removed or changed by this proposal.
- Simulator compilation is not TestFlight/App Store delivery. Distribution
  requires Apple's ordinary account, certificate/provisioning and review
  process; no signing or costs are authorized by this source-only candidate.

Official references: Flutter iOS development setup
https://docs.flutter.dev/platform-integration/ios/setup and pinned CLI source
https://github.com/flutter/flutter/blob/3.47.5/packages/flutter_tools/lib/src/commands/build_ios.dart ;
Apple App Review Guidelines https://developer.apple.com/app-store/review/guidelines/ .
Pinned host regeneration and analyzer migration:
https://github.com/flutter/flutter/blob/6a19cca56475dbfba1478ee68d7bd0c2ef891da1/packages/flutter_tools/lib/src/project.dart and
https://github.com/flutter/flutter/blob/6a19cca56475dbfba1478ee68d7bd0c2ef891da1/packages/flutter_tools/lib/src/migrations/analysis_options_migration.dart .
