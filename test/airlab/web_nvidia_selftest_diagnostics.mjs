import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

// Load the actual Pages Function as ESM without executing any network call.
// This suite uses only fake credentials and mocked HTTP responses.
const source = await readFile('functions/api/cantiere/inference.js', 'utf8');
const { onRequestBroker: onRequest, createWebBuilderInference, freeProviderModels } = await import(
  'data:text/javascript;base64,' + Buffer.from(source).toString('base64')
);

test('Gemini Hydrogen requires a verified free project and stays manual', async t => {
  const env = { AIVEXUS_WEB_GEMINI_FREE_PROJECT_KEY: 'synthetic-hydrogen' };
  assert.equal(createWebBuilderInference(env), null);
  const infer = createWebBuilderInference({
    ...env, AIVEXUS_WEB_GEMINI_FREE_PROJECT_VERIFIED: 'true',
  });
  assert.equal(infer.supportsBuilderRoute(null), false);
  assert.equal(infer.supportsBuilderRoute('gemini-4-hydrogen'), true);
  const fetch = t.mock.method(globalThis, 'fetch', async (_url, options) => {
    assert.equal(JSON.parse(options.body).model, 'gemini-4-hydrogen');
    assert.equal(options.headers.Authorization, 'Bearer synthetic-hydrogen');
    return Response.json({
      model: 'gemini-4-hydrogen',
      choices: [{ finish_reason: 'stop', message: { content: 'Verified output' } }],
    });
  });
  const input = [{ role: 'user', content: 'Synthetic project' }];
  assert.equal((await infer(input)).ok, false);
  assert.equal(fetch.mock.callCount(), 0);
  assert.equal((await infer(input, 'gemini-4-hydrogen')).provider, 'Gemini');
  assert.equal(fetch.mock.callCount(), 1);
});

test('Builder AUTO uses fixed free Gemma routes when Cloudflare is unavailable', async t => {
  const calls = [];
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const body = JSON.parse(options.body);
    calls.push({ host: new URL(url).hostname, body, redirect: options.redirect });
    if (calls.length === 1) return new Response(null, { status: 429 });
    return Response.json({
      model: body.model,
      choices: [{ finish_reason: 'stop', message: { content: 'Verified output' } }],
    });
  });
  const infer = createWebBuilderInference({
    AIVEXUS_WEB_BUILDER_FREE_ENABLED: 'true',
    AIVEXUS_WEB_BUILDER_AI: { run: async () => { throw new Error('Quota exhausted'); } },
    AIVEXUS_WEB_GEMINI_API_KEY: 'synthetic-google',
    AIVEXUS_WEB_OPENROUTER_API_KEY: 'synthetic-router',
  });
  const input = [{ role: 'user', content: 'Synthetic project' }];
  const result = await infer(input);
  assert.equal(result.provider, 'OpenRouter');
  assert.deepEqual(calls.map(call => call.host), [
    'generativelanguage.googleapis.com', 'openrouter.ai',
  ]);
  assert.equal(calls[0].body.model, 'gemma-4-26b-a4b-it');
  assert.equal(calls[1].body.model, 'google/gemma-4-31b-it:free');
  assert.deepEqual(calls[1].body.provider.max_price, { prompt: 0, completion: 0 });
  assert.ok(calls.every(call => call.redirect === 'error'));
  assert.equal((await infer(input, 'paid-model')).ok, false);
  assert.equal(calls.length, 2);
});

