# General Web discovery qualification (24 December 2026)

Opening a known public page and finding an unknown page through a search index are separate functions. The ASUS retrieval fixture on #1536 passed two deterministic cases. The real DNS-pinned reader opened the official GitHub CLI latest-release redirect to https://github.com/cli/cli/releases/tag/v2.108.0, with 4,672 characters and the expected version in the page.

General discovery did **not** pass:
- DuckDuckGo Lite: HTTP 200, zero results, 398 ms.
- Instant Answer: HTTP 200, zero results, 141 ms. This endpoint is an instant-answer index, not a general ranked search guarantee.
- One independently bounded Lite form probe returned HTTP 202 and a challenge indicator, no result links or snippets. No solving, identity rotation or retry.
- One official Tavily keyless public Search request returned HTTP 429 in 233 ms. No retry. It is not a functional route yet.

The patch distinguishes an ordinary empty response from challenge/pending/access/limit refusals. Explicit restrictions end the request; they are not retried through another DuckDuckGo endpoint. Discovery remains a separate untrusted result list; only the existing hardened reader can open a source.

## Candidate legitimate routes

| Route | Current conclusion |
|---|---|
| Tavily Search | Official [keyless REST](https://docs.tavily.com/documentation/keyless) is free and limited; actual ASUS keyless request hit 429. A free keyed plan documents 1,000 monthly credits without requiring a card. [API schema](https://docs.tavily.com/documentation/api-reference/endpoint/search). Best candidate **only after** user has a key and the free account/no-overage settings are confirmed. |
| Brave Search API | [Official quickstart](https://api-dashboard.search.brave.com/documentation/quickstart) describes monthly credits but explicitly requires a card to activate. Do not configure, add payment or use without separate approval. |
| Gemini Google Search grounding | [Official guide](https://ai.google.dev/gemini-api/docs/google-search) is a model-plus-tool request, not independent retrieval; free/paid entitlement may depend on model/account. Does not qualify as a general discovery-only baseline. |
| OpenRouter web search | [Official server tool](https://openrouter.ai/tool/web-search/) is model-driven and provider-priced. Free inference is not proof of free search. Do not enable. |
| NVIDIA NIM | [Official catalog](https://docs.api.nvidia.com/nim/reference/llm-apis) is model inference. No independently configured general-search index was established. |

## Mock-only Tavily adapter

The adapter implements the existing SearchProvider interface, but is deliberately **not registered** in app bootstraps or in automatic fallback. It must be explicitly selected. Its caller supplies public-query authorization, and keyed mode additionally requires an independently confirmed free-only entitlement callback and a secure key callback. Do not register this as a Cloud model credential or store a plaintext key in preferences. Existing model credentials cannot be repurposed as a search token. A future Settings action should use the existing protected-storage pattern with a distinct search-provider identity and clear explicit selection.

The fixed REST endpoint accepts only an admitted public question. The adapter sends one basic Search request, no answer/raw content/images, no automatic parameter upgrades, no redirects and no private data. It exposes only bounded ranked titles, URLs and snippets; WebSearchTool still independently opens their source pages. Keyless sends no authorization credential. Keyed mode sends only its supplied secure key, never both. HTTP 429/432/433 and other refusals block the selected adapter instance without retry, keyless-to-keyed switching, account signup, or upgrades.

Run offline:
```sh
flutter test test/core/tools/duckduckgo_lite_provider_test.dart test/core/tools/tavily_search_provider_test.dart test/core/tools/web_search_tool_test.dart
```

A keyed live smoke is **pending** the user's already-configured/reviewed free account, no card or pay-as-you-go, and explicit route selection. One authorized public query first; prove source opening and current content independently, then repeat across models. Do not reuse the previous failed keyless smoke or retry DuckDuckGo's challenge. No provider or paid API was called to implement this patch.
