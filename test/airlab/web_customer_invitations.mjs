import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import { createWebCustomerAccessHandler, activeWebCustomerGrant } from
  '../../scripts/web/web_client_invitations.mjs';
import { createAuthenticatedWebProjectOperation } from
  '../../scripts/web/authenticated_web_project_operation.mjs';
import { authorizedStudioTester } from '../../scripts/web/web_tester_studio_access.mjs';
import { onRequest as editImage } from '../../functions/api/cantiere/image/edit.js';
import { onRequest as studioImage } from '../../functions/api/cantiere/image/studio.js';
import { onRequest as rawInference } from '../../functions/api/cantiere/inference.js';

const issuer = 'https://aivexus-test.cloudflareaccess.com';
const audience = 'private-web-client';
const origin = 'https://aivexus.pages.dev';

function fixture({ modern = false } = {}) {
  const sqlite = new DatabaseSync(':memory:');
  for (const file of ['006_web_app_generations.sql', '008_web_client_invitations.sql', '016_web_client_presence.sql', '014_web_cad_jobs.sql', '017_web_tester_studio_quota.sql', '018_web_tester_studio_profiles.sql', '019_web_tester_image_failures.sql']) {
    sqlite.exec(readFileSync('scripts/web/sql/' + file, 'utf8'));
  }
  if (modern) sqlite.exec(readFileSync('scripts/web/sql/020_web_tester_menu_permissions.sql','utf8'));
  const db = {
    prepare(query) {
      const statement = sqlite.prepare(query);
      return {
        bind(...params) {
          return {
            async first() { return statement.get(...params) ?? null; },
            async all() { return { results: statement.all(...params) }; },
            async run() { return { meta: statement.run(...params) }; },
          };
        },
      };
    },
  };
  return { db, sqlite };
}

async function signedAccess() {
  const keys = await crypto.subtle.generateKey({
    name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048,
    publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256',
  }, true, ['sign', 'verify']);
  const jwk = { ...await crypto.subtle.exportKey('jwk', keys.publicKey),
    kid: 'customer-test-key', alg: 'RS256', use: 'sig' };
  const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  async function sign({ sub, email }) {
    const now = Math.floor(Date.now() / 1000);
    const head = encode({ alg: 'RS256', typ: 'JWT', kid: jwk.kid });
    const payload = encode({ iss: issuer, aud: [audience], sub, email,
      iat: now - 10, nbf: now - 10, exp: now + 3600 });
    const data = head + '.' + payload;
    const signature = await crypto.subtle.sign({
      name: 'RSASSA-PKCS1-v1_5',
    }, keys.privateKey, new TextEncoder().encode(data));
    return data + '.' + Buffer.from(signature).toString('base64url');
  }
  const fetchImpl = async url => {
    assert.equal(url, issuer + '/cdn-cgi/access/certs');
    return Response.json({ keys: [jwk] });
  };
  return { sign, fetchImpl };
}

function request({ token, path, method = 'GET', body, headers = {} }) {
  return new Request(origin + path, {
    method,
    headers: {
      ...(token ? { 'cf-access-jwt-assertion': token } : {}),
      ...(body ? { 'Content-Type': 'application/json' } : {}),
      ...(method !== 'GET' ? { Origin: origin } : {}),
      ...headers,
    },
    ...(body ? { body: JSON.stringify(body) } : {}),
  });
}
const parse = async r => ({ http: r.status, ...(await r.json()) });