const marker = 'AIVEXUS_WEB_SELF_TEST_OK';
const endpoint = 'https://integrate.api.nvidia.com/v1/chat/completions';
const routes = [
  { id: 'nemotron-ultra-orchestrator', model: 'nvidia/nemotron-3-ultra-550b-a55b' },
  { id: 'kimi-k26-orchestrator', model: 'moonshotai/kimi-k2.6', manualOnly: true },
  { id: 'deepseek-v41-flash-orchestrator', model: 'deepseek-ai/deepseek-v4.1-flash', manualOnly: true },
].map((route) => ({
  ...route,
  apiKeySecret: 'NVIDIA_TEST_BINDING',
  endpoint,
  selfTestFree: true,
}));
const env = {
  CANTIERE_CLOUD_ROUTES_JSON: JSON.stringify({ orchestration: routes }),
  NVIDIA_TEST_BINDING: 'synthetic-placeholder-never-a-real-token',
};
async function request({ routeId, mockResponse, selfTest = true }) {
  let received;
  const previousFetch = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    assert.equal(url.toString(), endpoint);
    received = JSON.parse(options.body);
    return mockResponse();
  };
  try {
    const body = {
      version: 1,
      capability: 'orchestration',
      selfTest,
      ...(routeId ? { routeId } : {}),
      ...(selfTest ? {} : { messages: [{ role: 'user', content: 'Synthetic project' }] }),
    };
    const req = new Request('https://aivexus.pages.dev/api/cantiere/inference', {
      method: 'POST',
      body: JSON.stringify(body),
      headers: { 'Content-Type': 'application/json' },
    });
    const res = await onRequest({ request: req, env });
    return { status: res.status, body: await res.json(), received };
  } finally {
    globalThis.fetch = previousFetch;
  }
}
function reply(text = marker) {
  return new Response(JSON.stringify({
    model: 'nvidia/nemotron-3-ultra-550b-a55b',
    choices: [{ message: { content: text }, finish_reason: 'stop' }],
    usage: { completion_tokens: 32 },
  }), { status: 200, headers: { 'Content-Type': 'application/json' } });
}

test('Nemotron preserves original 512-token, temperature 0 synthetic probe', async () => {
  const r = await request({
    routeId: 'nemotron-ultra-orchestrator', mockResponse: () => reply(),
  });
  assert.equal(r.status, 200);
  assert.equal(r.body.text, marker);
  assert.equal(r.received.model, 'nvidia/nemotron-3-ultra-550b-a55b');
  assert.equal(r.received.max_tokens, 512);
  assert.equal(r.received.temperature, 0);
  assert.equal(r.received.top_p, 1);
});
for (const [routeId, model, topP] of [
  ['kimi-k26-orchestrator', 'moonshotai/kimi-k2.6', 1],
  ['deepseek-v41-flash-orchestrator', 'deepseek-ai/deepseek-v4.1-flash', 0.95],
]) {
  test('synthetic probe of ' + model + ' uses model-specific sampling', async () => {
    const r = await request({
      routeId, mockResponse: () => reply(),
    });
    assert.equal(r.status, 200);
    assert.equal(r.received.model, model);
    assert.equal(r.received.max_tokens, 1536);
    assert.equal(r.received.temperature, 1);
    assert.equal(r.received.top_p, topP);
    assert.equal(r.body.routeId, routeId);
  });

  test('ordinary project for ' + model + ' does not inherit synthetic parameters', async () => {
    const r = await request({
      routeId, selfTest: false, mockResponse: () => reply('PROPOSAL: synthetic'),
    });
    assert.equal(r.status, 200);
    assert.equal(r.received.model, model);
    assert.equal(r.received.max_tokens, 512);
    assert.equal(r.received.temperature, 0.45);
    assert.equal(r.received.top_p, 0.9);
  });
}
test('AUTO cannot choose manual-only Kimi or DeepSeek', async () => {
  const r = await request({ mockResponse: () => reply() });
  assert.equal(r.status, 200);
  assert.equal(r.received.model, 'nvidia/nemotron-3-ultra-550b-a55b');
});
test('422 upstream rejection is classified without echoing response body', async () => {
  const r = await request({
    routeId: 'kimi-k26-orchestrator',
    mockResponse: () => new Response(JSON.stringify({
      error: 'synthetic provider raw payload must never leave Pages',
    }), { status: 422 }),
  });
  assert.equal(r.status, 422);
  assert.equal(r.body.error.code, 'upstream_unavailable');
  assert.equal(r.body.error.upstreamStatus, 422);
  assert.equal(r.body.error.failureKind, 'upstream_http_rejection');
  assert.equal(r.body.error.routeId, 'kimi-k26-orchestrator');
  assert.doesNotMatch(JSON.stringify(r.body), /synthetic provider raw payload/);
});
test('empty final text is classified separately from NVIDIA HTTP failure', async () => {
  const r = await request({
    routeId: 'deepseek-v41-flash-orchestrator',
    mockResponse: () => new Response(JSON.stringify({
      model: 'deepseek-ai/deepseek-v4.1-flash',
      choices: [{ message: { content: null, reasoning_content: 'internal synthetic reasoning' } }],
    }), { status: 200 }),
  });
  assert.equal(r.status, 502);
  assert.equal(r.body.error.failureKind, 'no_final_text');
  assert.equal(r.body.error.upstreamStatus, undefined);
  assert.doesNotMatch(JSON.stringify(r.body), /internal synthetic reasoning/);
});
test('malformed JSON response is safely classified', async () => {
  const r = await request({
    routeId: 'kimi-k26-orchestrator',
    mockResponse: () => new Response('not JSON', { status: 200 }),
  });
  assert.equal(r.status, 502);
  assert.equal(r.body.error.failureKind, 'upstream_invalid_json');
  assert.equal(r.body.error.upstreamStatus, undefined);
});

