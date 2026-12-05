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
    assert.match(form.get('prompt'), /keep the same person, head pose, gaze/);
    assert.match(form.get('prompt'), /retain the original eyes, nose, ears/);
    assert.ok(form.get('prompt').endsWith(`Requested edit: ${prompt}`));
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

test('wide images retain their proportions when the shorter side is scaled up', async () => {
  const png = Buffer.from(reference, 'base64');
  png.writeUInt32BE(500, 16);
  png.writeUInt32BE(200, 20);
  const ai = { run: async (_model, { multipart }) => {
    const form = await new Response(multipart.body, {
      headers: { 'content-type': multipart.contentType },
    }).formData();
    assert.equal(form.get('width'), '640');
    assert.equal(form.get('height'), '256');
    return { image: reference };
  } };
  const response = await editReferenceImage(ai, {
    prompt: 'Aggiungi barba e baffi e rasa i capelli',
    reference: png.toString('base64'),
  });
  assert.equal(response.status, 200);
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