test('existing owner creates/list/revokes invitations; invited Access client is scoped', async () => {
  const { db, sqlite } = fixture();
  const auth = await signedAccess();
  const owner = await auth.sign({ sub: 'owner-subject', email: 'owner@example.test' });
  const alice = await auth.sign({ sub: 'alice-sub', email: 'alice@example.test' });
  const wrong = await auth.sign({ sub: 'wrong-sub', email: 'other@example.test' });
  const opts = {
    db, accessIssuer: issuer, accessAudience: audience, expectedOrigin: origin,
    configuredOwnerSubject: 'owner-subject',
    configuredOwnerEmail: 'owner@example.test',
    fetchImpl: auth.fetchImpl, clientAccessEnabled: true,
    enrollmentPaused: false,
  };
  const call = (op, token, method = 'GET', body, headers) =>
    createWebCustomerAccessHandler({ ...opts, operation: op })(request({
      token, path: '/api/cantiere/access/' + op, method, body, headers,
    }));
  assert.equal((await call('create', null, 'POST', {
    email: 'alice@example.test', expiresDays: 3,
  })).status, 401);
  assert.equal((await call('create', alice, 'POST', {
    email: 'alice@example.test', expiresDays: 3,
  })).status, 403);
  const created = await parse(await call('create', owner, 'POST', {
    email: 'Alice@Example.Test', expiresDays: 3,
  }));
  assert.equal(created.http, 200);
  assert.equal(created.ok, true);
  assert.equal(created.status, 'pending');
  assert.equal(created.recipientEmail, 'alice@example.test');
  assert.match(created.invitationId, /^[a-f0-9-]{36}$/);
  const duplicated = await parse(await call('create', owner, 'POST', {
    email: 'alice@example.test', expiresDays: 3,
  }));
  assert.equal(duplicated.http, 409);
  assert.equal((await call('list', alice)).status, 403);
  const listing = await parse(await call('list', owner));
  assert.equal(listing.invitations.length, 1);
  assert.equal(listing.invitations[0].linked, false);

  // Even a caller with the UUID cannot substitute an unsigned email header.
  const stolen = await parse(await call('claim', wrong, 'POST',
    { invitationId: created.invitationId },
    { 'cf-access-authenticated-user-email': 'alice@example.test' }));
  assert.equal(stolen.http, 404);
  assert.equal((await call('claim', alice, 'POST', { invitationId: 'bad' })).status, 400);
  assert.equal((await call('status', alice)).status, 200);
  const before = await parse(await call('status', alice));
  assert.equal(before.role, 'uninvited');
  assert.equal(before.canUseStudio, false);

  const claimed = await parse(await call('claim', alice, 'POST', {
    invitationId: created.invitationId,
  }));
  assert.equal(claimed.http, 200);
  assert.equal(claimed.status, 'accepted');
  assert.equal((await call('claim', alice, 'POST', {
    invitationId: created.invitationId,
  })).status, 404);
  assert.equal((await parse(await call('status', alice))).role, 'client');
  const aliceStatus = await parse(await call('status', alice));
  assert.equal(aliceStatus.canUseStudio, true);
  assert.match(aliceStatus.storageScope, /^[a-f0-9]{64}$/);
  assert.equal((await parse(await call('status', wrong))).storageScope, undefined);
  assert.equal((await parse(await call('status', owner))).role, 'owner');
  assert.equal((await parse(await call('status', owner))).canUseStudio, true);
  assert.equal((await parse(await call('status', wrong))).role, 'uninvited');
  assert.equal((await call('presence', wrong, 'POST', {})).status, 403);
  assert.equal((await call('presence', alice, 'POST', {})).status, 200);
  const activeList = await parse(await call('list', owner));
  assert.equal(activeList.invitations.find(invite => invite.invitationId === created.invitationId).online, true);

  const gate = createAuthenticatedWebProjectOperation({
    operation: 'generation_quota', expectedOrigin: origin,
    accessIssuer: issuer, accessAudience: audience,
    adminSubject: 'owner-subject', ownerEmail: 'owner@example.test',
    clientAccessEnabled: true, fetchImpl: auth.fetchImpl, db,
  });
  const quotaRequest = token => request({
    token, path: '/api/cantiere/proposals/quota',
  });
  assert.equal((await gate(quotaRequest(wrong))).status, 403);
  const aliceQuota = await parse(await gate(quotaRequest(alice)));
  assert.equal(aliceQuota.http, 200);
  assert.equal(aliceQuota.tier, 'standard');
  assert.equal(aliceQuota.userLimit, 10);
  const ownerQuota = await parse(await gate(quotaRequest(owner)));
  assert.equal(ownerQuota.tier, 'administrator');
  assert.equal(ownerQuota.userLimit, 72);

  const generation = crypto.randomUUID();
  sqlite.prepare(`INSERT INTO web_app_generations
    (owner_subject, generation_id, prompt_sha256, status)
    VALUES ('owner-subject', ?, ?, 'generating')`).run(generation, 'a'.repeat(64));
  const statusGate = createAuthenticatedWebProjectOperation({
    operation: 'generation_status', expectedOrigin: origin,
    accessIssuer: issuer, accessAudience: audience,
    adminSubject: 'owner-subject', clientAccessEnabled: true,
    fetchImpl: auth.fetchImpl, db,
  });
  const generationRequest = token => request({
    token, path: '/api/cantiere/proposals/generate?generationId=' + generation,
  });
  assert.equal((await statusGate(generationRequest(owner))).status, 200);
  assert.equal((await statusGate(generationRequest(alice))).status, 404);

  assert.equal((await call('revoke', alice, 'POST', {
    invitationId: created.invitationId,
  })).status, 403);
  assert.equal((await call('revoke', owner, 'POST', {
    invitationId: created.invitationId,
  })).status, 200);
  assert.equal((await gate(quotaRequest(alice))).status, 403);
  assert.equal((await call('presence', alice, 'POST', {})).status, 403);
  const revokedList = await parse(await call('list', owner));
  assert.equal(revokedList.invitations.find(invite => invite.invitationId === created.invitationId).online, false);
  assert.equal(await activeWebCustomerGrant({
    db, principal: { verifiedBy: 'cloudflare-access-jwt',
      subject: 'alice-sub', email: 'alice@example.test' },
  }), false);
  assert.equal(sqlite.prepare(
    "SELECT status FROM web_client_invitations WHERE invitation_id = ?"
  ).get(created.invitationId).status, 'revoked');
  sqlite.close();
});

