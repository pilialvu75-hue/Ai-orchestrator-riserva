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
    { ...input, language: 'unknown' },
    { ...input, language: { code:'fr' } },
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
    assert.deepEqual(await response.json(), { error: 'comic_story_invalid', validationStage:'cast', panel:2 });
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

const continuityInput = {...input, characters:[...input.characters,{name:'Third',style:'photo_bw',mode:'photo'}]};
const stableContinuity = {
  locations:[{id:'L1',description:'Living room'}, {id:'L2',description:'Corridor'}],
  props:[{id:'P1',description:'Square table'}, {id:'P2',description:'Playing cards'},
    {id:'P3',description:'Round table'}],
  wardrobe:[{id:'W1',castIndex:0,description:'Navy outfit'}, {id:'W2',castIndex:0,description:'Red outfit'}],
};
function state(locationId='L1',propIds=['P1','P2'],wardrobeIds=['W1'],transition='') {
  return {locationId,propIds,wardrobeIds,transition};
}
function panel(scene,castIndices,state) { return {scene,castIndices,state}; }
async function stateStory(continuity,panels) {
  return planComicStory({run:async(_model,params)=>{
    assert.match(params.messages[0].content,/Define every stable descriptor once/);
    assert.match(params.messages[0].content,/Never infer wardrobe from unseen photos/);
    return {choices:[{finish_reason:'stop',message:{content:JSON.stringify({continuity,panels})}}]};
  }},continuityInput);
}

test('stable location/props are reused across panels; explicit transition is allowed',async()=>{
  const panels=[
    panel('C1 and C2 play',[0,1],state()),
    panel('C3 joins C1',[0,2],state('L1',['P2','P1'])),
    panel('C1 walks with C3',[0,2],state('L2',[],['W1'],'They move to corridor; table and cards not visible')),
  ];
  const response=await stateStory(stableContinuity,panels);
  assert.equal(response.status,200);
  const body=await response.json();
  assert.deepEqual(body.continuity,stableContinuity);
  assert.deepEqual(body.panels.map(row=>row.state),panels.map(row=>row.state));
});

test('unexplained location, prop or returning wardrobe changes are rejected',async()=>{
  const first=panel('C1 and C2 play',[0,1],state());
  const last=panel('C1 plays again',[0],state());
  for(const middle of [
    panel('C1 continues',[0],state('L2')),
    panel('C1 continues',[0],state('L1',['P3','P2'])),
    panel('C1 continues',[0],state('L1',['P1'])),
    panel('C1 continues',[0],state('L1',['P1','P2'],['W2'])),
    panel('C1 continues',[0],state('L1',['P4'])),
    panel('C2 continues',[1],state('L1',['P1','P2'],['W1'])),
    panel('C1 continues',[0],state('L1',['P1','P1'])),
  ]) {
    const response=await stateStory(stableContinuity,[first,middle,last]);
    assert.equal(response.status,502);
    const diagnostic=await response.json();
    assert.equal(diagnostic.error,'comic_story_invalid');
    assert.equal(diagnostic.validationStage,'continuity');
    assert.equal(diagnostic.panel,2);
  }
  const returning=[
    first,panel('C2 waits',[1],state('L1',['P1','P2'],[])),
    panel('C1 returns',[0],state('L1',['P1','P2'],['W2'])),
  ];
  assert.equal((await stateStory(stableContinuity,returning)).status,502);
  returning[2].state.transition='Changes clothes before returning';
  assert.equal((await stateStory(stableContinuity,returning)).status,200);
});

test('stable descriptor IDs cannot be duplicated or redefined; legacy remains readable',async()=>{
  const panelRows=Array.from({length:3},()=>panel('C1 plays',[0],state()));
  const duplicate={...stableContinuity,props:[{id:'P1',description:'Square table'},{id:'P1',description:'Round table'}]};
  assert.equal((await stateStory(duplicate,panelRows)).status,502);
  assert.equal((await stateStory(null,panelRows)).status,502);
  assert.equal((await stateStory(stableContinuity,panelRows.map(row=>({...row,state:undefined})))).status,502);
  const legacy=await stateStory(null,panelRows.map(row=>({...row,state:undefined})));
  assert.equal(legacy.status,200);
  const body=await legacy.json();
  assert.equal('continuity' in body,false);
  assert.equal('state' in body.panels[0],false);
});

