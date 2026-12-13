import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createStudio3dPhoneEvidence } from '../../scripts/web/studio_3d_phone_evidence.mjs';
import { planStudio3dBrief } from '../../scripts/web/studio_3d_brief_plan.mjs';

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