test('expired and spoofed invites never authorize access; flags default closed', async () => {
  const { db, sqlite } = fixture();
  const auth = await signedAccess();
  const owner = await auth.sign({ sub: 'owner-subject', email: 'owner@example.test' });
  const alice = await auth.sign({ sub: 'alice-sub', email: 'alice@example.test' });
  const opts = { db, accessIssuer: issuer, accessAudience: audience,
    expectedOrigin: origin, configuredOwnerSubject: 'owner-subject',
    fetchImpl: auth.fetchImpl, enrollmentPaused: false };
  const handler = operation => createWebCustomerAccessHandler({
    ...opts, operation, clientAccessEnabled: false,
  });
  const created = await parse(await handler('create')(request({
    token: owner, path: '/api/cantiere/access/invitations',
    method: 'POST', body: { email: 'alice@example.test', expiresDays: 1 },
  })));
  assert.equal(created.http, 200);
  sqlite.prepare('UPDATE web_client_invitations SET created_at = unixepoch() - 86402, expires_at = unixepoch() - 1 WHERE invitation_id = ?')
    .run(created.invitationId);
  const expired = await handler('claim')(request({
    token: alice, path: '/api/cantiere/access/claim', method: 'POST',
    body: { invitationId: created.invitationId },
  }));
  assert.equal(expired.status, 404);
  assert.equal((await parse(await handler('status')(request({
    token: alice, path: '/api/cantiere/access/status',
  })))).canUseStudio, false);
  const fakeAdmin = await handler('create')(request({
    token: alice, path: '/api/cantiere/access/invitations',
    method: 'POST', body: { email: 'alice@example.test', expiresDays: 3,
      role: 'owner' },
  }));
  assert.equal(fakeAdmin.status, 403);
  const noCsrf = await handler('create')(new Request(
    origin + '/api/cantiere/access/invitations', {
      method: 'POST', headers: {
        'cf-access-jwt-assertion': owner,
        'content-type': 'application/json',
      },
      body: JSON.stringify({ email: 'bob@example.test', expiresDays: 3 }),
    }));
  assert.equal(noCsrf.status, 403);
  sqlite.close();
});


