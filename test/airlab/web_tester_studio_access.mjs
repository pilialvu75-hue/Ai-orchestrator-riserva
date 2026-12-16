import assert from 'node:assert/strict';
import test from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import { authorizedStudioTester, recordStudioImageFailure, reserveStudioImage, studioQuotaDay, studioTesterGlobalLimit } from '../../scripts/web/web_tester_studio_access.mjs';
import { editReferenceImage } from '../../functions/api/cantiere/image/edit.js';

test('Paris midnight, winter and summer', () => {
  for (const [instant, day] of [
    ['2026-12-07T22:59:59Z','2026-12-07'], ['2026-12-07T23:00:00Z','2026-12-08'],
    ['2026-06-07T21:59:59Z','2026-06-07'], ['2026-06-07T22:00:00Z','2026-06-08'],
  ]) assert.equal(studioQuotaDay(new Date(instant)), day);
});
const tester = (subject, email = subject + '@example.test') =>
  ({ subject, email, verifiedBy: 'cloudflare-access-jwt' });
const migration = name => readFileSync(new URL('../../scripts/web/sql/' + name + '.sql', import.meta.url), 'utf8');
const migrateLegacy = sqlite => {
  for (const name of ['008_web_client_invitations', '014_web_cad_jobs', '017_web_tester_studio_quota']) {
    sqlite.exec(migration(name));
  }
};
const migrateProfiles = sqlite => {
  sqlite.exec(migration('018_web_tester_studio_profiles'));
  sqlite.exec(migration('019_web_tester_image_failures'));
};
const acceptedInvitation = (sqlite, subject, email = subject + '@example.test') => {
  const id = crypto.randomUUID();
  sqlite.prepare(`INSERT INTO web_client_invitations
    (invitation_id, owner_subject, recipient_email, customer_subject, status, expires_at, accepted_at)
    VALUES (?, 'owner', ?, ?, 'accepted', unixepoch() + 60, unixepoch())`).run(id, email, subject);
  return id;
};
const grant = (sqlite, subject) => {
  const id = acceptedInvitation(sqlite, subject);
  sqlite.prepare('INSERT INTO web_tester_studio_grants (invitation_id) VALUES (?)').run(id);
  return id;
};
const asD1 = sqlite => ({
  prepare: query => ({ bind: (...params) => ({ first: async () => sqlite.prepare(query).get(...params) }) }),
});