test('reasoning token exhaustion is diagnosed without exposing hidden reasoning', async () => {
  const r = await request({
    routeId: 'deepseek-v41-flash-orchestrator',
    mockResponse: () => new Response(JSON.stringify({
      model: 'deepseek-ai/deepseek-v4.1-flash',
      choices: [{
        message: { content: '', reasoning_content: 'private synthetic chain' },
        finish_reason: 'length',
      }],
      usage: { completion_tokens: 1536 },
    }), { status: 200 }),
  });
  assert.equal(r.status, 502);
  assert.equal(r.body.error.failureKind, 'output_token_limit');
  assert.equal(r.body.error.upstreamStatus, undefined);
  assert.equal(r.body.error.routeId, 'deepseek-v41-flash-orchestrator');
  assert.doesNotMatch(JSON.stringify(r.body), /private synthetic chain/);
});

test('NVIDIA 404 is a confirmed upstream HTTP status', async () => {
  const r = await request({
    routeId: 'kimi-k26-orchestrator',
    mockResponse: () => new Response('not found', { status: 404 }),
  });
  assert.equal(r.status, 404);
  assert.equal(r.body.error.failureKind, 'upstream_http_rejection');
  assert.equal(r.body.error.upstreamStatus, 404);
});

test('upstream connection failure has broker 503 but no NVIDIA HTTP status', async () => {
  const r = await request({
    routeId: 'deepseek-v41-flash-orchestrator',
    mockResponse: () => { throw new TypeError('synthetic connection dropped'); },
  });
  assert.equal(r.status, 503);
  assert.equal(r.body.error.failureKind, 'upstream_connection_error');
  assert.equal(r.body.error.upstreamStatus, undefined);
  assert.doesNotMatch(JSON.stringify(r.body), /synthetic connection dropped/);
});


test('production proposal AUTO uses authorized Workers AI rather than retired ordinary routes', async t => {
  const fetch = t.mock.method(globalThis, 'fetch', async () => { throw new Error('ordinary NVIDIA routes must never be reached'); });
  const request = () => new Request('https://aivexus.pages.dev/api/cantiere/inference', {
    method:'POST', headers:{'Content-Type':'application/json'},
    body:JSON.stringify({version:1,capability:'orchestration',messages:[{role:'user',content:'Proponi un registro spese'}],maxTokens:512}),
  });
  const configured = {...env, AIVEXUS_WEB_BUILDER_FREE_ENABLED:'true', AIVEXUS_WEB_BUILDER_AI:{run:async (model, input) => {
    assert.equal(model,'@cf/google/gemma-4-26b-a4b-it');
    assert.equal(input.max_tokens,512);
    return {choices:[{finish_reason:'stop',message:{content:'PROPOSAL: Registro spese offline'}}]};
  }}};
  const result = await onRequest({request:request(),env:configured},{productionOwner:true});
  assert.equal(result.status,200);
  assert.equal((await result.json()).text,'PROPOSAL: Registro spese offline');
  assert.equal(fetch.mock.callCount(),0);
  const unavailable = await onRequest({request:request(),env},{productionOwner:true});
  assert.equal(unavailable.status,503);
  assert.equal(fetch.mock.callCount(),0);
});

test('new selectable model routes are disabled until exact free/privacy gates', () => {
  const env = {
    AIVEXUS_WEB_GEMINI_FREE_PROJECT_KEY: 'synthetic-key',
    AIVEXUS_WEB_OPENROUTER_API_KEY: 'synthetic-key',
    AIVEXUS_WEB_NVIDIA_PROTOTYPE_API_KEY: 'synthetic-key',
  };
  const expected = [
    'gemini-helium', 'particle-1-openrouter', 'flint-11-openrouter',
    'nemotron-35-super-vl-openrouter', 'kimi-k31-pro-nvidia-probe',
    'nemotron-35-super-vl-nvidia-probe',
  ];
  for (const id of expected) {
    const row = freeProviderModels(env).find(r => r.routeId === id);
    assert.ok(row);
    assert.equal(row.selectable, false);
    assert.equal(row.builderAvailable, false);
    assert.equal(row.manualOnly, true);
    assert.equal(createWebBuilderInference(env).supportsBuilderRoute(id), false);
  }
  env.AIVEXUS_WEB_GEMINI_HELIUM_FREE_VERIFIED = 'true';
  assert.equal(createWebBuilderInference(env).supportsBuilderRoute('gemini-helium'), false);
  env.AIVEXUS_WEB_GEMINI_FREE_PROJECT_VERIFIED = 'true';
  assert.equal(createWebBuilderInference(env).supportsBuilderRoute('gemini-helium'), true);
});

