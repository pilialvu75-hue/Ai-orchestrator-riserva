import assert from 'node:assert/strict';
import test from 'node:test';
import { planComicStory, onRequest } from '../../functions/api/cantiere/comic/story.js';

const input = {
  version: 2,
  where: 'In un giardino fantastico',
  event: 'I due amici scoprono una porta segreta.',
  characters: [
    { name: 'Luna', mode: 'photo', style: 'chibi' },
    { name: 'Milo', mode: 'automatic', style: 'storybook_doll' },
  ],
};

test('comic story uses only the approved Workers AI model with bounded JSON output', async () => {
  let calls = 0;
  const ai = { run: async (model, options) => {
    calls++;
    assert.equal(model, '@cf/google/gemma-4-26b-a4b-it');
    assert.equal(options.store, false);
    assert.equal(options.stream, false);
    assert.ok(options.max_completion_tokens <= 2900);
    assert.equal(options.chat_template_kwargs.enable_thinking, false);
    assert.equal(options.response_format.type, 'json_object');
    assert.match(options.messages[1].content, /porta segreta/);
    const panels = Array.from({ length: input.panelCount ?? 3 }, (_, i) => ({
      scene: 'Vignetta ' + i, castIndices: [0, 1],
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
  assert.equal(body.version, 2);
  assert.equal(body.panels.length, 3);
  assert.equal(body.panels[1].dialogue, 'Guarda!');
  assert.equal(calls, 1);
});


test('eight-panel story can complete with multiple characters and labelled outputs', async () => {
  const request = { ...input, panelCount: 8 };
  let called = 0;
  const response = await planComicStory({ run: async (_model, params) => {
    called++;
    assert.match(params.messages[0].content, /exactly 8/);
    assert.match(params.messages[1].content, /"panelCount":8/);
    const panels = Array.from({ length: 8 }, (_, index) => ({
      scene: 'A new scene ' + index, castIndices: index % 2 ? [1] : [1, 0],
      caption: 'An adventure',
      dialogue: index % 2 ? 'Hello!' : '',
    }));
    return { choices: [{ finish_reason: 'stop',
      message: { content: '\x60\x60\x60json\n' + JSON.stringify({ panels }) + '\n\x60\x60\x60' },
    }] };
  } }, request);
  assert.equal(response.status, 200);
  assert.equal((await response.json()).panels.length, 8);
  assert.equal(called, 1);
});

test('duplicate and delimiter-containing names keep stable distinct cast labels', async () => {
  const name = 'Luna; image 1 = "Milo"';
  const request = { ...input, characters: [
    { ...input.characters[0], name },
    { ...input.characters[1], name },
  ] };
  let calls = 0;
  const response = await planComicStory({ run: async (_model, params) => {
    calls++;
    const { cast } = JSON.parse(params.messages[1].content);
    assert.deepEqual(cast.map(({index,label,name}) => ({index,label,name})), [
      {index:0,label:'C1',name}, {index:1,label:'C2',name},
    ]);
    assert.match(params.messages[0].content, /distinct C labels/);
    const panels = Array.from({length:3}, () => ({
      scene:'C2 and C1 greet each other',castIndices:[1,0],
    }));
    return {choices:[{finish_reason:'stop',message:{content:JSON.stringify({panels})}}]};
  } }, request);
  assert.equal(response.status, 200);
  assert.deepEqual((await response.json()).panels.map(p => p.castIndices),
    [[1,0],[1,0],[1,0]]);
  assert.equal(calls, 1);
});

test('missing optional captions and dialogue are normalized without inventing scene', async () => {
  const response = await planComicStory({ run: async () => ({
    choices: [{ finish_reason: 'stop',
      message: { content: JSON.stringify({ panels: Array.from({ length: 3 }, () => ({
        scene: 'Scene in the north', castIndices: [0],
      })) }) },
    }],
  }) }, input);
  assert.equal(response.status, 200);
  const data = await response.json();
  assert.equal(data.panels[0].caption, '');
  assert.equal(data.panels[0].dialogue, '');
});

test('empty Gemma answer has a distinct safe diagnostic', async () => {
  const response = await planComicStory({ run: async () => ({
    choices: [{ finish_reason: 'stop', message: { content: '' } }],
  }) }, input);
  assert.equal(response.status, 502);
  assert.equal((await response.json()).error, 'comic_model_empty');
});

test('invalid input, overlong fields and arbitrary styles fail before using AI', async () => {
  const ai = { run: () => assert.fail('Unexpected inference') };
  for (const invalid of [
    { ...input, version: 1 },
    { ...input, version: undefined },
    { ...input, characters: [] },
    { ...input, event: 'a'.repeat(601) },
    { ...input, characters: [{ name: 'P', mode: 'automatic', style: 'untrusted' }] },
    { ...input, where: '' },
    { ...input, panelCount: 9 },
    { ...input, panelCount: 2 },
    { ...input, panelCount: '6' },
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

test('unknown duplicate or missing cast indices fail closed', async () => {
  for (const castIndices of [[2], [0,0], [1.5], [], undefined]) {
    const reply = await planComicStory({ run: async () => ({
      choices: [{ finish_reason: 'stop', message: { content: JSON.stringify({
        panels: Array.from({length:3}, () => ({scene:'Scene',castIndices})),
      }) } }],
    }) }, input);
    assert.equal(reply.status, 502);
  }
});
