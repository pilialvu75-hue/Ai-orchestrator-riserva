# AIVEXUS — engine-only source review snapshot

Source repository: pilialvu75-hue/Ai-orchestrator-riserva
Source commit: eb28f143563ddb9230ee78e43c7d59c64eb06f95 (draft PR #1367, includes main 0f930246 and initial Qwen3-VL intake).
Purpose: share focused engine code with Gemini for technical review; NOT a standalone build, release, or merge branch.

Includes: native bridge and runtime; local/hybrid/cloud orchestration, context, memory, web search, consent, model acquisition, voice, RAG, platform resource monitoring and relevant existing tests. Selected integration dependencies retained. Unrelated UI, Cantiere/Studio, full app distribution, workflows, model weights, user logs and external submodule contents omitted. Some included tests/imports refer to omitted files: inspect against the full repository if compilation is needed. No runtime qualification implied. Qwen3-VL vision, shared HYBRID routing and voice qualification remain unfinished. PR #1366 web prompt budget is separate, not included unless merged into this source revision.

Pinned llama.cpp submodule: dded58b4505b33f0ffa2dcd2d5879ce8ad18260a. Source: https://github.com/ggml-org/llama.cpp/tree/dded58b4505b33f0ffa2dcd2d5879ce8ad18260a

Focus: S24 FE memory, model residency, actual native context budget, Android CPU/Vulkan stability, shared Qwen3-VL text/vision, preserve desktop CUDA and legacy paths. Never assume a green CI is physical-device validation.
