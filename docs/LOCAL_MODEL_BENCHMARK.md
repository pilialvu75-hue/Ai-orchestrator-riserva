# Local Phi vs Nemotron benchmark

This Debug Lab benchmark compares the two downloaded Android-local models on the
same device and runtime build:

- `phi3_5_mini`
- `nemotron3_nano_4b`

## Protocol

The runner executes the same eight short Italian cases for each model. The set
covers typo recovery (`sdd` -> `SSD`), stable factual knowledge, arithmetic,
a repeated identical prompt with an empty context, and controlled conversation
history.

Each request uses:

- Local runtime only;
- max output: 96 tokens;
- temperature: 0.5;
- top-p: 0.9;
- repeat penalty: 1.1.

The report records first-content latency, total latency, generated tokens,
post-first-content decode throughput, observed GPU layers, batch/micro-batch,
memory pressure, and whether each case started cold/warm and ended with the
native session kept/released.

## Quality rubric

Scoring is deliberately small and deterministic. It checks only facts that can
be verified without a model judge. The Vulkan case requires both `API` and
`Khronos` and penalizes the known hallucinations "programming language" and
"designed/developed by Google".

The score is a diagnostic aid, not a general intelligence metric.

## Privacy

The benchmark prompts are fixed source-code test cases. Generated responses are
shown only in the local Debug Lab result dialog. RuntimeEventLog emits case IDs,
scores and technical timings, but not generated response text or user
conversation content.

## Physical-device interpretation

The first model in a run may have a thermal/order advantage. If the two models
finish close, repeat the benchmark with the opposite model order before drawing
a performance conclusion. A run that reaches critical memory is invalid and
must stop.

When post-generation RAM remains under pressure, the Android runtime is allowed
to release the resident native model session. This makes the benchmark reflect
a sustainable phone configuration rather than an unsafe warm-session peak.

## Research: sampled memory extrema

Inspired by the public LiteRT-LM benchmarking interface (https://github.com/google-ai-edge/LiteRT-LM/blob/main/docs/getting-started/build-and-run.md), the existing debug runner observes the already available resource samples during inference and reports the lowest observed system available RAM, highest observed app RSS, and sample count. The debug case retains and releases the existing shared two-second sampler while inference runs, including when no other consumer holds a lease; it creates no second timer, model, or dependency. These are sampled extrema, not OS high-water marks; short-lived peaks can be missed. App RSS does not include a separate desktop engine process and is not GPU VRAM. Unknown values stay unknown. The existing public log schema and benchmark scoring are unchanged.

Benchmark scoring also requires a successful terminal inference response. An interrupted or incomplete stream cannot earn a quality score simply because its partial text matches the expected answer.

A critical memory signal observed during a debug case remains latched even if RAM recovers before the final sample. The benchmark requests cancellation through its existing token and rejects the run, including critical trim events without byte counts. This does not change ordinary chat admission or routing.

Windows additionally reports the largest observed RSS of a tracked engine process with a validated PID generation and the minimum observed system commit headroom. These values remain separate from app RSS, physical RAM and VRAM. A measured zero commit headroom is preserved; unavailable metrics remain unknown.

Worst observed pressure also includes intermediate high-pressure samples, rather than only the endpoints. Windows zero commit headroom invalidates the debug benchmark even when physical RAM is still available, in line with the existing WindowsMemoryGuard's allocation safety rule.

The focused `Local Benchmark Regression` workflow runs the debug benchmark, shared resource monitor and diagnostic privacy tests without model downloads, native compilation or any release permission. It supplements (does not replace) the canonical beta checks and physical-device validation.