test('optional speaker suggestions bind only visible cast and preserve legacy dialogue', async () => {
  const request = {...input, characters:[...input.characters, {name:'Third',style:'photo_bw',mode:'photo'}]};
  const panels = [
    {scene:'C1 and C3 talk',castIndices:[2,0],dialogue:'Hello\nGood day',
      speeches:[{speakerIndex:0,text:'Hello'},{speakerIndex:2,text:'Good day'}]},
    {scene:'C2 waits',castIndices:[1],dialogue:'Old dialogue'},
    {scene:'C1 waits',castIndices:[0],dialogue:'',speeches:[]},
  ];
  const response = await planComicStory({run: async (_model, params) => {
    assert.match(params.messages[0].content, /Do not invent visual placement/);
    return {choices:[{finish_reason:'stop',message:{content:JSON.stringify({panels})}}]};
  }}, request);
  assert.equal(response.status,200);
  const body=await response.json();
  assert.deepEqual(body.panels[0].speeches,panels[0].speeches);
  assert.equal(body.panels[0].dialogue,panels[0].dialogue);
  assert.equal(body.panels[1].dialogue,'Old dialogue');
  assert.equal('speeches' in body.panels[1],false);
  assert.equal('speeches' in body.panels[2],false);
});

test('wrong, blank or inconsistent speech suggestions fail before any panel output', async () => {
  const request = {...input,characters:[...input.characters,{name:'Third',style:'chibi',mode:'photo'}]};
  for (const [dialogue,speeches] of [
    ['Hello',[{speakerIndex:1,text:'Hello'}]], // C2 is not visible in scene
    ['Hello',[{speakerIndex:'0',text:'Hello'}]],
    ['Hello',[{speakerIndex:0,text:' '}]],
    ['Hello',[{speakerIndex:0,text:' Hello '}]],
    ['Hello',[{speakerIndex:0,text:'Different'}]],
    ['Hello',[]],
    ['A\nB\nC',[{speakerIndex:0,text:'A'},{speakerIndex:2,text:'B'},{speakerIndex:0,text:'C'}]],
    ['Hello',{speakerIndex:0,text:'Hello'}],
  ]) {
    const panels=Array.from({length:3},()=>({scene:'C1 and C3 talk',castIndices:[0,2],dialogue,speeches}));
    const response=await planComicStory({run:async()=>({choices:[{finish_reason:'stop',
      message:{content:JSON.stringify({panels})}}]})},request);
    assert.equal(response.status,502);
    assert.deepEqual(await response.json(),{error:'comic_story_invalid', validationStage:'speech', panel:1});
  }
});

test('speech and continuity coexist without additional calls or weakening either gate',async()=>{
  const rows=[
    {...panel('C1 and C3 talk',[0,2],state()),dialogue:'Hello',speeches:[{speakerIndex:2,text:'Hello'}]},
    {...panel('C2 waits',[1],state('L1',['P1','P2'],[])),dialogue:'Old dialogue'},
    {...panel('C1 waits',[0],state()),dialogue:'',speeches:[]},
  ];
  let calls=0;
  async function run(panels,continuity=stableContinuity){
    return planComicStory({run:async(_,params)=>{
      calls++;
      assert.match(params.messages[0].content,/Add continuity/);
      assert.match(params.messages[0].content,/Do not invent visual placement/);
      return {choices:[{finish_reason:'stop',message:{content:JSON.stringify({panels,continuity})}}]};
    }},continuityInput);
  }
  const response=await run(rows);
  assert.equal(response.status,200);
  const body=await response.json();
  assert.deepEqual(body.continuity,stableContinuity);
  assert.deepEqual(body.panels[0].speeches,rows[0].speeches);
  assert.deepEqual(body.panels[0].state,rows[0].state);
  assert.equal(body.panels[1].dialogue,'Old dialogue');
  assert.equal('speeches' in body.panels[1],false);
  assert.equal('speeches' in body.panels[2],false);
  assert.equal(calls,1);
  assert.equal((await run([{...rows[0],speeches:[{speakerIndex:1,text:'Hello'}]},...rows.slice(1)])).status,502);
  assert.equal((await run([rows[0],{...rows[1],state:{...rows[1].state,locationId:'L2'}},rows[2]])).status,502);
  assert.equal(calls,3);
});