test('each Studio needs independently verified, well-formed free capacity', () => {
  const env = {
    AIVEXUS_WEB_CLIENT_ACCESS_ENABLED: 'true', AIVEXUS_WEB_TESTER_STUDIO_ENABLED: 'true',
    AIVEXUS_WEB_TESTER_ZERO_COST_VERIFIED: 'true', AIVEXUS_WEB_TESTER_IMAGE_DAILY_GLOBAL_CAP: '20',
    AIVEXUS_WEB_TESTER_CAD_DAILY_GLOBAL_CAP: '15', AIVEXUS_WEB_IMAGE_FREE_ENABLED: 'true',
    AIVEXUS_WEB_CAD_RUNNER_ENABLED: 'true',
  };
  assert.equal(studioTesterGlobalLimit(env, 'image'), 20);
  assert.equal(studioTesterGlobalLimit(env, 'cad'), 15);
  for (const value of [undefined, '0', '-1', '21', 20, '02', '2 ', '2.0', 'true']) {
    const bad = { ...env, AIVEXUS_WEB_TESTER_IMAGE_DAILY_GLOBAL_CAP: value };
    assert.equal(studioTesterGlobalLimit(bad, 'image'), 0);
    assert.equal(studioTesterGlobalLimit(bad, 'cad'), 15);
  }
  for (const key of ['AIVEXUS_WEB_CLIENT_ACCESS_ENABLED','AIVEXUS_WEB_TESTER_STUDIO_ENABLED','AIVEXUS_WEB_TESTER_ZERO_COST_VERIFIED']) {
    assert.equal(studioTesterGlobalLimit({ ...env, [key]: undefined }, 'image'), 0);
    assert.equal(studioTesterGlobalLimit({ ...env, [key]: 'false' }, 'cad'), 0);
  }
});
test('migration copies only the existing grant, preserves use, and protects signed identity', async () => {
  const sqlite = new DatabaseSync(':memory:');
  try {
    migrateLegacy(sqlite);
    const id = acceptedInvitation(sqlite, 'tester');
    acceptedInvitation(sqlite, 'another');
    sqlite.prepare('INSERT INTO web_tester_studio_pilot VALUES (1, ?)').run(id);
    const reqId = crypto.randomUUID();
    sqlite.prepare("INSERT INTO web_tester_image_usage VALUES ('2026-12-07', 'tester', ?)").run(reqId);
    migrateProfiles(sqlite);
    assert.equal(sqlite.prepare('SELECT COUNT(*) AS count FROM web_tester_studio_pilot').get().count, 0);
    assert.equal(sqlite.prepare('SELECT invitation_id FROM web_tester_studio_grants').get().invitation_id, id);
    const db = asD1(sqlite);
    const allowed = (principal, enabled = true) => authorizedStudioTester({ db, principal, enabled });
    assert.equal(await allowed(tester('tester', 'TESTER@example.test')), true);
    assert.equal(await allowed(tester('tester', 'different@example.test')), false);
    assert.equal(await allowed(tester('another')), false);
    assert.equal(await allowed({ ...tester('tester'), verifiedBy: 'browser' }), false);
    assert.equal(await allowed(tester('tester'), false), false);
    assert.equal(await reserveStudioImage({ db, principal: tester('tester'), requestId: reqId, globalLimit: 20 }), 'duplicate');
    sqlite.prepare("UPDATE web_client_invitations SET created_at=1,expires_at=2 WHERE invitation_id=?").run(id);
    assert.equal(await allowed(tester('tester')), false);
  } finally { sqlite.close(); }
});
test('atomic image quota 10, reset and no provider call on invalid or denied input', async () => {
  const sqlite = new DatabaseSync(':memory:');
  try {
    migrateLegacy(sqlite);
    migrateProfiles(sqlite);
    grant(sqlite, 'tester');
    grant(sqlite, 'another');
    const third = grant(sqlite, 'third');
    const db = asD1(sqlite);
    const now = new Date('2026-12-07T22:59:59Z');
    const reserveFor = (subject, requestId, other = {}) =>
      reserveStudioImage({ db, principal: tester(subject), requestId, now, globalLimit: 20, ...other });
    const requestIds = Array.from({ length: 20 }, () => crypto.randomUUID());
    const attempts = await Promise.all(['tester', 'another'].map(subject => Promise.all(
      requestIds.map(requestId => reserveFor(subject, requestId)))));
    for (const actor of attempts) {
      assert.equal(actor.filter(x => x === 'reserved').length, 10);
      assert.equal(actor.filter(x => x === 'quota').length, 10);
    }
    assert.equal(await reserveFor('third', crypto.randomUUID()), 'quota');
    const used = requestIds[attempts[0].indexOf('reserved')];
    assert.equal(await reserveFor('tester', used), 'duplicate');
    const next = { now: new Date('2026-12-07T23:00:00Z') };
    assert.equal(await reserveFor('tester', crypto.randomUUID(), next), 'reserved');
    assert.equal(await reserveFor('tester', used, next), 'duplicate');
    assert.equal(await reserveFor('third', crypto.randomUUID(), { ...next, globalLimit: 0 }), 'disabled');
    sqlite.prepare('DELETE FROM web_tester_studio_grants WHERE invitation_id=?').run(third);
    assert.equal(await reserveFor('third', crypto.randomUUID(), next), 'denied');
    const ai = { run: () => assert.fail('provider called') };
    let reservations = 0;
    const reserve = async () => { reservations++; return 'quota'; };
    assert.equal((await editReferenceImage(ai, {}, { reserve })).status, 400);
    assert.equal(reservations, 0);
    const reference = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';
    assert.equal((await editReferenceImage(ai, { prompt: 'Edit', reference }, { reserve })).status, 429);
    assert.equal(reservations, 1);
    assert.equal((await editReferenceImage(ai, { prompt: 'Edit', reference }, { reserve: async () => 'duplicate' })).status, 409);
  } finally { sqlite.close(); }
});

test('provider failure returns a personal credit without reopening the global cap or duplicate request', async () => {
  const sqlite = new DatabaseSync(':memory:');
  try {
    migrateLegacy(sqlite);
    migrateProfiles(sqlite);
    grant(sqlite, 'tester');
    const db = asD1(sqlite);
    const base = { db, principal: tester('tester'), globalLimit: 11 };
    const first = { ...base, requestId: crypto.randomUUID() };
    assert.equal(await reserveStudioImage(first), 'reserved');
    await recordStudioImageFailure(first);
    await recordStudioImageFailure(first);
    assert.equal(await reserveStudioImage(first), 'duplicate');
    for (let i=0; i<10; i++) {
      assert.equal(await reserveStudioImage({ ...base, requestId: crypto.randomUUID() }), 'reserved');
    }
    assert.equal(await reserveStudioImage({ ...base, requestId: crypto.randomUUID() }), 'quota');
    assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM web_tester_image_usage').get().n, 11);
    assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM web_tester_image_failures').get().n, 1);
  } finally { sqlite.close(); }
});
