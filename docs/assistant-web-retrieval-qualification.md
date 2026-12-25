# Assistant Web retrieval qualification (no model/API)

The model is not part of this test. A search result is discovery; only a public page opened by the existing DNS-pinned bounded reader supplies an excerpt. An opened page is not by itself proof that every claim is accurate.

## Offline deterministic transport fixtures

```sh
flutter test test/core/tools/assistant_web_retrieval_pipeline_test.dart
```

The test drives the actual DuckDuckGo Lite HTML parser, source URL admission, the Assistant adapter and Workshop HTML fetcher with injected HTTP fixtures. It follows an explicit latest-release redirect, prioritizes title/main content over long navigation, checks the final source URL and text, and proves a cached discovery result still causes a fresh source read with a changed release. Synthetic stale snippets and blocked/failed source reads do not count as opened pages. No DNS, AI, credentials or external network.

## Explicit public live smoke (optional, after offline PASS)

```sh
flutter test --dart-define=AIVEXUS_PUBLIC_WEB_SMOKE=true test/core/tools/assistant_web_retrieval_pipeline_test.dart
```

This invokes only public HTTPS search and the real bounded DNS-pinned reader. The official GitHub CLI latest-release page redirects to a versioned tag. The test extracts the version dynamically from that redirect, confirms the opened page contains the version, then verifies a DuckDuckGo-discovered official page was actually opened and contains the corresponding current version. No account, secret, personal content, paid API, or language model. Normal CI skips this live case. If DNS, direct Internet, rate limits, HTML limits or search discovery fail, the test fails rather than declaring success from snippets; record the exact stage and rerun on an authorized supported device.

Independent reference on 24 December 2026: https://github.com/cli/cli/releases/latest led to https://github.com/cli/cli/releases/tag/v2.108.0. This observation is documentation only, not a hardcoded production value or test expectation. The audit cloud's direct DNS probe returned curl exit 6, so production-reader live smoke was not executed there.

## NVIDIA reference model, after retrieval and baseline qualification

Do not treat prior OpenCode success as proof of this application's integration. The hosted Nemotron Ultra model is documented by NVIDIA at https://build.nvidia.com/nvidia/nemotron-3-ultra-550b-a55b?nim=hosted and https://docs.api.nvidia.com/nim/reference/nvidia-nemotron-3-ultra-550b-a55b-infer. Confirm the already-configured account is on the free hosted prototype route, with no paid fallback/overage. Do not inspect or export its key. If that confirmation is not available, stop at offline tests.

1. Run the AIO transport with the exact selected model `nvidia/nemotron-3-ultra-550b-a55b`, provider `nvidiaNim`, no fallback; no Web, no personal context, no uploaded attachments. Use small bounded prompts: simple Italian instruction; 17×23; ask for an imaginary absent attachment. Verify actual model identity, terminal status, latency, output and token usage; flag application-side deterministic arithmetic correction separately from raw model output. Do not claim a provider's quality from mocked replies.
2. Once source retrieval is validated and baseline passes, send one small public/synthetic source excerpt, with conflicting discovery snippet explicitly labeled unverified. Ask for the version supported by the opened excerpt and its exact source URL. Record whether the answer matches the actual excerpt rather than the snippet; reject invented citations.
3. Only then repeat the exact same public fixture with additional eligible models and Local, Cloud, Hybrid separately. Hybrid protected routing may not yet support NVIDIA; never bypass its provider consent/eligibility. Record the selected device, model, route, actual opened page(s), latency and accuracy. Keep provider/API limitations, live vs offline execution, and monetary charges separate. No private code or conversation history.
