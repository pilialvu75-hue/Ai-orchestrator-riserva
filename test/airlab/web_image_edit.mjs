import assert from 'node:assert/strict';
import test from 'node:test';
import { editReferenceImage, onRequest } from '../../functions/api/cantiere/image/edit.js';

const reference = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

test('private image edit pins FLUX and sends the source as multipart', async () => {
  const prompt = 'Make the red object blue.';
  let calls = 0;
  const ai = { run: async (model, { multipart }, options) => {
    assert.deepEqual(options, { returnRawResponse: true });
    calls++;
    assert.equal(model, '@cf/black-forest-labs/flux-2-klein-4b');
    const form = await new Response(multipart.body, {
      headers: { 'content-type': multipart.contentType },
    }).formData();
    assert.equal(form.get('prompt'), prompt);
    assert.equal(form.get('width'), '256');
    assert.equal(form.get('height'), '256');
    assert.deepEqual(Buffer.from(await form.get('input_image_0').arrayBuffer()),
      Buffer.from(reference, 'base64'));
    return Response.json({ image: reference });
  } };
  const response = await editReferenceImage(ai, { prompt, reference });
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal((await response.json()).image, reference);
  assert.equal(calls, 1);
});


test('FLUX receives up to four indexed, separately validated private character images', async () => {
  let calls = 0;
  const ai = { run: async (_model, { multipart }) => {
    calls++;
    const form = await new Response(multipart.body, {
      headers: { 'content-type': multipart.contentType },
    }).formData();
    for (let i = 0; i < 4; i++) {
      const file = form.get('input_image_' + i);
      assert.ok(file, 'image index ' + i);
      assert.deepEqual(Buffer.from(await file.arrayBuffer()),
        Buffer.from(reference, 'base64'));
    }
    assert.equal(form.get('input_image_4'), null);
    return { image: reference };
  } };
  const generated = await editReferenceImage(ai, {
    prompt: 'Put images 0, 1, 2 and 3 into the same original comic panel.',
    references: [reference, reference, reference, reference],
  });
  assert.equal(generated.status, 200);
  assert.equal(calls, 1);

  const rejected = await editReferenceImage(ai, {
    prompt: 'Too many people.',
    references: [reference, reference, reference, reference, reference],
  });
  assert.equal(rejected.status, 400);
  assert.equal(calls, 1);
});

test('invalid images and foreign origins fail before running inference', async () => {
  const env = {
    AIVEXUS_WEB_ORIGIN: 'https://aivexus.pages.dev',
    AIVEXUS_WEB_BUILDER_AI: { run: () => assert.fail('Unexpected inference') },
  };
  const response = await editReferenceImage(env.AIVEXUS_WEB_BUILDER_AI, {
    prompt: 'Edit', reference: 'bm90IGFuIGltYWdl',
  });
  assert.equal(response.status, 400);
  const foreign = await onRequest({
    env,
    request: new Request('https://aivexus.pages.dev/api/cantiere/image/edit', {
      method: 'POST',
      headers: { origin: 'https://example.com' },
    }),
  });
  assert.equal(foreign.status, 403);
});

test('provider quota failure is distinguished, the reservation is released personally, and it is not retried', async () => {
  let calls = 0;
  let failures = 0;
  const response = await editReferenceImage({ run: async () => {
    calls++;
    throw new Error('3036: free capacity used');
  } }, { prompt: 'Edit', reference }, {
    reserve: async () => 'reserved',
    recordFailure: async () => { failures++; },
  });
  assert.equal(response.status, 503);
  assert.equal((await response.json()).error, 'image_provider_free_quota_exhausted');
  assert.equal(calls, 1);
  assert.equal(failures, 1);
});

test('outgoing dimensions align to 16 without changing the source PNG bounds', async () => {
  const bytes = Buffer.from(reference, 'base64');
  bytes.writeUInt32BE(500, 16);
  bytes.writeUInt32BE(300, 20);
  const response = await editReferenceImage({ run: async (_model, { multipart }) => {
    const form = await new Response(multipart.body, { headers: {
      'content-type': multipart.contentType,
    } }).formData();
    assert.equal(form.get('width'), '512');
    assert.equal(form.get('height'), '304');
    assert.deepEqual(Buffer.from(await form.get('input_image_0').arrayBuffer()), bytes);
    return { image: reference };
  } }, { prompt: 'Edit', reference: bytes.toString('base64') });
  assert.equal(response.status, 200);
});

test('provider failures keep nested numeric details without logging the actual exception', async (context) => {
  const warn = context.mock.method(console, 'warn', () => {});
  const privateMarker = 'PRIVATE_MARKER_NOT_FOR_LOGS';
  const failureCases = [
    [{ cause: { errors: [{ code: '5004', message: privateMarker }], status: 400 } },
      'image_provider_input_rejected', 5004, 400],
    [new Error('InferenceUpstreamError: [3040] ' + privateMarker),
      'image_provider_busy', 3040, null],
    [{ code: 5000, statusCode: 502, message: privateMarker },
      'image_provider_unavailable', 5000, 502],
    [{ message: privateMarker + ' mentioned 3036 in prose' },
      'image_provider_unavailable', null, null],
  ];
  for (const [failure, reason, code, providerStatus] of failureCases) {
    let calls = 0;
    let credits = 0;
    const response = await editReferenceImage({ run: async () => {
      calls++;
      throw failure;
    } }, { prompt: privateMarker, reference }, {
      reserve: async () => 'reserved',
      recordFailure: async () => { credits++; },
      requestId: 'test-request-id',
    });
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { error: reason });
    assert.equal(calls, 1);
    assert.equal(credits, 1);
    const raw = warn.mock.calls.at(-1).arguments[0];
    assert.equal(raw.includes(privateMarker), false);
    assert.equal(raw.includes(reference), false);
    assert.deepEqual(JSON.parse(raw), {
      event: 'web_image_failure', reason, code, providerStatus,
      requestId: 'test-request-id', inputDimensions: [[1, 1]], width: 256, height: 256,
    });
  }
});

