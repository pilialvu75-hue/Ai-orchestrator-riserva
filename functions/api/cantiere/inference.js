const CAPABILITIES = new Set([
  'orchestration',
  'architecture_reasoning',
  'coding',
  'review',
]);
const MESSAGE_ROLES = new Set(['system', 'user', 'assistant']);
const MAX_MESSAGES = 32;
const MAX_MESSAGE_CHARS = 12000;
const MAX_TOTAL_CHARS = 60000;
const MAX_BODY_CHARS = 100000;
const MAX_OUTPUT_CHARS = 100000;
const MAX_ROUTE_ATTEMPTS = 2;
const SELF_TEST_MARKER = 'AIVEXUS_WEB_SELF_TEST_OK';
const MAX_RETRY_DELAY_MS = 2000;
const MAX_PENDING_POLLS = 20;
const PENDING_POLL_DELAY_MS = 1000;

const FREE_PROVIDER_ROUTES = Object.freeze([
  {
    id: 'gemma-4-gemini',
    endpoint: 'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
    model: 'gemma-4-26b-a4b-it',
    apiKeySecret: 'AIVEXUS_WEB_GEMINI_API_KEY',
    provider: 'Gemini',
  },
  {
    id: 'gemma-4-openrouter',
    endpoint: 'https://openrouter.ai/api/v1/chat/completions',
    model: 'google/gemma-4-31b-it:free',
    apiKeySecret: 'AIVEXUS_WEB_OPENROUTER_API_KEY',
    provider: 'OpenRouter',
  },
  {
    id: 'gemini-4-hydrogen',
    endpoint: 'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
    model: 'gemini-4-hydrogen',
    apiKeySecret: 'AIVEXUS_WEB_GEMINI_FREE_PROJECT_KEY',
    freeProjectFlag: 'AIVEXUS_WEB_GEMINI_FREE_PROJECT_VERIFIED',
    provider: 'Gemini',
    manualOnly: true,
  },
  {
    id: 'nemotron-3-ultra-openrouter',
    endpoint: 'https://openrouter.ai/api/v1/chat/completions',
    model: 'nvidia/nemotron-3-ultra-550b-a55b:free',
    apiKeySecret: 'AIVEXUS_WEB_OPENROUTER_API_KEY',
    provider: 'OpenRouter',
    manualOnly: true,
  },

  // New choices are manual only, and remain disabled until an operator
  // verifies the free entitlement and the provider's data policy. This is
  // deliberately NOT an expansion of AUTO or tester access.
  {
    id: 'gemini-helium',
    endpoint: 'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
    model: 'gemini-helium',
    apiKeySecret: 'AIVEXUS_WEB_GEMINI_FREE_PROJECT_KEY',
    freeProjectFlag: 'AIVEXUS_WEB_GEMINI_HELIUM_FREE_VERIFIED',
    additionalFreeProjectFlag: 'AIVEXUS_WEB_GEMINI_FREE_PROJECT_VERIFIED',
    provider: 'Gemini',
    manualOnly: true,
  },
  ...[
    ['particle-1-openrouter', 'particle-ai/particle-1:free'],
    ['flint-11-openrouter', 'recursive/flint-v1.1:free'],
    ['nemotron-35-super-vl-openrouter', 'nvidia/nemotron-3.5-super-vl:free'],
  ].map(([id, model]) => ({
    id, model, endpoint: 'https://openrouter.ai/api/v1/chat/completions',
    apiKeySecret: 'AIVEXUS_WEB_OPENROUTER_API_KEY',
    freeProjectFlag: 'AIVEXUS_WEB_OPENROUTER_NEW_MODELS_VERIFIED',
    provider: 'OpenRouter', manualOnly: true, strictFreePrivacy: true,
  })),
  // NVIDIA's hosted trial is for internal evaluation. These routes can
  // receive only the fixed synthetic marker, never ordinary app/user input.
  ...[
    ['kimi-k31-pro-nvidia-probe', 'moonshotai/kimi-k3.1-pro'],
    ['nemotron-35-super-vl-nvidia-probe', 'nvidia/nemotron-3.5-super-vl-120b-a12b'],
  ].map(([id, model]) => ({
    id, model, endpoint: 'https://integrate.api.nvidia.com/v1/chat/completions',
    apiKeySecret: 'AIVEXUS_WEB_NVIDIA_PROTOTYPE_API_KEY',
    freeProjectFlag: 'AIVEXUS_WEB_NVIDIA_PROTOTYPE_MODELS_VERIFIED',
    provider: 'NVIDIA NIM', manualOnly: true, prototypeOnly: true,
  })),
]);