test('French one-cast three-panel request keeps language and exact valid storyboard', async () => {
  const request = {version:2, where:'Piscine', event:'On nage puis on se repose.', panelCount:3,
    language:'fr', characters:[{name:'Personnage test',mode:'automatic',style:'chibi'}]};
  const panels = ['C1 entre dans la piscine','C1 nage','C1 se repose'].map(scene=>({
    scene, castIndices:[0], caption:'À la piscine', dialogue:'Bonjour !',
  }));
  for (const [language, name] of [['fr','French'],['it','Italian'],['en','English'],['es','Spanish']]) {
    let calls=0;
    const response=await planComicStory({run:async(_,params)=>{
      calls++;
      assert.match(params.messages[0].content,new RegExp('speech balloons in '+name));
      assert.match(params.messages[0].content,/omit speeches entirely \(not an empty array\)/);
      assert.equal(JSON.parse(params.messages[1].content).language,language);
      return {choices:[{finish_reason:'stop',message:{content:JSON.stringify({panels})}}]};
    }},{...request,language});
    assert.equal(response.status,200);
    assert.deepEqual((await response.json()).panels,panels);
    assert.equal(calls,1);
  }
  const invalidCases=[
    ['this is not json','json',undefined],
    [JSON.stringify({panels:panels.slice(0,2)}),'panel_count',undefined],
    [JSON.stringify({panels:[panels[0],{...panels[1],scene:''},panels[2]]}),'panel_fields',2],
    [JSON.stringify({panels:[panels[0],{...panels[1],castIndices:[1]},panels[2]]}),'cast',2],
    [JSON.stringify({panels:[panels[0],{...panels[1],speeches:[]},panels[2]]}),'speech',2],
    [JSON.stringify({panels:[panels[0],{...panels[1],state:{locationId:'L1'}},panels[2]]}),'continuity',2],
  ];
  for(const [text,validationStage,panel] of invalidCases) {
    let calls=0;
    const response=await planComicStory({run:async()=>{
      calls++;
      return {choices:[{finish_reason:'stop',message:{content:text}}]};
    }},request);
    assert.equal(response.status,502);
    assert.deepEqual(await response.json(),{error:'comic_story_invalid',validationStage,
      ...(validationStage==='continuity'?{continuityReason:'continuity_missing'}:{}),
      ...(panel==null?{}:{panel})});
    assert.equal(calls,1);
  }
});


const riceStoryInput = {
  version: 2, where: 'gg',
  event: 'mangia una scodella di riso giapponese con delle bacchetta.',
  panelCount: 4, language: 'it',
  characters: [{ name: 'Synthetic character', mode: 'photo', style: 'manga' }],
};
const riceContinuity = {
  locations: [{ id:'L1', description:'gg' }],
  props: [{ id:'P1', description:'Scodella di riso' },
    { id:'P2', description:'Bacchette' }],
  wardrobe: [],
};
const ricePanels = [
  'C1 si siede con la scodella e le bacchette.',
  'C1 raccoglie il riso con le bacchette.',
  'C1 assaggia il riso.',
  'C1 sorride con la scodella e le bacchette.',
].map(scene => ({ scene, castIndices:[0], caption:'', dialogue:'',
  state:{ locationId:'L1', propIds:['P1','P2'] } }));
