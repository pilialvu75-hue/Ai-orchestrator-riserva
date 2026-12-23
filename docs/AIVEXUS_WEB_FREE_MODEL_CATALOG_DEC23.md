# Web model catalogue — 23 December 2026

This adds optional **manual** routes, without changing Cloudflare Gemma AUTO, existing model aliases, access controls, or tester quotas. It does not activate a provider or publish a deployment.

| Route | Eligibility | Function |
|---|---|---|
| gemini-helium | Existing verified Gemini Free project AND Helium-specific verification | Manual text/chat and builder |
| particle-1-openrouter, flint-11-openrouter, nemotron-35-super-vl-openrouter | Existing OpenRouter key AND new-model free/data-policy verification | Manual text/chat and builder with zero max_price and closed privacy routing |
| kimi-k31-pro-nvidia-probe, nemotron-35-super-vl-nvidia-probe | Dedicated NVIDIA prototype key AND prototype entitlement flag | Fixed synthetic self-test only, never ordinary app prompts |

The operator can verify the route configuration before switching on the model-specific flags. Do not copy credentials from the standalone AI Coder pilot. The UI lists blocked routes as unavailable: presence is not entitlement. Prototype routes can be selected only on the Self-Test tab and are never saved as the ordinary model preference. The POST timeout also covers status polling and delay for HTTP 202 responses. The VL models are text-route catalogue entries for now; image uploads require a separate consent-preserving input path and synthetic visual test.

**Not added:** Mistral direct Free mode no longer includes API use; DeepSeek V4.1 Flash direct NVIDIA endpoint is deprecated. Particle-1 is a coding-tuned derivative exposed as a free OpenRouter variant. Never silently substitute a paid model or route.

Official references checked 23 December 2026:
- https://aistudio.google.com/docs/pricing#gemini-helium
- https://openrouter.ai/collections/free-models
- https://openrouter.ai/docs/guides/routing/provider-selection
- https://build.nvidia.com/moonshotai/kimi-k3_1-pro
- https://build.nvidia.com/nvidia/nemotron-3.5-super-vl-120b-a12b
- https://build.nvidia.com/deepseek-ai/deepseek-v4.1-flash/build
- https://docs.mistral.ai/admin/billing-usage/usage-limits/

Tests are deterministic against mocked responses; they do not prove live entitlement, output quality, or a published Web version.