function providerRouteAuthorized(route, env) {
  return (!route.freeProjectFlag || env[route.freeProjectFlag] === 'true') &&
    (!route.additionalFreeProjectFlag || env[route.additionalFreeProjectFlag] === 'true');
}

export function freeProviderModels(env) {
  return FREE_PROVIDER_ROUTES.map(route => {
    const bindingPresent = Boolean(env[route.apiKeySecret]);
    const testApproved = providerRouteAuthorized(route, env);
    return {
      routeId: route.id, model: route.model, provider: route.provider,
      bindingPresent, testApproved, manualOnly: route.manualOnly === true,
      selectable: bindingPresent && testApproved,
      ...(route.prototypeOnly ? { prototypeOnly: true } : {}),
      builderAvailable: !route.prototypeOnly && bindingPresent && testApproved,
    };
  });
}

function jsonResponse(payload, status = 200) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      'Cache-Control': 'no-store',
      'Content-Type': 'application/json; charset=utf-8',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

function error(code, status) {
  return jsonResponse(
    {
      version: 1,
      error: { code },
    },
    status,
  );
}

// Only closed-vocabulary diagnostic fields leave the server. No upstream
// error bodies, request headers, secret names or provider tokens are returned.
function upstreamError(status, failureKind, routeId, confirmedUpstreamStatus) {
  // The broker may synthesize 502/503 for transport, timeouts or invalid data.
  // Only include upstreamStatus when the provider actually returned that HTTP.
  const brokerStatus =
    Number.isInteger(status) && status >= 400 && status <= 599 ? status : 502;
  const upstreamStatus =
    Number.isInteger(confirmedUpstreamStatus) &&
    confirmedUpstreamStatus >= 400 && confirmedUpstreamStatus <= 599
      ? confirmedUpstreamStatus
      : null;
  return jsonResponse(
    {
      version: 1,
      error: {
        code: 'upstream_unavailable',
        ...(upstreamStatus !== null ? { upstreamStatus } : {}),
        ...(typeof failureKind === 'string' ? { failureKind } : {}),
        ...(typeof routeId === 'string' ? { routeId } : {}),
      },
    },
    brokerStatus,
  );
}

function parseRoutes(env) {
  const raw = env.CANTIERE_CLOUD_ROUTES_JSON;
  if (!raw) return {};

  let decoded;
  try {
    decoded = JSON.parse(raw);
  } catch (_) {
    return {};
  }
  if (!decoded || typeof decoded !== 'object' || Array.isArray(decoded)) {
    return {};
  }

  const result = {};
  for (const capability of CAPABILITIES) {
    const rows = decoded[capability];
    if (!Array.isArray(rows)) continue;

    const valid = [];
    for (const row of rows) {
      if (!row || typeof row !== 'object') continue;
      const id = typeof row.id === 'string' ? row.id.trim() : '';
      const endpoint =
        typeof row.endpoint === 'string' ? row.endpoint.trim() : '';
      const model = typeof row.model === 'string' ? row.model.trim() : '';
      const apiKeySecret =
        typeof row.apiKeySecret === 'string' ? row.apiKeySecret.trim() : '';

      if (!/^[a-z0-9][a-z0-9_-]{0,63}$/i.test(id)) continue;
      if (!/^[A-Z][A-Z0-9_]{2,63}$/.test(apiKeySecret)) continue;
      if (!model || model.length > 200) continue;

      let url;
      try {
        url = new URL(endpoint);
      } catch (_) {
        continue;
      }
      if (url.protocol !== 'https:' || url.username || url.password) continue;
      if (!env[apiKeySecret]) continue;

      valid.push({
        id,
        endpoint: url.toString(),
        model,
        apiKeySecret,
        // Only explicitly authorized zero-cost routes may run synthetic tests.
        selfTestFree: row.selfTestFree === true,
        // Large trial models can be selected explicitly without being
        // silently used by AUTO/failover before a separate authorization.
        manualOnly: row.manualOnly === true,
        // Separate from short synthetic selfTestFree: this requires an
        // explicit, account-verified zero-cost allowance for builder calls.
        builderFreeVerified: row.builderFreeVerified === true,
      });
    }
    if (valid.length > 0) result[capability] = valid;
  }

  return result;
}