test('new OpenRouter routes are manual-only and use strict zero-price/privacy options', async t => {
  const calls = [];
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const body = JSON.parse(options.body);
    calls.push(body);
    assert.equal(new URL(url).hostname, 'openrouter.ai');
    assert.equal(options.redirect, 'error');
    return Response.json({
      model: body.model,
      choices: [{ finish_reason: 'stop', message: { content: 'Verified output' } }],
    });
  });
  const infer = createWebBuilderInference({
    AIVEXUS_WEB_OPENROUTER_API_KEY: 'synthetic-key',
    AIVEXUS_WEB_OPENROUTER_NEW_MODELS_VERIFIED: 'true',
  });
  const input = [{ role: 'user', content: 'Synthetic only' }];
  const expected = [
    ['particle-1-openrouter','particle-ai/particle-1:free'],
    ['flint-11-openrouter','recursive/flint-v1.1:free'],
    ['nemotron-35-super-vl-openrouter','nvidia/nemotron-3.5-super-vl:free'],
  ];
  for (const [id, model] of expected) {
    assert.equal((await infer(input,id)).ok,true);
    const body = calls.at(-1);
    assert.equal(body.model,model);
    assert.deepEqual(body.provider, {
      max_price: { prompt: 0, completion: 0, request: 0 },
      data_collection: 'deny', zdr: true, allow_fallbacks: false,
    });
  }
  await infer(input);
  assert.equal(calls.at(-1).model,'google/gemma-4-31b-it:free');
  assert.equal(calls.length,4);
});

test('new NVIDIA prototype routes never receive ordinary project input', async t => {
  const env = {
    AIVEXUS_WEB_NVIDIA_PROTOTYPE_API_KEY: 'synthetic-key',
    AIVEXUS_WEB_NVIDIA_PROTOTYPE_MODELS_VERIFIED: 'true',
  };
  const pairs = [
    ['kimi-k31-pro-nvidia-probe','moonshotai/kimi-k3.1-pro'],
    ['nemotron-35-super-vl-nvidia-probe','nvidia/nemotron-3.5-super-vl-120b-a12b'],
  ];
  const fetch = t.mock.method(globalThis, 'fetch', async (url, options) => {
    const body = JSON.parse(options.body);
    assert.equal(url, endpoint);
    assert.equal(body.messages[1].content, 'Print the exact test marker.');
    assert.doesNotMatch(JSON.stringify(body), /SENSITIVE_SENTINEL/);
    return Response.json({
      model: body.model,
      choices: [{ finish_reason: 'stop', message: { content: marker } }],
    });
  });
  for (const [routeId,model] of pairs) {
    const row = freeProviderModels(env).find(r => r.routeId === routeId);
    assert.equal(row.prototypeOnly,true);
    assert.equal(row.selectable,true);
    assert.equal(row.builderAvailable,false);
    assert.equal(createWebBuilderInference(env),null);
    const make = selfTest => new Request('https://aivexus.pages.dev/api/cantiere/inference',{
      method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({ version:1, capability:'orchestration', routeId,
        selfTest,messages:[{role:'user',content:'SENSITIVE_SENTINEL'}] })
    });
    const before = fetch.mock.callCount();
    assert.equal((await onRequest({env,request:make(false)}, {productionOwner:true})).status,503);
    assert.equal((await onRequest({env,request:make(false)})).status,403);
    assert.equal(fetch.mock.callCount(),before);
    const result = await onRequest({env,request:make(true)}, {productionOwner:true});
    assert.equal(result.status,200);
    assert.equal((await result.json()).model,model);
    assert.equal(fetch.mock.callCount(),before+1);
  }
});

