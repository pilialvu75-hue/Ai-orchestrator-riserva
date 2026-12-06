import assert from 'node:assert/strict';
import test from 'node:test';
import { planComicStory, onRequest } from '../../functions/api/cantiere/comic/story.js';

const input = {
  where: 'In un giardino fantastico',
  event: 'I due amici scoprono una porta segreta.',
  characters: [
    { name: 'Luna', mode: 'photo', style: 'chibi' },
    { name: 'Milo', mode: 'automatic', style: 'storybook_doll' },
  ],
};

test('comic story uses only the approved Workers AI model with a bounded three-panel result', async () => {
  let calls = 0;
  const ai = { run: async (model, options) => {
    calls++;
    assert.equal(model, '@cf/google/gemma-4-26b-a4b-it');
    assert.equal(options.store, false);
    assert.equal(options.stream, false);
    assert.ok(options.max_tokens <= 1100);
    assert.match(options.messages[1].content, /porta segreta/);
    const panels = Array.from({ length: 3 }, (_, i) => ({
      scene: 'Vignetta ' + i,
      caption: 'Una nuova sorpresa',
      dialogue: i === 1 ? 'Guarda!' : '',
    }));
    return { choices: [{ finish_reason: 'stop',
      message: { content: JSON.stringify({ panels }) } }] };
  } };
  const response = await planComicStory(ai, input);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  const body = await response.json();
  assert.equal(body.panels.length, 3);
  assert.equal(body.panels[1].dialogue, 'Guarda!');
  assert.equal(calls, 1);
});

test('invalid input, overlong fields and arbitrary styles fail before using AI', async () => {
  const ai = { run: () => assert.fail('Unexpected inference') };
  for (const invalid of [
    { ...input, characters: [] },
    { ...input, event: 'a'.repeat(601) },
    { ...input, characters: [{ name: 'P', mode: 'automatic', style: 'untrusted' }] },
    { ...input, where: '' },
  ]) {
    const response = await planComicStory(ai, invalid);
    assert.equal(response.status, 400);
  }
});

test('unverified output is rejected; it is never presented as a comic', async () => {
  const invalid = await planComicStory({ run: async () => ({
    choices: [{ finish_reason: 'stop',
      message: { content: '{"panels":[{"scene":"one"}]}' } }],
  }) }, input);
  assert.equal(invalid.status, 502);
  const interrupted = await planComicStory({ run: async () => ({
    choices: [{ finish_reason: 'length', message: { content: '' } }],
  }) }, input);
  assert.equal(interrupted.status, 502);
});

test('origin mismatch is rejected before identity verification or inference', async () => {
  const response = await onRequest({
    env: { AIVEXUS_WEB_ORIGIN: 'https://aivexus.pages.dev' },
    request: new Request('https://aivexus.pages.dev/api/cantiere/comic/story', {
      method: 'POST',
      headers: { origin: 'https://foreign.example', 'content-type': 'application/json' },
      body: JSON.stringify(input),
    }),
  });
  assert.equal(response.status, 403);
});