function providerForEndpoint(endpoint) {
  const host = new URL(endpoint).hostname.toLowerCase();
  // Compare hostname labels, never embed provider URLs or defaults in Web.
  const labels = host.split('.');
  if (labels.join('.') === ['integrate', 'api', 'nvidia', 'com'].join('.')) {
    return 'NVIDIA NIM';
  }
  if (labels.join('.') === ['api', 'groq', 'com'].join('.')) {
    return 'Groq';
  }
  if (
    labels.join('.') ===
    ['generativelanguage', 'googleapis', 'com'].join('.')
  ) {
    return 'Gemini';
  }
  return null;
}

function boundedNumber(value, min, max, fallback) {
  if (typeof value !== 'number' || !Number.isFinite(value)) return fallback;
  return Math.min(max, Math.max(min, value));
}

function validateMessages(value, maxMessageChars = MAX_MESSAGE_CHARS, maxTotalChars = MAX_TOTAL_CHARS) {
  if (!Array.isArray(value) || value.length < 1 || value.length > MAX_MESSAGES) {
    return null;
  }

  const systemParts = [];
  const conversation = [];
  let totalChars = 0;

  for (const row of value) {
    if (!row || typeof row !== 'object') return null;
    if (!MESSAGE_ROLES.has(row.role)) return null;
    if (typeof row.content !== 'string') return null;

    const content = row.content.trim();
    if (!content || content.length > maxMessageChars) return null;
    totalChars += content.length;
    if (totalChars > maxTotalChars) return null;

    if (row.role === 'system') {
      systemParts.push(content);
      continue;
    }

    conversation.push({ role: row.role, content });
  }

  if (conversation.length < 1) return null;
  if (conversation[conversation.length - 1].role !== 'user') return null;

  for (let index = 1; index < conversation.length; index += 1) {
    if (conversation[index - 1].role === conversation[index].role) {
      return null;
    }
  }

  const messages = [];
  if (systemParts.length > 0) {
    const mergedSystem = systemParts.join('\n\n');
    if (mergedSystem.length > maxTotalChars) return null;
    messages.push({ role: 'system', content: mergedSystem });
  }
  messages.push(...conversation);

  return messages;
}

function safeIdentity(value) {
  if (typeof value !== 'string') return undefined;
  const normalized = value.trim();
  if (!normalized || normalized.length > 160) return undefined;
  return normalized;
}

function isTransientStatus(status) {
  return status === 408 || status === 429 || (status >= 500 && status <= 504);
}

function retryDelayMs(response, attempt) {
  const raw = response.headers.get('retry-after');
  if (raw) {
    const seconds = Number(raw);
    if (Number.isFinite(seconds) && seconds >= 0) {
      return Math.min(MAX_RETRY_DELAY_MS, Math.round(seconds * 1000));
    }
  }
  return Math.min(MAX_RETRY_DELAY_MS, 250 * (attempt + 1));
}

function sleep(milliseconds, signal) {
  if (!signal) return new Promise((resolve) => setTimeout(resolve, milliseconds));
  return new Promise((resolve, reject) => {
    if (signal.aborted) { reject(signal.reason); return; }
    function abort() {
      clearTimeout(timer);
      signal.removeEventListener('abort', abort);
      reject(signal.reason);
    }
    const timer = setTimeout(() => {
      signal.removeEventListener('abort', abort);
      resolve();
    }, milliseconds);
    signal.addEventListener('abort', abort, { once: true });
  });
}