async function riceStory(continuity,panels) {
  let calls=0;
  const response=await planComicStory({run:async(_,params)=>{
    calls++;
    const user=JSON.parse(params.messages[1].content);
    assert.equal(user.location,riceStoryInput.where);
    assert.equal(user.event,riceStoryInput.event);
    assert.equal(user.panelCount,4);
    return {choices:[{finish_reason:'stop',
      message:{content:JSON.stringify({continuity,panels})}}]};
  }},riceStoryInput);
  assert.equal(calls,1);
  return response;
}
test('four-panel one-person scene restores only forced empty wardrobe and unchanged transition',async()=>{
  const response=await riceStory(riceContinuity,ricePanels);
  assert.equal(response.status,200);
  const story=await response.json();
  assert.deepEqual(story.continuity,riceContinuity);
  assert.deepEqual(story.panels,ricePanels.map(panel=>({...panel,
    state:{...panel.state,wardrobeIds:[],transition:''}})));
});
test('omitted props only normalize when the explicit prop dictionary is empty',async()=>{
  const noProps={...riceContinuity,props:[]};
  const panels=ricePanels.map(p=>({...p,scene:'C1 sorride.',state:{locationId:'L1'}}));
  assert.equal((await riceStory(riceContinuity,panels)).status,502);
  const response=await riceStory(noProps,panels);
  assert.equal(response.status,200);
  assert.deepEqual((await response.json()).panels.map(p=>p.state),
    panels.map(()=>({locationId:'L1',propIds:[],wardrobeIds:[],transition:''})));
});
test('never repairs an unknown or contradictory reference or missing change reason',async()=>{
  for (const [continuity, state] of [
    [riceContinuity,{locationId:'L2',propIds:['P1','P2']}],
    [riceContinuity,{locationId:'L1',propIds:['P1']}],
    [riceContinuity,{locationId:'L1',propIds:['P1','P3']}],
    [riceContinuity,{locationId:'L1',propIds:['P1','P1']}],
    [riceContinuity,{locationId:'L1',propIds:['P1','P2'],wardrobeIds:null}],
    [riceContinuity,{locationId:'L1',propIds:['P1','P2'],transition:null}],
    [riceContinuity,{propIds:['P1','P2']}],
    [{...riceContinuity,wardrobe:[{id:'W1',castIndex:0,description:'Kimono'}]},
      {locationId:'L1',propIds:['P1','P2']}],
  ]) {
    const response=await riceStory(continuity,[ricePanels[0],
      {...ricePanels[1],state},...ricePanels.slice(2)]);
    assert.equal(response.status,502);
    const diagnostic=await response.json();
    assert.equal(diagnostic.error,'comic_story_invalid');
    assert.equal(diagnostic.validationStage,'continuity');
    assert.ok(diagnostic.panel===1||diagnostic.panel===2);
  }
});
test('empty location and action are rejected before invoking the model',async()=>{
  for(const key of ['where','event']) {
    const response=await planComicStory({run:async()=>assert.fail('no provider call')},
      {...riceStoryInput,[key]:'   '});
    assert.equal(response.status,400);
  }
});

test('valid referenced changes still require explicit transition even when syntax is omitted',async()=>{
  const base=ricePanels.map(p=>({...p,state:{...p.state,wardrobeIds:[],transition:''}}));
  const twoLocations={...riceContinuity,locations:[...riceContinuity.locations,
    {id:'L2',description:'Un altro luogo'}]};
  const changed=base.map((p,i)=>i===1?{...p,state:{locationId:'L2',propIds:['P1','P2']}}:p);
  assert.equal((await riceStory(twoLocations,changed)).status,502);
  const twoOutfits={...riceContinuity,wardrobe:[
    {id:'W1',castIndex:0,description:'Abito semplice'},
    {id:'W2',castIndex:0,description:'Abito diverso'}]};
  const clothes=base.map((p,i)=>({...p,state:{locationId:'L1',propIds:['P1','P2'],
    wardrobeIds:[i===1?'W2':'W1']}}));
  assert.equal((await riceStory(twoOutfits,clothes)).status,502);
});

