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
      scene: 'C1 and C2 in panel ' + i, castIndices: [0, 1],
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
      scene: (index % 2 ? 'C2' : 'C2 and C1') + ' in scene ' + index, castIndices: index % 2 ? [1] : [1, 0],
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
    assert.match(params.messages[0].content, /distinct canonical uppercase C labels/);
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
        scene: 'C1 in the north', castIndices: [0],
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
        panels: Array.from({length:3}, () => ({scene:'C1',castIndices})),
      }) } }],
    }) }, input);
    assert.equal(reply.status, 502);
  }
});

test('three-person story rejects scene/reference mismatch before returning any panels', async () => {
  const request = { ...input, characters: [
    ...input.characters, { name: 'Third', style: 'chibi', mode: 'photo' },
  ] };
  for (const [scene, castIndices] of [
    ['C1 meets C3', [0, 1]], // wrong physical image for C3
    ['C1 meets C2', [0, 1, 2]], // third reference lacks visible role
    ['C1 and C2 meet C3', [0, 1]], // extra unbound scene actor
    ['C1 meets C4', [0, 2]],
    ['C1 meets C03', [0, 2]],
    ['C1 meets c3', [0, 2]],
    ['Luna and Third meet', [0, 2]], // names alone are not bindings
  ]) {
    let calls = 0;
    const valid = { scene: 'C1 and C2 wait', castIndices: [0, 1] };
    const response = await planComicStory({ run: async (_model, params) => {
      calls++;
      assert.match(params.messages[0].content, /exactly equal castIndices/);
      assert.match(params.messages[0].content, /same setting and props/);
      return { choices: [{ finish_reason: 'stop', message: { content: JSON.stringify({
        panels: [valid, {scene, castIndices}, valid],
      }) } }] };
    } }, request);
    assert.equal(response.status, 502);
    assert.deepEqual(await response.json(), { error: 'comic_story_invalid' });
    assert.equal(calls, 1);
  }
});

test('three-person story permits genuine subsets and preserves a complete labelled scene', async () => {
  const request = { ...input, characters: [
    ...input.characters, { name: 'Third', style: 'chibi', mode: 'photo' },
  ] };
  const fullScene = 'C1 waits; '.padEnd(303, 'x') + ' C3 arrives now.';
  const panels = [
    { scene: 'C1 waits alone', castIndices: [0] },
    { scene: fullScene, castIndices: [2, 0], caption: 'Third arrives' },
    { scene: 'C2 and C3 talk', castIndices: [1, 2] },
  ];
  const response = await planComicStory({ run: async () => ({
    choices: [{ finish_reason: 'stop', message: { content: JSON.stringify({panels}) } }],
  }) }, request);
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.panels[1].scene, fullScene);
  assert.deepEqual(result.panels.map(p => p.castIndices), [[0], [2, 0], [1, 2]]);
});

test('photo story styles are additive and keep the same reference-only story model', async () => {
  for (const style of ['photo_color', 'photo_bw']) {
    const request = { ...input, characters: [{ ...input.characters[0], style }] };
    let calls = 0;
    const response = await planComicStory({ run: async (model, params) => {
      calls++;
      assert.equal(model, '@cf/google/gemma-4-26b-a4b-it');
      assert.equal(params.store, false);
      const {cast} = JSON.parse(params.messages[1].content);
      assert.deepEqual(cast, [{index: 0, label: 'C1', name: 'Luna', style}]);
      const panels = Array.from({length:3}, () => ({scene:'C1 in a room',castIndices:[0]}));
      return {choices:[{finish_reason:'stop',message:{content:JSON.stringify({panels})}}]};
    } }, request);
    assert.equal(response.status, 200);
    assert.equal(calls, 1);
  }
});