test('raw Workers AI responses preserve HTTP status and structured codes without exposing contents', async (context) => {
  const warn = context.mock.method(console, 'warn', () => {});
  const privateMarker = 'PRIVATE_MARKER_NOT_FOR_LOGS';
  const cases = [
    [Response.json({ internalCode: 3040, httpCode: 400, description: privateMarker }, { status: 429 }),
      503, 'image_provider_busy', 3040, 429],
    [Response.json({ errors: [{ code: '5004', message: privateMarker }] }, { status: 400 }),
      503, 'image_provider_input_rejected', 5004, 400],
    [new Response('<html>' + privateMarker, { status: 502 }),
      503, 'image_provider_unavailable', null, 502],
    [new Response(privateMarker.repeat(2_000), { status: 429 }),
      503, 'image_provider_busy', null, 429],
    [Response.json({ internalCode: 3036, description: privateMarker }, { status: 429 }),
      503, 'image_provider_free_quota_exhausted', 3036, 429],
    [Response.json({ description: privateMarker }, { status: 429 }),
      503, 'image_provider_busy', null, 429],
    [new Response(privateMarker.repeat(200_000)),
      502, 'invalid_image_result', null, null],
  ];
  for (const [result, status, reason, code, providerStatus] of cases) {
    let calls = 0;
    let credits = 0;
    const response = await editReferenceImage({ run: async () => { calls++; return result; } },
      { prompt: privateMarker, reference }, {
        reserve: async () => 'reserved',
        recordFailure: async () => { credits++; },
      });
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { error: reason });
    assert.equal(calls, 1);
    assert.equal(credits, 1);
    const raw = warn.mock.calls.at(-1).arguments[0];
    assert.equal(raw.includes(privateMarker), false);
    assert.equal(raw.includes(reference), false);
    assert.deepEqual(JSON.parse(raw), {
      event: 'web_image_failure', reason, code, providerStatus,
      inputDimensions: [[1, 1]], width: 256, height: 256,
    });
  }
});

test('3030 is treated as a final rejection, but only known wording confirms a filter', async (context) => {
  const warn = context.mock.method(console, 'warn', () => {});
  const privateMarker = 'PRIVATE_MARKER_NOT_FOR_LOGS';
  const cases = [
    [{ internalCode: 3030, description: 'Input prompt contains NSFW content. ' + privateMarker },
      'image_provider_content_refused'],
    [{ errors: [{ code: 3030, message: 'AiError: Your output has been flagged. ' + privateMarker }] },
      'image_provider_content_refused'],
    [{ internalCode: 3030, description: 'Model input is not valid: ' + privateMarker },
      'image_provider_input_rejected'],
    [{ internalCode: 3030, description: 'prompt is required. ' + privateMarker },
      'image_provider_input_rejected'],
    [{ internalCode: 3030, description: privateMarker + ' Your output has been flagged.' },
      'image_provider_request_rejected'],
  ];
  for (const [body, reason] of cases) {
    let calls = 0;
    let credits = 0;
    const ai = { run: async () => { calls++; return Response.json(body, { status: 400 }); } };
    const response = await editReferenceImage(ai, { prompt: privateMarker, reference }, {
      reserve: async () => 'reserved',
      recordFailure: async () => { credits++; },
    });
    assert.equal(response.status, 422);
    assert.deepEqual(await response.json(), { error: reason });
    assert.equal(calls, 1);
    assert.equal(credits, 1);
    const raw = warn.mock.calls.at(-1).arguments[0];
    assert.equal(raw.includes(privateMarker), false);
    assert.equal(raw.includes(reference), false);
    assert.deepEqual(JSON.parse(raw), {
      event: 'web_image_failure', reason, code: 3030, providerStatus: 400,
      inputDimensions: [[1, 1]], width: 256, height: 256,
    });
  }
});


test('comic canvas is stable while distinct source bytes and order are preserved', async () => {
  const a = Buffer.from(reference, 'base64');
  const b = Buffer.from(reference, 'base64');
  a.writeUInt32BE(480, 16); a.writeUInt32BE(320, 20);
  b.writeUInt32BE(320, 16); b.writeUInt32BE(480, 20);
  const comicCanvas = { width: 480, height: 320 };
  for (const ordered of [[a,b], [b], [b,a]]) {
    const response = await editReferenceImage({ run: async (_model, { multipart }) => {
      const form = await new Response(multipart.body, { headers: {
        'content-type': multipart.contentType,
      } }).formData();
      assert.equal(form.get('width'), '480');
      assert.equal(form.get('height'), '320');
      for (let i=0; i<ordered.length; i++) {
        assert.deepEqual(Buffer.from(await form.get('input_image_'+i).arrayBuffer()), ordered[i]);
      }
      assert.equal(form.get('input_image_'+ordered.length), null);
      return { image: reference };
    } }, { prompt: 'Synthetic panel', comicCanvas, references: ordered.map(p => p.toString('base64')) });
    assert.equal(response.status, 200);
    assert.deepEqual((await response.json()).comicCanvas, comicCanvas);
  }
  for (const opts of [{ comicCanvas: {width: 999, height: 256} }, {comicCanvas}]) {
    const guarded = await editReferenceImage({ run() { assert.fail('Unexpected inference'); } },
      {prompt:'Synthetic panel', reference, ...opts},
      opts.comicCanvas.width === 999 ? {} : {reserve: async () => assert.fail('Unexpected reserve')});
    assert.equal(guarded.status, 400);
  }
});