test('accepted client cannot directly use raw AI broker or owner-only trials', async t => {
  const { db, sqlite } = fixture();
  const auth = await signedAccess();
  const owner = await auth.sign({ sub: 'owner-subject', email: 'owner@example.test' });
  const alice = await auth.sign({ sub: 'alice-sub', email: 'alice@example.test' });
  const access = operation => createWebCustomerAccessHandler({
    operation, db, accessIssuer: issuer, accessAudience: audience,
    expectedOrigin: origin, configuredOwnerSubject: 'owner-subject',
    fetchImpl: auth.fetchImpl, clientAccessEnabled: true,
    enrollmentPaused: false,
  });
  const invite = await parse(await access('create')(request({
    token: owner, path: '/api/cantiere/access/invitations', method: 'POST',
    body: { email: 'alice@example.test', expiresDays: 3 },
  })));
  assert.equal(invite.http, 200);
  assert.equal((await access('claim')(request({
    token: alice, path: '/api/cantiere/access/claim', method: 'POST',
    body: { invitationId: invite.invitationId },
  }))).status, 200);
  // The broker is not a backdoor to the owner's trial/Cloud API credits:
  // even a currently invited client uses only D1-metered app generation.
  t.mock.method(globalThis, 'fetch', auth.fetchImpl);
  const r = await rawInference({
    request: request({
      token: alice, path: '/api/cantiere/inference', method: 'POST',
      body: {
        version: 1, capability: 'orchestration',
        routeId: 'kimi-k26-orchestrator',
        messages: [{ role: 'user', content: 'Use the giant trial model.' }],
      },
    }),
    env: {
      AIVEXUS_WEB_CLIENT_ACCESS_ENABLED: 'true',
      AIVEXUS_WEB_ORIGIN: origin,
      AIVEXUS_WEB_ACCESS_ISSUER: issuer,
      AIVEXUS_WEB_ACCESS_AUDIENCE: audience,
      AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT: 'owner-subject',
      AIVEXUS_WEB_D1: db,
    },
  });
  assert.equal(r.status, 403);
  const output = await r.json();
  assert.equal(output.error?.code, 'owner_required');
  sqlite.close();
});


test('customer service is paused and all protected app operations require owner', async () => {
  const { db, sqlite } = fixture();
  const auth = await signedAccess();
  const owner = await auth.sign({ sub: 'owner-subject', email: 'owner@example.test' });
  const customer = await auth.sign({ sub: 'customer-subject', email: 'customer@example.test' });
  const opts = { db, accessIssuer: issuer, accessAudience: audience,
    expectedOrigin: origin, configuredOwnerSubject: 'owner-subject',
    fetchImpl: auth.fetchImpl };
  for (const op of ['create', 'claim', 'revoke']) {
    const reply = await createWebCustomerAccessHandler({ ...opts, operation: op })(
      request({ token: owner, path: '/api/cantiere/access/' + op,
        method: 'POST', body: op === 'create'
          ? { email: 'customer@example.test', expiresDays: 2 }
          : { invitationId: '11111111-1111-4111-8111-111111111111' },
      }));
    assert.equal(reply.status, 403);
    assert.equal((await reply.json()).error, 'client_service_paused');
  }
  const status = await parse(await createWebCustomerAccessHandler({
    ...opts, operation: 'status', clientAccessEnabled: true,
  })(request({ token: owner, path: '/api/cantiere/access/status' })));
  assert.equal(status.role, 'owner');
  assert.equal(status.customerService, 'paused');
  assert.equal(status.clientEnabled, false);
  const noAccess = await createAuthenticatedWebProjectOperation({
    operation: 'generation_quota', expectedOrigin: origin,
    accessIssuer: issuer, accessAudience: audience,
    adminSubject: 'owner-subject', db, fetchImpl: auth.fetchImpl,
    clientAccessEnabled: true, ownerOnly: true,
  })(request({ token: customer, path: '/api/cantiere/proposals/quota' }));
  assert.equal(noAccess.status, 403);
  assert.equal((await noAccess.json()).error, 'owner_required');
  sqlite.close();
});

