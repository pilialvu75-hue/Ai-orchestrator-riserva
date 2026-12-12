import assert from 'node:assert/strict';
import test from 'node:test';
import { editReferenceImage, onRequest } from '../../functions/api/cantiere/image/edit.js';

const reference = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

test('private image edit pins FLUX and sends the source as multipart', async () => {
  const prompt = 'Make the red object blue.';
  let calls = 0;
  const ai = { run: async (model, { multipart }) => {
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
    return { image: reference };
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

test('Studio aspect presets send exact dimensions without changing the model or input', async () => {
  for (const [aspectRatio, width, height] of [
    ['1:1', '512', '512'], ['4:3', '512', '384'], ['3:4', '384', '512'],
    ['16:9', '512', '288'], ['9:16', '288', '512'],
  ]) {
    let calls = 0;
    let reservations = 0;
    const ai = { run: async (_model, { multipart }) => {
      calls++;
      const form = await new Response(multipart.body, {
        headers: { 'content-type': multipart.contentType },
      }).formData();
      assert.equal(form.get('width'), width);
      assert.equal(form.get('height'), height);
      assert.deepEqual(Buffer.from(await form.get('input_image_0').arrayBuffer()),
        Buffer.from(reference, 'base64'));
      return { image: reference };
    } };
    const response = await editReferenceImage(ai, { prompt: 'Edit', reference, aspectRatio }, {
      allowAspectRatio: true,
      reserve: async () => { reservations++; return 'reserved'; },
    });
    assert.equal(response.status, 200);
    assert.equal(calls, 1);
    assert.equal(reservations, 1);
  }
});

test('rejects unknown presets before quota reservation; Comic route cannot select Studio preset', async () => {
  const never = () => assert.fail('Unexpected provider or quota access');
  for (const aspectRatio of ['1920:1080', '__proto__', null, { width: 512, height: 512 }]) {
    const response = await editReferenceImage({ run: never }, { prompt: 'Edit', reference, aspectRatio },
      { allowAspectRatio: true, reserve: never });
    assert.equal(response.status, 400);
    assert.equal((await response.json()).error, 'invalid_image_aspect_ratio');
  }
  const comic = await editReferenceImage({ run: never },
    { prompt: 'Edit', references: [reference], aspectRatio: '1:1' }, { reserve: never });
  assert.equal(comic.status, 400);
});

test('unverified provider failure does not get labeled moderation or return sensitive provider strings', async () => {
  const ai = { run: async () => { throw Object.assign(new Error('private data'), { status: 403 }); } };
  const response = await editReferenceImage(ai, { prompt: 'Edit', reference });
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), { error: 'image_provider_unavailable' });
});

test('recognizes only provider-declared BFL moderation states and withholds details', async () => {
  for (const [run, status, code] of [
    [async () => ({ status: 'Request Moderated', detail: 'private value' }), 422, 'image_moderated'],
    [async () => { throw { status: 'Content Moderated', detail: 'private value' }; }, 422, 'image_moderated'],
    [async () => { throw new Error('Content Moderated'); }, 503, 'image_provider_unavailable'],
  ]) {
    const response = await editReferenceImage({ run }, { prompt: 'Edit', reference });
    assert.equal(response.status, status);
    assert.deepEqual(await response.json(), { error: code });
  }
});