async function pendingRequestId(response) {
  const headerId = response.headers.get('nvcf-reqid');
  if (headerId && headerId.trim()) return headerId.trim();

  try {
    const decoded = await response.json();
    const bodyId =
      typeof decoded?.requestId === 'string' ? decoded.requestId.trim() : '';
    return bodyId || null;
  } catch (_) {
    return null;
  }
}

async function resolvePendingResponse({
  response,
  route,
  apiKey,
  signal,
}) {
  if (response.status !== 202) return response;

  const requestId = await pendingRequestId(response);
  if (signal?.aborted) throw signal.reason;
  if (!requestId || !/^[0-9a-f-]{8,64}$/i.test(requestId)) {
    return null;
  }

  const statusUrl = new URL(
    `/v1/status/${encodeURIComponent(requestId)}`,
    route.endpoint,
  ).toString();

  for (let poll = 0; poll < MAX_PENDING_POLLS; poll += 1) {
    await sleep(PENDING_POLL_DELAY_MS, signal);
    if (signal?.aborted) throw signal.reason;

    let polled;
    try {
      polled = await fetch(statusUrl, {
        method: 'GET',
        signal,
        ...(route.provider ? { redirect: 'error' } : {}),
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${apiKey}`,
        },
      });
    } catch (_) {
      if (signal?.aborted) throw signal.reason;
      return null;
    }
    if (signal?.aborted) throw signal.reason;

    if (polled.status === 202) {
      continue;
    }
    return polled;
  }

  return null;
}

// NVIDIA's two large trial models recommend different sampling from the
// historical Nemotron self-test. The adjustment is used ONLY for the fixed
// synthetic probe; ordinary Cantiere requests retain their own parameters.
function selfTestGenerationFor(route) {
  if (providerForEndpoint(route.endpoint) === 'NVIDIA NIM') {
    if (route.model === 'moonshotai/kimi-k2.6') {
      return { maxTokens: 1536, temperature: 1, topP: 1 };
    }
    if (route.model === 'deepseek-ai/deepseek-v4.1-flash') {
      return { maxTokens: 1536, temperature: 1, topP: 0.95 };
    }
  }
  return { maxTokens: 512, temperature: 0, topP: 1 };
}

async function callRoute(route, request) {
  const apiKey = request.env[route.apiKeySecret];
  if (!apiKey) return { ok: false, status: 503, failureKind: 'binding_missing' };

  const params = request.selfTest ? selfTestGenerationFor(route) : request;
  // Prototype builder requests are deliberately one-shot, preserving trial credits.
  const attemptsAllowed = request.builderManual || route.provider ? 1 : MAX_ROUTE_ATTEMPTS;
  for (let attempt = 0; attempt < attemptsAllowed; attempt += 1) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), request.timeoutMs ?? 80000);
    try {
      let response = await fetch(route.endpoint, {
        method: 'POST',
        headers: {
          Accept: 'application/json',
          Authorization: `Bearer ${apiKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          model: route.model,
          messages: request.messages,
          max_tokens: params.maxTokens,
          temperature: params.temperature,
          top_p: params.topP,
          stream: false,
          ...(request.selfTest && route.prototypeOnly &&
              route.model === 'moonshotai/kimi-k3.1-pro'
            ? { reasoning_effort: 'low' } : {}),
          ...(route.provider === 'OpenRouter' ? {
            provider: route.strictFreePrivacy ? {
              max_price: { prompt: 0, completion: 0, request: 0 },
              data_collection: 'deny', zdr: true, allow_fallbacks: false,
            } : { max_price: { prompt: 0, completion: 0 } },
          } : {}),
        }),
        signal: controller.signal,
        ...(route.provider ? { redirect: 'error' } : {}),
      });

      const resolvedResponse = await resolvePendingResponse({
        response,
        route,
        apiKey,
        signal: controller.signal,
      });
      if (resolvedResponse == null) {
        return {
          ok: false,
          status: 503,
          failureKind: 'pending_response_unresolved',
        };
      }
      response = resolvedResponse;

      if (!response.ok) {
        if (
          attempt + 1 < attemptsAllowed &&
          isTransientStatus(response.status)
        ) {
          const delay = retryDelayMs(response, attempt);
          clearTimeout(timer);
          await sleep(delay);
          continue;
        }
        return {
          ok: false,
          status: response.status,
          upstreamStatus: response.status,
          failureKind: 'upstream_http_rejection',
        };
      }

      let decoded;
      try {
        decoded = await response.json();
      } catch (_) {
        if (controller.signal.aborted) throw controller.signal.reason;
        return { ok: false, status: 502, failureKind: 'upstream_invalid_json' };
      }

      const choice = decoded?.choices?.[0];
      if (route.provider && decoded?.model !== route.model &&
          decoded?.model !== `models/${route.model}`) {
        return { ok: false, status: 502, failureKind: 'unexpected_model' };
      }
      if (route.provider && choice?.finish_reason !== 'stop') {
        return { ok: false, status: 502, failureKind: 'no_final_text' };
      }
      const text = choice?.message?.content;
      if (
        typeof text !== 'string' ||
        !text.trim() ||
        text.length > MAX_OUTPUT_CHARS
      ) {
        // Reasoning models may exhaust their generation budget before a
        // final answer. Report only the bounded failure class, never
        // reasoning_content or the upstream response body.
        const exhausted = choice?.finish_reason === 'length';
        return {
          ok: false,
          status: 502,
          failureKind: exhausted ? 'output_token_limit' : 'no_final_text',
        };
      }

      const completionTokens = decoded?.usage?.completion_tokens;
      return {
        ok: true,
        text: text.trim(),
        model: route.model,
        // Only the upstream reply can attest which model actually answered.
        reportedModel:
          typeof decoded?.model === 'string' &&
          decoded.model.trim() &&
          decoded.model.length <= 200
            ? decoded.model.trim()
            : null,
        provider: route.provider ?? providerForEndpoint(route.endpoint),
        routeId: route.id,
        tokensGenerated:
          Number.isInteger(completionTokens) && completionTokens >= 0
            ? completionTokens
            : 0,
      };
    } catch (_) {
      return {
        ok: false,
        status: 503,
        failureKind: controller.signal.aborted
          ? 'upstream_timeout'
          : 'upstream_connection_error',
      };
    } finally {
      clearTimeout(timer);
    }
  }

  return { ok: false, status: 502, failureKind: 'upstream_unknown' };
}