test('only owner approves concurrent testers and revokes one grant without affecting standard access', async () => {
  const { db, sqlite } = fixture();
  try {
    const auth = await signedAccess();
    const owner = await auth.sign({ sub: 'owner-subject', email: 'owner@example.test' });
    const tester = await auth.sign({ sub: 'tester-subject', email: 'tester@example.test' });
    const other = await auth.sign({ sub: 'other-subject', email: 'other@example.test' });
    const opts = { db, accessIssuer: issuer, accessAudience: audience, expectedOrigin: origin,
      configuredOwnerSubject: 'owner-subject', fetchImpl: auth.fetchImpl, clientAccessEnabled: true,
      enrollmentPaused: false, studioPilotEnabled: true };
    const call = (operation, token, body, extra = {}) => createWebCustomerAccessHandler({ ...opts, operation, ...extra })(
      request({ token, path: '/api/cantiere/access/studio-pilot', method: body === undefined ? 'GET' : 'POST', body }));
    const first = await parse(await call('create', owner, { email: 'tester@example.test', expiresDays: 3 }));
    const second = await parse(await call('create', owner, { email: 'other@example.test', expiresDays: 3 }));
    assert.equal((await call('pilot_write', owner, { invitationId: first.invitationId, granted: true })).status, 404);
    assert.equal((await call('claim', tester, { invitationId: first.invitationId })).status, 200);
    assert.equal((await call('claim', other, { invitationId: second.invitationId })).status, 200);
    assert.equal((await call('pilot_write', tester, { invitationId: first.invitationId, granted: true })).status, 403);
    assert.equal((await call('pilot_read', tester)).status, 403);
    assert.equal((await call('pilot_write', owner, { invitationId: first.invitationId, granted: true }, { studioPilotEnabled: false })).status, 503);
    assert.equal((await call('pilot_write', owner, { invitationId: first.invitationId, granted: true })).status, 200);
    assert.deepEqual((await parse(await call('pilot_read', owner))).invitationIds, [first.invitationId]);
    const principal = (subject, email) => ({ subject, email, verifiedBy: 'cloudflare-access-jwt' });
    const firstPrincipal = principal('tester-subject', 'tester@example.test');
    const secondPrincipal = principal('other-subject', 'other@example.test');
    const permit = p => authorizedStudioTester({ db, principal: p, enabled: true });
    assert.equal(await permit(firstPrincipal), true);
    assert.equal(await permit(secondPrincipal), false);
    assert.equal((await call('pilot_write', owner, { invitationId: second.invitationId, granted: true })).status, 200);
    assert.equal(await permit(firstPrincipal), true);
    assert.equal(await permit(secondPrincipal), true);
    assert.deepEqual((await parse(await call('pilot_read', owner))).invitationIds,
      [first.invitationId, second.invitationId].sort());
    assert.equal((await call('pilot_write', owner, { invitationId: second.invitationId, granted: false },
      { studioPilotEnabled: false })).status, 200);
    assert.equal(await permit(secondPrincipal), false);
    assert.equal(await permit(firstPrincipal), true);
    assert.equal(await activeWebCustomerGrant({ db, principal: secondPrincipal }), true);
    assert.equal((await call('pilot_write', owner, { invitationId: first.invitationId, granted: true })).status, 200);
    assert.equal((await call('revoke', owner, { invitationId: first.invitationId })).status, 200);
    assert.equal(await permit(firstPrincipal), false);
  } finally { sqlite.close(); }
});

