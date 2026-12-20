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


test('measured Italian vase and S24 support produce validated plans without model retries', async () => {
  const complete = () => { throw new Error('inference must not run for fully measured geometry'); };
  const resolvePhoneEvidence = createStudio3dPhoneEvidence({fetchImpl: async () => new Response('', {status:503})});
  const vase = await planStudio3dBrief({description:'Crea un vaso cavo aperto in alto, alto 80 mm, diametro esterno alla base 40 mm e alla bocca 60 mm, pareti 3 mm e fondo pieno 4 mm.', complete});
  assert.equal(vase.state,'draft');
  const stand = await planStudio3dBrief({description:'Crea un supporto verticale da scrivania per Samsung Galaxy S24 senza cover, con fessura rettangolare su tutta la larghezza, gioco totale 0,4 mm, fondo pieno, base larga 90 mm profonda 70 mm e alta 25 mm.', complete, resolvePhoneEvidence});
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