// Only these exact already-known NVIDIA prototype routes may ever be used
// by the app generator. Their separate trial entitlement is neither permanent
// nor implied by having a valid API key or a passing synthetic self-test.
const LARGE_NIM_BUILDER_ROUTES = Object.freeze({
  'nemotron-ultra-orchestrator': 'nvidia/nemotron-3-ultra-550b-a55b',
  'nemotron-super-orchestrator': 'nvidia/nemotron-3-super-120b-a12b',
  'kimi-k26-orchestrator': 'moonshotai/kimi-k2.6',
  'deepseek-v41-flash-orchestrator': 'deepseek-ai/deepseek-v4.1-flash',
});
const NVIDIA_TRIAL_ENDPOINT = 'https://integrate.api.nvidia.com/v1/chat/completions';

function approvedLargeNimBuilderRoute(env, routeId) {
  if (env.AIVEXUS_WEB_BUILDER_NIM_FREE_VERIFIED !== 'true') return null;
  if (typeof routeId !== 'string' ||
      !Object.hasOwn(LARGE_NIM_BUILDER_ROUTES, routeId)) return null;
  const routes = parseRoutes(env).orchestration ?? [];
  const matches = routes.filter(route => route.id === routeId);
  if (matches.length !== 1) return null;
  const route = matches[0];
  if (route.model !== LARGE_NIM_BUILDER_ROUTES[routeId] ||
      route.endpoint !== NVIDIA_TRIAL_ENDPOINT ||
      !route.manualOnly || !route.selfTestFree ||
      !route.builderFreeVerified) return null;
  return route;
}

// Sanitized availability, no provider URL, keys, or cross-provider fallback.
export function listWebBuilderLargeModels(env) {
  return Object.keys(LARGE_NIM_BUILDER_ROUTES).map(routeId => ({
    routeId,
    model: LARGE_NIM_BUILDER_ROUTES[routeId],
    available: approvedLargeNimBuilderRoute(env, routeId) !== null,
  }));
}