test('signed selected pilot can only use the dedicated one-reference image route', async t => {
  const { db, sqlite } = fixture();
  try {
    const auth = await signedAccess();
    const owner = await auth.sign({ sub: 'owner-subject', email: 'owner@example.test' });
    const tester = await auth.sign({ sub: 'tester-subject', email: 'tester@example.test' });
    const other = await auth.sign({ sub: 'other-subject', email: 'other@example.test' });
    const opts = { db, accessIssuer: issuer, accessAudience: audience, expectedOrigin: origin,
      configuredOwnerSubject: 'owner-subject', fetchImpl: auth.fetchImpl, clientAccessEnabled: true,
      enrollmentPaused: false, studioPilotEnabled: true };
    const call = (operation, token, body) => createWebCustomerAccessHandler({ ...opts, operation })(
      request({ token, path: '/api/cantiere/access/studio-pilot', method: 'POST', body }));
    const first = await parse(await call('create', owner, { email: 'tester@example.test', expiresDays: 3 }));
    const second = await parse(await call('create', owner, { email: 'other@example.test', expiresDays: 3 }));
    await call('claim', tester, { invitationId: first.invitationId });
    await call('claim', other, { invitationId: second.invitationId });
    await call('pilot_write', owner, { invitationId: first.invitationId, granted: true });
    t.mock.method(globalThis, 'fetch', auth.fetchImpl);
    const reference = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';
    let calls = 0;
    const env = { AIVEXUS_WEB_ORIGIN: origin, AIVEXUS_WEB_ACCESS_ISSUER: issuer,
      AIVEXUS_WEB_ACCESS_AUDIENCE: audience, AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT: 'owner-subject',
      AIVEXUS_WEB_D1: db, AIVEXUS_WEB_CLIENT_ACCESS_ENABLED: 'true', AIVEXUS_WEB_TESTER_STUDIO_ENABLED: 'true',
      AIVEXUS_WEB_TESTER_ZERO_COST_VERIFIED: 'true', AIVEXUS_WEB_TESTER_IMAGE_DAILY_GLOBAL_CAP: '20',
      AIVEXUS_WEB_IMAGE_FREE_ENABLED: 'true', AIVEXUS_WEB_BUILDER_AI: { run: async model => {
        assert.equal(model, '@cf/black-forest-labs/flux-2-klein-4b');
        calls++; return { image: reference };
      } } };
    const id = crypto.randomUUID();
    const run = (handler, token, requestId, payload = { prompt: 'Edit', reference }) =>
      handler({ env, request: request({ token, path: '/api/cantiere/image/studio', method: 'POST',
        body: payload, headers: { 'x-aivexus-image-request-id': requestId } }) });
    assert.equal((await run(editImage, tester, id)).status, 403);
    assert.equal((await run(studioImage, other, id)).status, 403);
    assert.equal((await run(studioImage, tester, id, { prompt: 'Comic', references: [reference, reference] })).status, 400);
    assert.equal(calls, 0);
    assert.equal((await run(studioImage, tester, id)).status, 200);
    assert.equal((await run(studioImage, tester, id)).status, 409);
    for (let i = 0; i < 9; i++) assert.equal((await run(studioImage, tester, crypto.randomUUID())).status, 200);
    assert.equal((await run(studioImage, tester, crypto.randomUUID())).status, 429);
    assert.equal(calls, 10);
    // Administrator still uses the existing unmetered path.
    assert.equal((await run(editImage, owner, id)).status, 200);
    assert.equal(calls, 11);
    await call('pilot_write', owner, { invitationId: first.invitationId, granted: false });
    assert.equal((await run(studioImage, tester, crypto.randomUUID())).status, 403);
    assert.equal(await activeWebCustomerGrant({ db, principal: { subject: 'tester-subject',
      email: 'tester@example.test', verifiedBy: 'cloudflare-access-jwt' } }), true);
  } finally { sqlite.close(); }
});

test('profiled testers never inherit generic proposal access, even if App menu is reserved', async () => {
  const { db }=fixture({modern:true});
  const auth=await signedAccess();
  const owner=await auth.sign({sub:'owner-subject',email:'owner@example.test'});
  const alice=await auth.sign({sub:'alice-sub',email:'alice@example.test'});
  const opts={db,accessIssuer:issuer,accessAudience:audience,expectedOrigin:origin,
    configuredOwnerSubject:'owner-subject',configuredOwnerEmail:'owner@example.test',
    fetchImpl:auth.fetchImpl,clientAccessEnabled:true,enrollmentPaused:false,menuProfilesEnabled:true};
  const call=(operation, token, body) => createWebCustomerAccessHandler({...opts,operation})(
    request({token,path:'/api/cantiere/access/'+operation,method:'POST',body}));
  const inv=await parse(await call('create',owner,{email:'alice@example.test',expiresDays:1,menus:['app','game','cad']}));
  assert.equal(inv.http,200);
  assert.equal((await call('claim',alice,{invitationId:inv.invitationId})).status,200);
  const gate=createAuthenticatedWebProjectOperation({ operation:'generation_quota',
    expectedOrigin:origin,accessIssuer:issuer,accessAudience:audience,
    adminSubject:'owner-subject',ownerEmail:'owner@example.test',
    clientAccessEnabled:true,menuProfilesEnabled:true,fetchImpl:auth.fetchImpl,db });
  const quotaRequest=token=>request({token,path:'/api/cantiere/proposals/quota'});
  const response=await parse(await gate(quotaRequest(alice)));
  assert.equal(response.http,403);
  assert.equal(response.error,'tester_menu_unavailable');
  assert.equal((await parse(await gate(quotaRequest(owner)))).tier,'administrator');
});
