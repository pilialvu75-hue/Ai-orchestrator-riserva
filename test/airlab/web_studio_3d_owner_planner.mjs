import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { createStudio3dOwnerPlanner } from '../../scripts/web/studio_3d_owner_planner.mjs';

const schema = readFileSync(new URL('../../scripts/web/studio_3d_natural_owner_budget.sql', import.meta.url), 'utf8');
const env = (db, run) => ({
  AIVEXUS_WEB_CAD_NATURAL_OWNER_ENABLED: 'true',
  AIVEXUS_WEB_CAD_NATURAL_OWNER_FREE_VERIFIED: 'true',
  AIVEXUS_WEB_BUILDER_FREE_ENABLED: 'true',
  AIVEXUS_WEB_CAD_NATURAL_OWNER_DAILY_ATTEMPTS: '2',
  AIVEXUS_WEB_D1: db, AIVEXUS_WEB_BUILDER_AI: {run},
});
const fake = text => ({choices:[{finish_reason:'stop', message:{content:text}}]});
const response = fake('{"state":"plan","assumptions":[],"shape":{"op":"sphere","diameter":40}}');
const input = {description:'Crea una sfera piena di diametro 40 mm', locale:'it'};
const wrap = sqlite => ({prepare: sql => ({bind: (...params) => ({
  first: async () => sqlite.prepare(sql).get(...params),
})})});

test('owner planner never calls a provider without explicit flags or a valid daily allowance', () => {
  const full = env({prepare: () => assert.fail()}, () => assert.fail());
  for (const key of ['AIVEXUS_WEB_CAD_NATURAL_OWNER_ENABLED','AIVEXUS_WEB_CAD_NATURAL_OWNER_FREE_VERIFIED',
     'AIVEXUS_WEB_BUILDER_FREE_ENABLED','AIVEXUS_WEB_CAD_NATURAL_OWNER_DAILY_ATTEMPTS']) {
    assert.equal(createStudio3dOwnerPlanner({...full,[key]:undefined}), null);
  }
  assert.equal(createStudio3dOwnerPlanner({...full,AIVEXUS_WEB_CAD_NATURAL_OWNER_DAILY_ATTEMPTS:'11'}), null);
});

test('reservation is atomic on the dedicated ledger; requests cannot spend above cap', async () => {
  const sqlite = new DatabaseSync(':memory:');
  sqlite.exec(schema);
  let calls = 0, date = '2026-12-13';
  const route = createStudio3dOwnerPlanner(env(wrap(sqlite), async (model, args) => {
    calls++;
    assert.equal(model, '@cf/google/gemma-4-26b-a4b-it');
    assert.equal(args.store, false);
    assert.equal(args.max_tokens, 1000);
    return response;
  }), {now:() => new Date(date+'T12:00:00Z'), resolvePhoneEvidence:()=>null});
  try {
    const results = await Promise.all([route(input),route(input),route(input),route(input)]);
    assert.equal(results.filter(r => r.state==='draft').length,2);
    assert.equal(results.filter(r => r.state==='quota_exhausted').length,2);
    assert.equal(calls,2);
    assert.equal(results.find(r => r.state==='draft').inference.route,'workers-ai');
    date = '2026-12-14';
    assert.equal((await route(input)).state,'draft');
    assert.equal(calls,3);
  } finally { sqlite.close(); }
});

test('a missing ledger is fail-closed and pre-model clarification does not touch it', async () => {
  let dbCalls = 0;
  const route = createStudio3dOwnerPlanner(env({
    prepare() { dbCalls++; throw Error('private database details'); },
  }, () => assert.fail()), {
    resolvePhoneEvidence: args => args.description.includes('telefono') ? {state:'clarify',question:'Qual è il modello?'} : null,
  });
  assert.equal((await route({description:'Supporto per telefono',locale:'it'})).state,'clarify');
  assert.equal(dbCalls,0);
  assert.deepEqual(await route(input),{state:'budget_unavailable'});
  assert.equal(dbCalls,1);
});

test('provider failures keep their reservation and do not route elsewhere', async () => {
  const sqlite = new DatabaseSync(':memory:');
  sqlite.exec(schema);
  let calls = 0;
  const route = createStudio3dOwnerPlanner(env(wrap(sqlite), async () => {
    calls++;
    throw new Error('inaccessible provider');
  }), {resolvePhoneEvidence:()=>null});
  try {
    assert.equal((await route(input)).state,'model_unavailable');
    assert.equal((await route(input)).state,'model_unavailable');
    assert.equal((await route(input)).state,'quota_exhausted');
    assert.equal(calls,2);
  } finally { sqlite.close(); }
});
