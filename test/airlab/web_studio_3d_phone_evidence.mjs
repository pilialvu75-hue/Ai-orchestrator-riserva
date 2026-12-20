import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createStudio3dPhoneEvidence } from '../../scripts/web/studio_3d_phone_evidence.mjs';
import { planStudio3dBrief } from '../../scripts/web/studio_3d_brief_plan.mjs';
import { runStudio3dGeometryJob } from '../../scripts/web/run_studio_3d_geometry_job.mjs';

const pages = {
  'support.apple.com': '<h1>iPhone 15 - Tech Specs</h1><p>Width: 2.82 inches (71.6 mm)</p><p>Height: 5.81 inches (147.6 mm)</p><p>Depth: 0.31 inch (7.80 mm)</p>',
  'www.samsung.com': '<h1>Galaxy S24 FE</h1><dl><dt>Dimension (HxWxD, mm)</dt><dd>162.0 x 77.3 x 8.0</dd></dl>',
};
const modelCheck = async (result, width, depth) => {
  const d = await result;
  assert.equal(d.state, 'dimensions');
  assert.equal(d.width, width);
  assert.equal(d.depth, depth);
  assert.equal(d.kind, 'manufacturer_bare_device');
  assert.match(d.source, /^https:\/\//);
};

test('only the exact known model yields a checked manufacturer link', async () => {
  const urls = [];
  const resolve = createStudio3dPhoneEvidence({ async fetchImpl(url, options) {
    urls.push(url);
    assert.equal(options.redirect, 'error');
    return new Response(pages[new URL(url).hostname], {headers:{'content-type':'text/html'}});
  } });
  await modelCheck(resolve({description:'Crea un supporto per iPhone 15.'}), 71.6, 7.8);
  await modelCheck(resolve({description:'Voglio un supporto telefono', followUp:'Galaxy S24 FE senza cover'}), 77.3, 8);
  const missing = await resolve({description:'Voglio un supporto per il telefono'});
  assert.match(missing.question, /modello/);
  const unknown = await resolve({description:'Voglio un supporto per iPhone 15 Pro'});
  assert.match(unknown.question, /largo e spesso/);
  const caseFit = await resolve({description:'Voglio un supporto per iPhone 15 con cover'});
  assert.match(caseFit.question, /custodia/);
  assert.deepEqual(await resolve({description:'Voglio un supporto per iPhone 15 con cover',followUp:'larghezza 75 mm, spessore 11 mm'}), {
    state:'dimensions', width:75, depth:11, kind:'measured',
  });
  assert.equal(await resolve({description:'Voglio un vaso svasato di altezza 80 mm'}), null);
  assert.equal(urls.length, 2);
});

test('wrong or unavailable manufacturer page is not treated as fit evidence', async () => {
  for (const response of [
    () => new Response(pages['www.samsung.com'], {headers:{'content-type':'text/html'}}),
    () => new Response('Unavailable', {status:503}),
    () => new Response(pages['support.apple.com'] + '<b>Width: 78 mm</b>', {headers:{'content-type':'text/html'}}),
  ]) {
    const resolve = createStudio3dPhoneEvidence({fetchImpl: response});
    assert.match((await resolve({description:'supporto per iPhone 15'})).question, /largo e spesso/);
  }
});

test('planner consumes checked dimensions and returns provenance independently of model output', async () => {
  const resolvePhoneEvidence = createStudio3dPhoneEvidence({
    fetchImpl: () => new Response(pages['support.apple.com'], {headers:{'content-type':'text/html'}}),
  });
  const result = await planStudio3dBrief({
    description: 'Supporto per telefono iPhone 15',
    resolvePhoneEvidence,
    complete: messages => {
      assert.deepEqual(JSON.parse(messages[1].content).verifiedPhoneDimensionsMm, {width:71.6,depth:7.8,height:147.6});
      return JSON.stringify({state:'plan',assumptions:[],shape:{op:'difference',
        solid:{op:'cuboid',size:[84,32,12]},
        cut:{op:'translate',offset:[5.5,10,5],child:{op:'cuboid',size:[73,9,10]}},
      }});
    },
  });
  assert.equal(result.state, 'draft');
  assert.equal(result.phoneDimensions.model, 'iPhone 15');
  assert.match(result.phoneDimensions.source, /support\.apple\.com/);
});


const s24 = () => createStudio3dPhoneEvidence({
  fetchImpl: () => new Response(pages['www.samsung.com'], {headers:{'content-type':'text/html'}}),
});
const carrier = {op:'cuboid', size:[90,28,12]};
const withSlot = (w, d, z = 4, cutHeight = 10) => ({op:'difference', solid:carrier,
  cut:{op:'translate', offset:[5,9,z], child:{op:'cuboid', size:[w,d,cutHeight]}}});
const planned = (description, shape, options = {}) => planStudio3dBrief({
  description, resolvePhoneEvidence:s24(), locale:'fr', ...options,
  complete: () => JSON.stringify({state:'plan',assumptions:[],shape}),
});
const fullSlot = 'Un socle pour mon téléphone Galaxy S24 FE sans housse, avec une fente sur toute la largeur';

test('full-width S24 FE slot checks the opening independently of manufacturer provenance', async () => {
  const valid = await planned(fullSlot, withSlot(78,9));
  assert.equal(valid.state,'draft');
  assert.equal(valid.phoneDimensions.width,77.3);
  assert.deepEqual(valid.phoneFit,{state:'opening_checked',openingMm:[78,9],requestedClearanceMm:0.4});
  for (const shape of [withSlot(50,5), carrier, withSlot(78,9,4,7), withSlot(78,9,-1,15), {
    ...withSlot(78,9), cut:{...withSlot(78,9).cut, child:{op:'cylinder', diameter:78,height:10}},
  }]) {
    assert.deepEqual(await planned(fullSlot,shape),{state:'constraint_mismatch',constraint:'phone_slot'});
  }
  assert.equal((await planned(fullSlot.replace('toute la largeur','une partie de la largeur'),carrier)).phoneFit.state,'dimensions_only');
});

test('explicit total and per-side clearances override the baseline and ambiguity asks once', async () => {
  assert.equal((await planned(fullSlot + '; 0,7 mm de jeu total',withSlot(78,9))).state,'draft');
  assert.equal((await planned(fullSlot + '; 0,5 mm de jeu par côté',withSlot(78,9))).constraint,'phone_slot');
  assert.equal((await planned(fullSlot + '; jeu par côté : 0,5 mm',withSlot(79,9))).state,'draft');
  const clarify = await planned(fullSlot + '; 1 mm de jeu',withSlot(80,10));
  assert.match(clarify.question,/au total ou par côté/);
  assert.equal((await planned(fullSlot + '; fente inclinée',withSlot(80,10))).constraint,'phone_slot');
});

test('French phone stand asks for model or measurements over the case before calling the model', async () => {
  const resolve = s24();
  assert.match((await resolve({description:'Un socle pour mon téléphone',locale:'fr'})).question,/modèle exact/);
  assert.match((await resolve({description:'Un socle pour mon téléphone Galaxy S24 FE avec une housse',locale:'fr'})).question,/largeur et l’épaisseur/);
  const d = await resolve({description:'Un socle pour mon téléphone Galaxy S24 FE avec une housse',
    followUp:'largeur 80 mm, épaisseur 11 mm',locale:'fr'});
  assert.deepEqual(d,{state:'dimensions',width:80,depth:11,kind:'measured'});
  assert.equal((await resolve({description:'Un socle pour mon téléphone Galaxy S24 FE sans housse',locale:'fr'})).kind,'manufacturer_bare_device');
});

test('OpenSCAD exports the checked rectangular recess, not a solid block', {
  skip: process.env.VERIFY_OPENSCAD !== '1',
}, async () => {
  const valid = await planned(fullSlot,withSlot(78,9));
  const {manifest} = await runStudio3dGeometryJob(valid.geometry);
  assert.deepEqual(manifest.boundsMm, [[0,0,0],[90,28,12]]);
  assert.ok(Math.abs(manifest.verification.volumeMm3 - (90*28*12 - 78*9*8)) < 0.1);
  assert.equal(manifest.fitAndPrintabilityVerified,false);
});


const measuredVaseBrief = 'Crea un vaso cavo aperto in alto, alto 80 mm, diametro esterno alla base 40 mm e alla bocca 60 mm, pareti 3 mm e fondo pieno 4 mm.';
const measuredStandBrief = 'Crea un supporto verticale da scrivania per Samsung Galaxy S24 senza cover, con fessura rettangolare su tutta la larghezza, gioco totale 0,4 mm, fondo pieno, base larga 90 mm profonda 70 mm e alta 25 mm.';
const exactVaseCorrection = 'Correzione: altezza 120 mm e fondo pieno 6 mm.';
const exactStandCorrection = 'Correzione: base larga 105 mm profonda 74,5 mm e alta 30 mm.';

test('measured Italian vase and S24 support produce validated plans without model retries', async () => {
  const complete = () => { throw new Error('inference must not run for fully measured geometry'); };
  const resolvePhoneEvidence = createStudio3dPhoneEvidence({fetchImpl: async () => new Response('', {status:503})});
  const vase = await planStudio3dBrief({description:measuredVaseBrief, complete});
  assert.equal(vase.state,'draft');
  const stand = await planStudio3dBrief({description:measuredStandBrief, complete, resolvePhoneEvidence});
  assert.equal(stand.state,'draft');
  assert.deepEqual(stand.phoneFit.openingMm,[71,8]);
  assert.equal(stand.phoneDimensions.model,'Galaxy S24');
  assert.match(stand.phoneDimensions.source,/samsung\.com/);
  if (process.env.VERIFY_OPENSCAD === '1') {
    for (const draft of [vase,stand]) {
      const rendered = await runStudio3dGeometryJob(draft.geometry,{compact:true});
      assert.equal(rendered.manifest.verification.closed,true);
      assert.ok(rendered.manifest.verification.triangles * 50 + 84 <= 65536);
    }
  }
});


async function correctedMeasuredDrafts() {
  let modelCalls = 0;
  const complete = () => { modelCalls++; throw new Error('inference must not run for fully measured corrections'); };
  const resolvePhoneEvidence = createStudio3dPhoneEvidence({fetchImpl: async () => new Response('', {status:503})});
  const vase = await planStudio3dBrief({
    description:measuredVaseBrief, followUp:exactVaseCorrection, complete,
  });
  const stand = await planStudio3dBrief({
    description:measuredStandBrief, followUp:exactStandCorrection, complete, resolvePhoneEvidence,
  });
  assert.equal(modelCalls, 0);
  assert.equal(vase.state, 'draft');
  assert.equal(stand.state, 'draft');
  return {vase, stand};
}

test('measured shortcuts apply explicit corrections without losing unchanged constraints', async () => {
  const {vase, stand} = await correctedMeasuredDrafts();
  const vessel = JSON.parse(vase.geometry).shape;
  assert.deepEqual(vessel.solid, {op:'frustum', baseDiameter:40, topDiameter:60, height:120});
  assert.equal(vessel.cut.offset[2], 6);
  assert.equal(vessel.cut.child.baseDiameter, 35); // 40 + 6 * (60-40)/120 - 2*3.
  assert.deepEqual(JSON.parse(stand.geometry).shape.solid.size, [105,74.5,30]);
  assert.deepEqual(stand.phoneFit.openingMm, [71,8]);
  assert.equal(stand.phoneDimensions.kind, 'manufacturer_bare_device');
  assert.equal(stand.phoneDimensions.width, 70.6);
  assert.equal(stand.phoneDimensions.depth, 7.6);
});

test('partial, ambiguous, and unsupported corrections reach the original planner intact', async () => {
  const resolvePhoneEvidence = createStudio3dPhoneEvidence({fetchImpl: async () => new Response('', {status:503})});
  const cases = [
    [measuredVaseBrief, 'Correzione: altezza 120 mm e aggiungi un manico.'],
    [measuredVaseBrief, 'Correzione: altezza 120 mm e altezza 130 mm.'],
    [measuredStandBrief, 'Correzione: base larga 105 mm e aggiungi un foro per il cavo.'],
    ['Crea un portapenne esagonale.', 'Aggiungi due scomparti.'],
  ];
  for (const [description, followUp] of cases) {
    let calls = 0;
    const result = await planStudio3dBrief({description, followUp, resolvePhoneEvidence, complete:messages => {
      calls++;
      const prompt = JSON.parse(messages[1].content);
      assert.equal(prompt.description, description);
      assert.equal(prompt.followUp, followUp);
      return JSON.stringify({state:'clarify',question:'Quali misure vuoi usare?'});
    }});
    assert.equal(calls, 1);
    assert.deepEqual(result, {state:'clarify',question:'Quali misure vuoi usare?'});
  }
});

const stlVertices = bytes => [...Buffer.from(bytes).toString('utf8').matchAll(/^\s*vertex\s+(\S+)\s+(\S+)\s+(\S+)\s*$/gmu)]
  .map(match => match.slice(1).map(Number));
const span = (vertices, axis) => {
  const coordinates = vertices.map(vertex => vertex[axis]);
  return Math.max(...coordinates) - Math.min(...coordinates);
};
const near = (a, b) => assert.ok(Math.abs(a-b) < 0.02, a + ' mm != ' + b + ' mm');

test('OpenSCAD export matches the corrected vase and phone stand measurements', {
  skip: process.env.VERIFY_OPENSCAD !== '1',
}, async () => {
  const {vase, stand} = await correctedMeasuredDrafts();
  const v = await runStudio3dGeometryJob(vase.geometry, {compact:true});
  const s = await runStudio3dGeometryJob(stand.geometry, {compact:true});
  assert.equal(v.manifest.verification.closed, true);
  assert.equal(s.manifest.verification.closed, true);

  const vessel = stlVertices(v.stl);
  assert.ok(vessel.length > 0);
  near(span(vessel, 2), 120);
  near(Math.min(...vessel.filter(vertex => vertex[2] > 0.01).map(vertex => vertex[2])), 6);
  near(span(vessel.filter(vertex => Math.abs(vertex[2]-120) < 0.01), 0), 60);

  const support = stlVertices(s.stl);
  assert.ok(support.length > 0);
  for (const [axis, expected] of [105,74.5,30].entries()) near(span(support, axis), expected);
  const slotFloor = support.filter(vertex => Math.abs(vertex[2]-3) < 0.01);
  assert.ok(slotFloor.length > 0);
  near(span(slotFloor, 0), 71);
  near(span(slotFloor, 1), 8);
});
