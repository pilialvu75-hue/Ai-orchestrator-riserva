import assert from 'node:assert/strict';
import test from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import { authorizedStudioTester, reserveStudioImage, studioQuotaDay, studioTesterSubject } from '../../scripts/web/web_tester_studio_access.mjs';
import { editReferenceImage } from '../../functions/api/cantiere/image/edit.js';

test('Paris midnight, winter and summer', () => {
  for (const [instant, day] of [
    ['2026-12-07T22:59:59Z','2026-12-07'], ['2026-12-07T23:00:00Z','2026-12-08'],
    ['2026-06-07T21:59:59Z','2026-06-07'], ['2026-06-07T22:00:00Z','2026-06-08'],
  ]) assert.equal(studioQuotaDay(new Date(instant)), day);
});
test('single configured tester, active grant, fail closed', async () => {
  const env = { AIVEXUS_WEB_CLIENT_ACCESS_ENABLED: 'true', AIVEXUS_WEB_TESTER_STUDIO_ENABLED: 'true', AIVEXUS_WEB_TESTER_STUDIO_SUBJECT: 'tester' };
  const principal = { subject: 'tester', email: 'test@example.org', verifiedBy: 'cloudflare-access-jwt' };
  let granted = true;
  const db = { prepare: () => ({ bind: () => ({ first: async () => granted ? { permitted: 1 } : null }) }) };
  assert.equal(studioTesterSubject({ ...env, AIVEXUS_WEB_TESTER_STUDIO_ENABLED: 'false' }), null);
  const configuredSubject = studioTesterSubject(env);
  assert.equal(await authorizedStudioTester({ db, principal, configuredSubject }), true);
  assert.equal(await authorizedStudioTester({ db, principal: { ...principal, subject: 'other' }, configuredSubject }), false);
  granted = false;
  assert.equal(await authorizedStudioTester({ db, principal, configuredSubject }), false);
});
test('atomic image quota 10, reset and no provider call on invalid or denied input', async () => {
  const sqlite = new DatabaseSync(':memory:');
  try {
    sqlite.exec(readFileSync(new URL('../../scripts/web/sql/014_web_cad_jobs.sql', import.meta.url), 'utf8'));
    sqlite.exec(readFileSync(new URL('../../scripts/web/sql/015_web_tester_studio_quota.sql', import.meta.url), 'utf8'));
    const db = { prepare: query => ({ bind: (...params) => ({ first: async () => sqlite.prepare(query).get(...params) }) }) };
    const now = new Date('2026-12-07T22:59:59Z');
    const attempts = await Promise.all(Array.from({ length: 20 }, () => reserveStudioImage({ db, subject: 'tester', now })));
    assert.equal(attempts.filter(Boolean).length, 10);
    assert.equal(await reserveStudioImage({ db, subject: 'another', now }), false);
    assert.equal(await reserveStudioImage({ db, subject: 'tester', now: new Date('2026-12-07T23:00:00Z') }), true);
    const ai = { run: () => assert.fail('provider called') };
    let reservations = 0;
    const reserve = async () => { reservations++; return false; };
    assert.equal((await editReferenceImage(ai, {}, { reserve })).status, 400);
    assert.equal(reservations, 0);
    const reference = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';
    assert.equal((await editReferenceImage(ai, { prompt: 'Edit', reference }, { reserve })).status, 429);
    assert.equal(reservations, 1);
  } finally { sqlite.close(); }
});
