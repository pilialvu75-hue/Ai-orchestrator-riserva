# First iOS qualification (same AI Orchestrator repository)

Source base: `968a7258dd389afe685e70c6f9e7c063daa68be2`. The iOS local runtime was previously
routed to the desktop command-line engine. The explicit refusal adapter is a
first foundation only; it does not implement local inference or alter any
Cloud selection/consent/spending preference.

## Proposed first build

Use the existing pinned Flutter 3.47.5 (`6a19cca56475dbfba1478ee68d7bd0c2ef891da1`, verified from the official release tag) and locked dependencies on a macOS-15
host with Xcode. The focused same-repository PR workflow is compile-only and
uses read-only repository permissions; no secrets, device install, launch,
Apple account, signing, upload, distribution or release. It uses a disposable
exact-commit detached worktree (the original checkout stays clean, including
on failure). When iOS is absent it generates an iOS Runner in a temporary
Flutter project and copies only the iOS target into that worktree. It checks
tracked files after target generation, dependency resolution, tests, and build.
The isolated worktree permits only the exact Git blobs from Flutter's observed
regeneration of `analysis_options.yaml` and the macOS plugin registrant in
job 161101246570, plus the single
byte-for-byte-equivalent `url_launcher` hash quote normalization in the lockfile.
All other tracked changes, unexpected untracked paths outside iOS, or mode/path changes fail; `--enforce-lockfile` remains. The
application entrypoint remains `lib/main.dart`, not a separate app. The
generated bundle identifier is a simulator fixture, not a registered or
approved App Store identity. The workflow retains no binary artifact.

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