// The Pages binding is assigned by the deploy operator on Workers Free.
export function createWebBuilderInference(env) {
  const ai = env.AIVEXUS_WEB_BUILDER_AI;
  const cloudflareFree = env.AIVEXUS_WEB_BUILDER_FREE_ENABLED === 'true' &&
    typeof ai?.run === 'function';
  const largeModelsAvailable = Object.keys(LARGE_NIM_BUILDER_ROUTES).some(
    id => approvedLargeNimBuilderRoute(env, id) !== null,
  );
  const externalRoutes = FREE_PROVIDER_ROUTES.filter(route =>
    !route.prototypeOnly && env[route.apiKeySecret] && providerRouteAuthorized(route, env));
  const autoRoutes = externalRoutes.filter(route => !route.manualOnly);
  if (!cloudflareFree && !largeModelsAvailable && !externalRoutes.length) return null;
  const model = '@cf/google/gemma-4-26b-a4b-it';

  async function cloudflareInference(messages, revision, maxTokens) {
    const result = await ai.run(model, {
      messages, max_tokens: maxTokens, temperature: 0.2, top_p: 0.9, stream: false, store: false,
      ...(revision ? { chat_template_kwargs: { enable_thinking: false } } : {}),
    });
    const choice = result?.choices?.[0];
    const text = choice?.message?.content;
    if (choice?.finish_reason === 'length') return { ok: false, failureKind: 'output_limit' };
    if (choice?.finish_reason !== 'stop' || typeof text !== 'string' ||
        !text.trim() || text.length > MAX_OUTPUT_CHARS) return { ok: false };
    const reported = result.model;
    const reportedModel = typeof reported === 'string' && /^[a-z0-9@._:/-]{1,128}$/i.test(reported)
      ? reported : model;
    const tokens = result.usage?.completion_tokens;
    return { ok: true, text: text.trim(), model, reportedModel, provider: 'Cloudflare Workers AI',
      routeId: 'builder-free', tokensGenerated: Number.isSafeInteger(tokens) && tokens >= 0 ? tokens : null };
  }

  const manualRoute = id => externalRoutes.find(route => route.id === id) ??
    approvedLargeNimBuilderRoute(env, id);
  async function builderRoute(route, messages, timeoutMs, maxTokens) {
    const sampling = selfTestGenerationFor(route);
    const result = await callRoute(route, {
      env, messages, maxTokens, temperature: sampling.temperature,
      topP: sampling.topP, builderManual: true, timeoutMs,
    });
    if (!result.ok) return result;
    return { ...result, reportedModel: result.reportedModel ?? 'not_reported_by_provider' };
  }

  const infer = async function builderInfer(input, builderRouteId = null, { revision = false, maxTokens = 4096 } = {}) {
    maxTokens = Math.round(boundedNumber(maxTokens, 1, 4096, 4096));
    const messages = validateMessages(input, 70000, 72000);
    if (!messages) return { ok: false };
    if (builderRouteId !== null) {
      const route = manualRoute(builderRouteId);
      return route ? builderRoute(route, messages, undefined, maxTokens) :
        { ok: false, failureKind: 'not_free_authorized' };
    }

    const deadline = Date.now() + 85000;
    let result = { ok: false, failureKind: 'free_builder_unavailable' };
    if (cloudflareFree) {
      result = await cloudflareInference(messages, revision, maxTokens).catch(() => result);
      if (result.ok || result.failureKind === 'output_limit') return result;
    }
    for (const route of autoRoutes) {
      const remaining = deadline - Date.now();
      if (remaining < 1000) break;
      result = await builderRoute(route, messages, Math.min(35000, remaining), maxTokens);
      if (result.ok) return result;
    }
    return result;
  };
  // Called BEFORE reserving a D1 attempt: a disabled trial cannot burn quota.
  infer.supportsBuilderRoute = id =>
    id === null ? cloudflareFree || autoRoutes.length > 0 : manualRoute(id) != null;
  return infer;
}