test('continuity rejection gives only enumerated reason and optional one-based panel',async()=>{
  const base=ricePanels.map(p=>({...p,state:{...p.state,wardrobeIds:[],transition:''}}));
  const row=state=>[base[0],{...base[1],state},...base.slice(2)];
  const wardrobe={...riceContinuity,wardrobe:[
    {id:'W1',castIndex:0,description:'Private costume details'},
    {id:'W2',castIndex:0,description:'Other details'}]};
  const rowsWithClothes=base.map(p=>({...p,state:{...p.state,wardrobeIds:['W1']}}));
  const cases=[
    [null,base,'continuity_missing',1],
    [[],base,'continuity_shape'],
    [{...riceContinuity,locations:[]},base,'locations_invalid'],
    [{...riceContinuity,props:[{id:'P9',description:'private details'}]},base,'props_invalid'],
    [{...riceContinuity,wardrobe:[{id:'W1',castIndex:9,description:'private details'}]},base,'wardrobe_invalid'],
    [riceContinuity,row(undefined),'panel_state_missing',2],
    [riceContinuity,row({...base[1].state,locationId:'PRIVATE_VALUE'}),'unknown_location',2],
    [riceContinuity,row({...base[1].state,propIds:['PRIVATE_VALUE']}),'prop_refs_invalid',2],
    [riceContinuity,row({...base[1].state,wardrobeIds:['PRIVATE_VALUE']}),'wardrobe_refs_invalid',2],
    [riceContinuity,row({...base[1].state,transition:null}),'transition_invalid',2],
    [wardrobe,[rowsWithClothes[0],{...rowsWithClothes[1],
      state:{...rowsWithClothes[1].state,wardrobeIds:['W1','W2']}},...rowsWithClothes.slice(2)],
      'wardrobe_actor_invalid',2],
    [riceContinuity,[{...base[0],state:{...base[0].state,transition:'Private detail'}},...base.slice(1)],
      'initial_transition_invalid',1],
    [riceContinuity,row({...base[1].state,propIds:['P1']}),'transition_missing_for_change',2],
  ];
  for (const [continuity,panels,continuityReason,panel] of cases) {
    const response=await riceStory(continuity,panels);
    assert.equal(response.status,502);
    assert.deepEqual(await response.json(),{error:'comic_story_invalid',validationStage:'continuity',
      continuityReason,...(panel==null?{}:{panel})});
  }
});

test('only exact recovery capability can return a state-stripped draft; cached clients remain 502',async()=>{
  for (const style of ['manga','photo_color','photo_bw']) {
    for (const capability of [undefined,0,'1',true,1]) {
      const modern=capability===1;
      const request={...riceStoryInput,characters:[{...riceStoryInput.characters[0],style}],
        ...(capability===undefined?{}:{continuityRecoveryReview:capability})};
      const good={scene:'C1 eats rice',caption:'Caption',dialogue:'Hello',castIndices:[0],
        speeches:[{speakerIndex:0,text:'Hello'}],
        state:{locationId:'L1',propIds:['P1','P2'],wardrobeIds:[],transition:''}};
      const valid=Array.from({length:4},()=>({...good}));
      const broken=[valid[0],{...good,state:{...good.state,propIds:['P1']}},...valid.slice(2)];
      const ordinary=valid.map(({state,...base})=>base);
      const cases=[
        [{continuity:riceContinuity,panels:broken},modern?200:502,'transition_missing_for_change',2],
        [{continuity:riceContinuity,panels:valid},200,null,null],
        [{panels:ordinary},200,null,null],
        [{continuity:riceContinuity,panels:[valid[0],{...valid[1],state:undefined},...valid.slice(2)]},modern?200:502,'panel_state_missing',2],
        [{continuity:riceContinuity,panels:[valid[0],{...valid[1],castIndices:[1]},...valid.slice(2)]},502,null,null],
        [{continuity:riceContinuity,panels:[valid[0],{...valid[1],speeches:[{speakerIndex:1,text:'Hello'}]},...valid.slice(2)]},502,null,null],
        [{continuity:riceContinuity,panels:[valid[0],{...valid[1],scene:''},...valid.slice(2)]},502,null,null],
      ];
      for (const [story,status,reason,panel] of cases) {
        let calls=0;
        const response=await planComicStory({run:async(_,params)=>{
          calls++; assert.equal(params.store,false);
          assert.equal(JSON.parse(params.messages[1].content).location,request.where);
          assert.ok(!Object.hasOwn(JSON.parse(params.messages[1].content),'continuityRecoveryReview'));
          return {choices:[{finish_reason:'stop',message:{content:JSON.stringify(story)}}]};
        }},request);
        assert.equal(calls,1);assert.equal(response.status,status);
        const body=await response.json();
        if(reason && modern) {
          assert.deepEqual(body,{version:2,panels:ordinary,recoveryNeedsReview:true,
            continuityReason:reason,panel,model:'@cf/google/gemma-4-26b-a4b-it'});
        } else if(reason) {
          assert.deepEqual(body,{error:'comic_story_invalid',validationStage:'continuity',
            continuityReason:reason,panel});
        } else if(status===200) {
          assert.equal('recoveryNeedsReview' in body,false);
          assert.deepEqual(body.panels,story.panels);
        } else {
          assert.equal(body.error,'comic_story_invalid');
          assert.equal('recoveryNeedsReview' in body,false);
          assert.equal('panels' in body,false);
        }
      }
    }
  }
});