const prototypePollEnv = {
  AIVEXUS_WEB_NVIDIA_PROTOTYPE_API_KEY: 'synthetic-key',
  AIVEXUS_WEB_NVIDIA_PROTOTYPE_MODELS_VERIFIED: 'true',
};
const prototypePollRoute = 'kimi-k31-pro-nvidia-probe';
const prototypePollModel = 'moonshotai/kimi-k3.1-pro';
const pollRequestId = '12345678';
const pollResponse = () => new Response(null, {
  status: 202, headers: { 'NVCF-REQID': pollRequestId },
});
const prototypeProbe = () => onRequest({
  env: prototypePollEnv,
  request: new Request('https://aivexus.pages.dev/api/cantiere/inference', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ version: 1, capability: 'orchestration',
      routeId: prototypePollRoute, selfTest: true }),
  }),
}, { productionOwner: true });
const flushAsync = () => new Promise(resolve => setImmediate(resolve));

test('prototype 202 polling uses the same deadline and rejects redirects', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const calls = [];
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    calls.push({ url, options });
    if (options.method === 'POST') return pollResponse();
    return Response.json({
      model: prototypePollModel,
      choices: [{ finish_reason: 'stop', message: { content: marker } }],
    });
  });
  const resultPromise = prototypeProbe();
  await flushAsync();
  t.mock.timers.tick(1000);
  const result = await resultPromise;
  assert.equal(result.status, 200);
  assert.equal((await result.json()).text, marker);
  assert.equal(calls.length, 2);
  assert.equal(calls[1].url, 'https://integrate.api.nvidia.com/v1/status/' + pollRequestId);
  assert.equal(calls[1].options.method, 'GET');
  assert.equal(calls[1].options.signal, calls[0].options.signal);
  assert.equal(calls[1].options.redirect, 'error');
});

test('prototype status fetch is aborted within the original POST budget', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  let postSignal;
  let getSignal;
  let polls = 0;
  t.mock.method(globalThis, 'fetch', async (_url, options) => {
    if (options.method === 'POST') {
      postSignal = options.signal;
      return pollResponse();
    }
    polls += 1;
    getSignal = options.signal;
    if (!getSignal) throw new Error('status fetch has no abort signal');
    return new Promise((_resolve, reject) => {
      getSignal.addEventListener('abort', () => reject(getSignal.reason), { once: true });
    });
  });
  const resultPromise = prototypeProbe();
  await flushAsync();
  t.mock.timers.tick(1000);
  await flushAsync();
  assert.equal(polls, 1);
  assert.equal(getSignal, postSignal);
  assert.equal(getSignal.aborted, false);
  t.mock.timers.tick(79000);
  const result = await resultPromise;
  assert.equal(getSignal.aborted, true);
  assert.equal(result.status, 503);
  assert.equal((await result.json()).error.failureKind, 'upstream_timeout');
  assert.equal(polls, 1);
});

test('prototype deadline cancels the polling delay without another request', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const fetch = t.mock.method(globalThis, 'fetch', async (_url, options) => {
    assert.equal(options.method, 'POST');
    await new Promise(resolve => setTimeout(resolve, 79500));
    return pollResponse();
  });
  const resultPromise = prototypeProbe();
  await flushAsync();
  t.mock.timers.tick(79500);
  await flushAsync();
  t.mock.timers.tick(500);
  const result = await resultPromise;
  assert.equal(result.status, 503);
  assert.equal((await result.json()).error.failureKind, 'upstream_timeout');
  assert.equal(fetch.mock.callCount(), 1);
});

test('owner AUTO continues after HTTP 410 only over configured free routes', async t => {
  const calls = [];
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    const body = JSON.parse(options.body);
    calls.push(new URL(url).hostname);
    if (calls.length === 1) return new Response('private provider message', {status:410});
    assert.equal(body.model, 'google/gemma-4-31b-it:free');
    assert.deepEqual(body.provider.max_price,{prompt:0,completion:0});
    return Response.json({model:body.model,choices:[{
      finish_reason:'stop',message:{content:'PROPOSAL: Registro spese offline'},
    }]});
  });
  const result = await onRequest({
    request:new Request('https://aivexus.pages.dev/api/cantiere/inference',{
      method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({version:1,capability:'orchestration',messages:[{role:'user',content:'Synthetic only'}]}),
    }),
    env:{AIVEXUS_WEB_GEMINI_API_KEY:'synthetic-google',AIVEXUS_WEB_OPENROUTER_API_KEY:'synthetic-router'},
  },{productionOwner:true});
  assert.equal(result.status,200);
  assert.deepEqual(calls,['generativelanguage.googleapis.com','openrouter.ai']);
  assert.equal((await result.json()).text,'PROPOSAL: Registro spese offline');
});