// PUBLIC Pages entry point. Only the existing owner may spend AI resources.
// The underlying broker is kept separate for deterministic synthetic tests;
// no public Pages route exposes the broker directly.
export async function onRequest(context) {
  const req = context.request;
  if (req.method !== 'POST') return onRequestBroker(context);
  const expectedOrigin = context.env.AIVEXUS_WEB_ORIGIN;
  if (typeof expectedOrigin !== 'string' || !expectedOrigin ||
      req.headers.get('origin') !== expectedOrigin ||
      new URL(req.url).origin !== expectedOrigin ||
      req.headers.get('sec-fetch-site') === 'cross-site') {
    return error('origin_forbidden', 403);
  }
  let createCloudflareAccessPrincipalResolver, existingWebOwnerSubject;
  try {
    [{ createCloudflareAccessPrincipalResolver }, { existingWebOwnerSubject }] =
      await Promise.all([
        import('../../../scripts/web/cloudflare_access_principal_resolver.mjs'),
        import('../../../scripts/web/web_owner_role.mjs'),
      ]);
  } catch (_) {
    return error('access_unavailable', 503);
  }
  const resolver = createCloudflareAccessPrincipalResolver({
    expectedIssuer: context.env.AIVEXUS_WEB_ACCESS_ISSUER,
    expectedAudience: context.env.AIVEXUS_WEB_ACCESS_AUDIENCE,
  });
  const verified = await resolver.resolve(req).catch(() => null);
  if (!verified?.ok) return error('access_denied', 401);
  const owner = existingWebOwnerSubject({
    principal: verified.principal,
    configuredSubject: context.env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    configuredEmail: context.env.AIVEXUS_WEB_OWNER_EMAIL,
  });
  if (!owner) return error('owner_required', 403);
  return onRequestBroker(context, { productionOwner: true });
}

// Synthetic-test seam; never map this function to an HTTP route.
export async function onRequestBroker(context, { productionOwner = false } = {}) {
  if (context.request.method !== 'POST') {
    return new Response('Method not allowed.', {
      status: 405,
      headers: {
        Allow: 'POST',
        'Cache-Control': 'no-store',
      },
    });
  }

  const contentType = context.request.headers.get('content-type') || '';
  if (!contentType.toLowerCase().includes('application/json')) {
    return error('content_type_required', 415);
  }

  const declaredLength = Number(
    context.request.headers.get('content-length') || '0',
  );
  if (Number.isFinite(declaredLength) && declaredLength > MAX_BODY_CHARS) {
    return error('request_too_large', 413);
  }

  let rawBody;
  try {
    rawBody = await context.request.text();
  } catch (_) {
    return error('invalid_body', 400);
  }
  if (rawBody.length > MAX_BODY_CHARS) {
    return error('request_too_large', 413);
  }

  let body;
  try {
    body = JSON.parse(rawBody);
  } catch (_) {
    return error('invalid_json', 400);
  }

  if (!body || typeof body !== 'object' || body.version !== 1) {
    return error('unsupported_request', 400);
  }

  const capability =
    typeof body.capability === 'string' ? body.capability.trim() : '';
  if (!CAPABILITIES.has(capability)) {
    return error('unsupported_capability', 400);
  }

  const selfTest = body.selfTest === true;
  if (selfTest && capability !== 'orchestration') {
    return error('unsupported_self_test_capability', 400);
  }

  // A manual choice is an opaque server route alias, never an endpoint/model.
  // It is limited to independently approved zero-cost routes. AUTO retains
  // its existing server-side ordering for normal project requests.
  const hasSelectedRoute = body.routeId !== undefined;
  const selectedRouteId =
    typeof body.routeId === 'string' ? body.routeId.trim() : '';
  if (hasSelectedRoute &&
      (!/^[a-z0-9][a-z0-9_-]{0,63}$/i.test(selectedRouteId) ||
       capability !== 'orchestration')) {
    return error('invalid_route_selection', 400);
  }

  // The browser cannot substitute a paid prompt or arbitrary model during
  // a self-test. All prompt content and generation parameters are fixed here.
  const messages = selfTest
    ? [
        {
          role: 'system',
          content:
            'This is a synthetic connectivity test. Respond with exactly ' +
            SELF_TEST_MARKER + ' and nothing else.',
        },
        { role: 'user', content: 'Print the exact test marker.' },
      ]
    : validateMessages(body.messages);
  if (!messages) return error('invalid_messages', 400);

  // Ordinary production conversations and proposal requests use exactly the
  // same zero-cost eligibility and AUTO routing as the Web application builder.
  // Short synthetic diagnostics retain the explicitly selected self-test route.
  if (productionOwner && !selfTest) {
    const infer = createWebBuilderInference(context.env);
    const route = hasSelectedRoute ? selectedRouteId : null;
    if (!infer?.supportsBuilderRoute(route)) return error('free_builder_unavailable', 503);
    const maxTokens = Math.round(boundedNumber(body.maxTokens, 1, 4096, 512));
    const result = await infer(messages, route, {revision:true, maxTokens}).catch(() => ({ok:false}));
    if (!result.ok) return upstreamError(result.status ?? 503, result.failureKind ?? 'free_builder_unavailable', route, result.upstreamStatus);
    return jsonResponse({version:1, text:result.text, model:result.model, routeId:result.routeId, tokensGenerated:result.tokensGenerated ?? 0});
  }

  const externalRoutes = FREE_PROVIDER_ROUTES
    .filter(route => (!route.prototypeOnly || selfTest) &&
      context.env[route.apiKeySecret] && providerRouteAuthorized(route, context.env))
    .map(route => ({ ...route, selfTestFree: true }));
  const configuredRoutes = [
    ...externalRoutes,
    ...(parseRoutes(context.env)[capability] || []).filter(
      route => !FREE_PROVIDER_ROUTES.some(fixed => fixed.id === route.id),
    ),
  ];
  const routes = configuredRoutes.filter(
    (route) =>
      (!selfTest && !hasSelectedRoute || route.selfTestFree) &&
      (!route.manualOnly || hasSelectedRoute) &&
      (!hasSelectedRoute || route.id === selectedRouteId),
  );
  // In manual mode, never silently fall back to a different (possibly
  // billable) route when the selected route is missing or fails.
  if (hasSelectedRoute && routes.length === 0) {
    return error('route_not_authorized', 403);
  }
  if (routes.length === 0) {
    return error(
      selfTest ? 'self_test_not_configured' : 'capability_unavailable',
      503,
    );
  }

  const request = {
    env: context.env,
    messages,
    selfTest,
    maxTokens: selfTest
      ? 512
      : Math.round(boundedNumber(body.maxTokens, 1, 4096, 512)),
    temperature: selfTest
      ? 0
      : boundedNumber(body.temperature, 0, 1.5, 0.45),
    topP: selfTest ? 1 : boundedNumber(body.topP, 0.05, 1, 0.9),
    identity: {
      requestId: safeIdentity(body.requestId),
      projectId: safeIdentity(body.projectId),
      taskId: safeIdentity(body.taskId),
      executionId: safeIdentity(body.executionId),
      attemptId: safeIdentity(body.attemptId),
      checkpointId: safeIdentity(body.checkpointId),
    },
  };

  let lastFailureStatus = 502;
  let lastConfirmedUpstreamStatus;
  let lastFailureKind = 'upstream_unknown';
  let lastFailedRouteId;
  for (const route of routes) {
    const result = await callRoute(route, request);
    if (result?.ok) {
      return jsonResponse({
        version: 1,
        text: result.text,
        model: result.model,
        routeId: result.routeId,
        tokensGenerated: result.tokensGenerated,
        ...(selfTest
          ? {
              provider: result.provider,
              reportedModel: result.reportedModel,
            }
          : {}),
      });
    }
    if (Number.isInteger(result?.status)) {
      lastFailureStatus = result.status;
      lastConfirmedUpstreamStatus = result.upstreamStatus;
      lastFailureKind = result.failureKind || 'upstream_unknown';
      lastFailedRouteId = route.id;
    }
  }

  return upstreamError(
    lastFailureStatus, lastFailureKind, lastFailedRouteId,
    lastConfirmedUpstreamStatus,
  );
}
