import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';
import { createWebCustomerAccessHandler, activeWebCustomerGrant, activeWebTesterProfile } from '../../scripts/web/web_client_invitations.mjs';
import { authorizedStudioTester, reserveStudioImage, setStudioPilot } from '../../scripts/web/web_tester_studio_access.mjs';
import { onRequest as storyRoute } from '../../functions/api/cantiere/comic/story.js';
import { onRequest as comicImageRoute, onStudioImageRequest as imageStudioRoute } from '../../functions/api/cantiere/image/edit.js';
import { comicTesterGlobalLimit, setLegacyComicGrant, reserveComicAttempt, authorizedComicTester } from '../../scripts/web/web_tester_comic_access.mjs';

const issuer = 'https://aivexus-test.cloudflareaccess.com';
const audience = 'private-web-client';
const origin = 'https://aivexus.pages.dev';

function fixture({ modern = true } = {}) {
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


test('signed tester invite defaults, pending expiry, persistent claim, selection and revocation', async () => {
  const { db, sqlite } = fixture();
  const auth = await signedAccess();
  const owner = await auth.sign({ sub: 'owner-subject', email: 'owner@example.test' });
  const alice = await auth.sign({ sub: 'alice-sub', email: 'alice@example.test' });
  const bob = await auth.sign({ sub: 'bob-sub', email: 'bob@example.test' });
  const opts = { db, accessIssuer: issuer, accessAudience: audience, expectedOrigin: origin,
    configuredOwnerSubject: 'owner-subject', configuredOwnerEmail: 'owner@example.test',
    fetchImpl: auth.fetchImpl, clientAccessEnabled: true, enrollmentPaused: false,
    menuProfilesEnabled: true, availableTesterMenus: ['image', 'cad'] };
  const call = (operation, token, body, enabled = true) => createWebCustomerAccessHandler({
    ...opts, operation, menuProfilesEnabled: enabled
  })(request({ token, path: '/api/cantiere/access/' + operation,
    method: body === undefined ? 'GET' : 'POST', body }));
  assert.equal((await call('create', alice, { email: 'bob@example.test', expiresDays: 3 })).status, 403);
  for (const menus of [null, ['image', 'image'], ['owner'], ['__proto__'], 'image']) {
    assert.equal((await call('create', owner, { email: 'alice@example.test', expiresDays: 3, menus })).status, 400);
  }
  const created = await parse(await call('create', owner, { email: 'alice@example.test', expiresDays: 3 }));
  assert.equal(created.http, 200);
  assert.deepEqual(created.menus, ['cad', 'image', 'comic']);
  const expiresBeforeClaim = sqlite.prepare('SELECT expires_at FROM web_tester_profile_invitations WHERE invitation_id=?').get(created.invitationId);
  assert.ok(expiresBeforeClaim.expires_at > Math.floor(Date.now()/1000));
  assert.equal((await call('claim', alice, { invitationId: created.invitationId }, false)).status,404);
  assert.equal(sqlite.prepare('SELECT status FROM web_tester_profile_invitations WHERE invitation_id=?').get(created.invitationId).status,'pending');
  assert.equal((await parse(await call('status',alice,undefined,false))).role,'uninvited');
  assert.equal((await call('claim', bob, { invitationId: created.invitationId })).status, 404);
  assert.equal((await call('claim', alice, { invitationId: created.invitationId })).status, 200);
  assert.equal((await call('claim', alice, { invitationId: created.invitationId })).status, 404);
  assert.equal(sqlite.prepare('SELECT COUNT(*) AS n FROM web_client_invitations WHERE invitation_id=?').get(created.invitationId).n,0);
  sqlite.prepare('UPDATE web_tester_profile_invitations SET created_at=unixepoch()-86402, expires_at=unixepoch()-1 WHERE invitation_id=?').run(created.invitationId);
  const status = await parse(await call('status', alice));
  assert.deepEqual(status.menus, ['cad', 'image', 'comic']);
  assert.deepEqual(status.availableMenus, ['cad', 'image']);
  assert.equal(status.storageScope.length, 64);
  assert.equal((await parse(await call('status', bob))).menus, undefined);
  const principal = { subject: 'alice-sub', email: 'alice@example.test', verifiedBy: 'cloudflare-access-jwt' };
  const permitted = (studio, p = principal) => authorizedStudioTester({
    db, principal: p, studio, enabled: true, menuProfilesEnabled: true,
  });
  assert.equal(await permitted('image'), true);
  assert.equal(await permitted('cad'), true);
  assert.equal(await permitted('cad', {...principal, email: 'bob@example.test'}), false);
  assert.equal((await activeWebTesterProfile({db,principal})).menuMask,26);
  assert.equal(await activeWebCustomerGrant({db,principal}),false);
  assert.equal((await parse(await call('list',owner,undefined,false))).invitations.find(x=>x.invitationId===created.invitationId).status,'accepted');
  assert.equal((await call('create',owner,{email:'rollback@example.test',expiresDays:1},false)).status,503);
  assert.throws(()=>sqlite.prepare("INSERT INTO web_client_invitations(invitation_id,owner_subject,recipient_email,status,expires_at) VALUES (?,?,?,'pending',unixepoch()+86400)").run(crypto.randomUUID(),'owner-subject','rollback@example.test'),/tester_profiles_required/);
  assert.equal((await parse(await call('list',owner))).invitations.find(x=>x.invitationId===created.invitationId).status,'accepted');
  assert.equal(await authorizedStudioTester({db, principal, enabled: true}), false);
  assert.equal((await parse(await call('status', alice, undefined, false))).role, 'uninvited');
  assert.equal((await call('presence', alice, {}, false)).status, 403);
  assert.equal((await call('presence', alice, {})).status, 200);
  const bobInvite = await parse(await call('create', owner, { email: 'bob@example.test', expiresDays: 1, menus: ['image'] }));
  assert.deepEqual(bobInvite.menus, ['image']);
  assert.equal((await call('claim', bob, { invitationId: bobInvite.invitationId })).status, 200);
  const bobPrincipal = {...principal, subject: 'bob-sub', email: 'bob@example.test'};
  assert.equal(await permitted('image', bobPrincipal), true);
  assert.equal(await permitted('cad', bobPrincipal), false);
  const legacyPilotWrite = await setStudioPilot({ db, ownerSubject: 'owner-subject',
    invitationId: bobInvite.invitationId, granted: true, enabled: true, menuProfilesEnabled: true });
  assert.equal(legacyPilotWrite.ok, false);
  assert.equal(await permitted('cad', bobPrincipal), false);
  const reserve = (p, id) => reserveStudioImage({db, principal: p,
    requestId: id, globalLimit: 2, menuProfilesEnabled: true });
  assert.equal(await reserve(principal, 'request-a-012345678901'), 'reserved');
  assert.equal(await reserve(principal, 'request-a-012345678901'), 'duplicate');
  assert.equal(await reserve(bobPrincipal, 'request-b-012345678901'), 'reserved');
  assert.equal(await reserve(bobPrincipal, 'request-c-012345678901'), 'quota');
  assert.equal((await call('revoke', owner, { invitationId: created.invitationId })).status, 200);
  assert.equal(await permitted('cad'), false);
  assert.equal(await reserve(principal, 'request-d-012345678901'), 'denied');
  assert.equal((await parse(await call('status', alice))).role, 'uninvited');
});

test('legacy grants and original expiration preserved, pending timeout still rejects new profile', async () => {
  const { db, sqlite } = fixture({modern:false});
  const auth = await signedAccess();
  const owner = await auth.sign({ sub: 'owner-subject', email: 'owner@example.test' });
  const alice = await auth.sign({ sub: 'alice-sub', email: 'alice@example.test' });
  const opts = { db, accessIssuer: issuer, accessAudience: audience, expectedOrigin: origin,
    configuredOwnerSubject: 'owner-subject', configuredOwnerEmail: 'owner@example.test',
    fetchImpl: auth.fetchImpl, clientAccessEnabled: true, enrollmentPaused: false };
  const call = (operation, token, body, enabled) => createWebCustomerAccessHandler({
    ...opts, operation, menuProfilesEnabled: enabled
  })(request({ token, path: '/api/cantiere/access/' + operation,
    method: body === undefined ? 'GET' : 'POST', body }));
  const legacy = await parse(await call('create', owner, { email: 'alice@example.test', expiresDays: 3 }, false));
  const before = sqlite.prepare('SELECT expires_at FROM web_client_invitations WHERE invitation_id=?').get(legacy.invitationId);
  sqlite.exec(readFileSync('scripts/web/sql/020_web_tester_menu_permissions.sql','utf8'));
  assert.equal((await call('claim', alice, { invitationId: legacy.invitationId }, true)).status, 200);
  const after = sqlite.prepare('SELECT expires_at FROM web_client_invitations WHERE invitation_id=?').get(legacy.invitationId);
  assert.equal(after.expires_at, before.expires_at);
  assert.equal((await parse(await call('status', alice, undefined, true))).menus, undefined);
  assert.equal((await setStudioPilot({db, ownerSubject:'owner-subject', invitationId:legacy.invitationId, granted:true, enabled:true, menuProfilesEnabled:true})).ok, true);
  const principal = { subject: 'alice-sub', email: 'alice@example.test', verifiedBy: 'cloudflare-access-jwt' };
  assert.equal(await authorizedStudioTester({db, principal, enabled:true, studio:'cad', menuProfilesEnabled:true}), true);
  assert.equal(await authorizedStudioTester({db, principal, enabled:true, studio:'image', menuProfilesEnabled:true}), true);
  assert.equal(await authorizedComicTester({db, principal, enabled:true}),false);
  assert.equal((await setLegacyComicGrant({db,ownerSubject:'wrong-owner',invitationId:legacy.invitationId,granted:true,enabled:true})).ok,false);
  assert.equal((await setLegacyComicGrant({db,ownerSubject:'owner-subject',invitationId:legacy.invitationId,granted:true,enabled:false})).ok,false);
  assert.equal((await setLegacyComicGrant({db,ownerSubject:'owner-subject',invitationId:legacy.invitationId,granted:true,enabled:true})).ok,true);
  assert.equal(await authorizedComicTester({db,principal,enabled:true}),true);
  assert.equal(sqlite.prepare('SELECT expires_at FROM web_client_invitations WHERE invitation_id=?').get(legacy.invitationId).expires_at,before.expires_at);
  assert.equal((await setLegacyComicGrant({db,ownerSubject:'owner-subject',invitationId:legacy.invitationId,granted:false,enabled:false})).ok,true);
  assert.equal(await authorizedComicTester({db,principal,enabled:true}),false);
  assert.equal(await authorizedStudioTester({db,principal,enabled:true,studio:'cad',menuProfilesEnabled:true}),true);
  const pending = await parse(await call('create', owner, {email:'expired@example.test', expiresDays:1}, true));
  sqlite.prepare('UPDATE web_tester_profile_invitations SET created_at=unixepoch()-86402, expires_at=unixepoch()-1 WHERE invitation_id=?').run(pending.invitationId);
  const expired = await auth.sign({sub:'expired-sub', email:'expired@example.test'});
  assert.equal((await call('claim', expired, {invitationId:pending.invitationId}, true)).status, 404);
  assert.equal((await parse(await call('status', expired, undefined, true))).role, 'uninvited');
});

test('comic routes verify identity, feature capacity, story association, idempotency and separate quotas', async () => {
  const { db, sqlite } = fixture();
  const auth = await signedAccess();
  const owner = await auth.sign({ sub:'owner-subject', email:'owner@example.test' });
  const a = await auth.sign({ sub:'a-sub', email:'a@example.test' });
  const b = await auth.sign({ sub:'b-sub', email:'b@example.test' });
  const c = await auth.sign({ sub:'c-sub', email:'c@example.test' });
  const opts = {db,accessIssuer:issuer,accessAudience:audience,expectedOrigin:origin,
    configuredOwnerSubject:'owner-subject',configuredOwnerEmail:'owner@example.test',
    fetchImpl:auth.fetchImpl,clientAccessEnabled:true,enrollmentPaused:false,menuProfilesEnabled:true};
  const call = (operation, token, body) => createWebCustomerAccessHandler({...opts,operation})(
    request({token,path:'/api/cantiere/access/'+operation,method:'POST',body}));
  for (const [email,token,menus] of [['a@example.test',a,['comic']],['b@example.test',b,['comic']],['c@example.test',c,['image']]]) {
    const inv = await parse(await call('create',owner,{email,expiresDays:1,menus}));
    assert.equal(inv.http,200);
    assert.equal((await call('claim',token,{invitationId:inv.invitationId})).status,200);
  }
  let calls=0;
  const env = {
    AIVEXUS_WEB_ORIGIN:origin, AIVEXUS_WEB_ACCESS_ISSUER:issuer, AIVEXUS_WEB_ACCESS_AUDIENCE:audience,
    AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT:'owner-subject', AIVEXUS_WEB_OWNER_EMAIL:'owner@example.test',
    AIVEXUS_WEB_D1:db, AIVEXUS_WEB_CLIENT_ACCESS_ENABLED:'true', AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED:'true',
    AIVEXUS_WEB_TESTER_STUDIO_ENABLED:'true', AIVEXUS_WEB_TESTER_ZERO_COST_VERIFIED:'true',
    AIVEXUS_WEB_TESTER_COMIC_ZERO_COST_VERIFIED:'true', AIVEXUS_WEB_BUILDER_FREE_ENABLED:'true',
    AIVEXUS_WEB_IMAGE_FREE_ENABLED:'true', AIVEXUS_WEB_TESTER_IMAGE_DAILY_GLOBAL_CAP:'2',
    AIVEXUS_WEB_TESTER_COMIC_STORY_DAILY_GLOBAL_CAP:'2', AIVEXUS_WEB_TESTER_COMIC_VISUAL_DAILY_GLOBAL_CAP:'3',
    AIVEXUS_WEB_BUILDER_AI:{run: async (model) => {
      calls++;
      if (model.includes('gemma')) return {choices:[{finish_reason:'stop',message:{content:JSON.stringify({
        panels:Array.from({length:3}, () => ({scene:'C1 in a garden',castIndices:[0]}))
      })}}]};
      return {image:'aGVsbG8='};
    }},
  };
  const id = n => 'request-comic-' + String(n).padStart(16,'0');
  const story = (token, n, moreEnv = {}) => storyRoute({env:{...env,...moreEnv},
    request:request({token,path:'/api/cantiere/comic/story',method:'POST',
      headers:{'x-aivexus-comic-request-id':id(n)},body:{
        version:2,where:'Giardino',event:'Un viaggio',panelCount:3,
        characters:[{name:'Ada',mode:'automatic',style:'cartoon'}]}})});
  const reference='iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';
  const image = (token,n,kind,storyN,index,route=comicImageRoute) => route({env,
    request:request({token,path:'/api/cantiere/image/edit',method:'POST',
      headers:{'x-aivexus-comic-request-id':id(n),'x-aivexus-comic-kind':kind,
        ...(kind==='panel'?{'x-aivexus-comic-story-id':id(storyN),'x-aivexus-comic-panel-index':String(index)}:{})},
      body:{prompt:'Panel scene',reference,...(kind==='panel'?{comicCanvas:{width:256,height:256}}:{})}})});
  const savedFetch=globalThis.fetch;
  globalThis.fetch=auth.fetchImpl;
  try {
    assert.equal(comicTesterGlobalLimit({...env,AIVEXUS_WEB_TESTER_COMIC_ZERO_COST_VERIFIED:'false'},'story'),0);
    assert.equal((await story(a,1,{AIVEXUS_WEB_TESTER_COMIC_ZERO_COST_VERIFIED:'false'})).status,403);
    assert.equal((await story(c,1)).status,403);
    assert.equal((await image(a,11,'panel',1,0)).status,400);
    assert.equal(calls,0);
    assert.equal((await image(a,12,'portrait')).status,200);
    assert.equal((await story(a,1)).status,200);
    assert.equal((await story(a,1)).status,409);
    assert.equal((await image(b,13,'panel',1,0)).status,400);
    assert.equal((await image(a,13,'panel',1,3)).status,400);
    assert.equal((await image(a,13,'panel',1,1)).status,200);
    assert.equal((await image(a,13,'panel',1,1)).status,409);
    assert.equal((await image(c,14,'portrait')).status,403);
    assert.equal((await image(a,14,'portrait',null,null,imageStudioRoute)).status,403);
    assert.equal((await story(b,2)).status,200);
    assert.equal((await story(b,3)).status,429);
    assert.equal((await image(b,15,'panel',2,0)).status,200);
    assert.equal((await image(b,16,'portrait')).status,429);
    assert.equal(calls,5);
    assert.equal(sqlite.prepare("SELECT COUNT(*) AS n FROM web_tester_image_usage").get().n,0);
    const bRow=sqlite.prepare("SELECT invitation_id FROM web_tester_profile_invitations WHERE recipient_email='b@example.test'").get();
    assert.equal((await call('revoke',owner,{invitationId:bRow.invitation_id})).status,200);
    assert.equal((await image(b,17,'panel',2,1)).status,403);
  } finally { globalThis.fetch=savedFetch; }
});

test('020 receipt verifies legacy counts and preserves older invitation rows', async()=>{
 const {db,sqlite}=fixture({modern:false});
 sqlite.prepare("INSERT INTO web_client_invitations(invitation_id,owner_subject,recipient_email,customer_subject,status,expires_at,accepted_at) VALUES (?,?,?,?,'accepted',unixepoch()+3600,unixepoch())").run(crypto.randomUUID(),'owner','receipt@example.test','receipt-user');
 sqlite.exec(readFileSync('scripts/web/sql/020_web_tester_menu_permissions.sql','utf8'));
 const row=sqlite.prepare('SELECT legacy_invites,legacy_grants,legacy_image_usage,legacy_image_failures,legacy_cad_usage,verified FROM web_tester_menu_020_receipt').get();
 assert.equal(row.legacy_invites,1); assert.equal(row.verified,1); assert.equal(row.legacy_grants,0);
 assert.equal(sqlite.prepare("SELECT COUNT(*) AS n FROM web_client_invitations WHERE status='accepted'").get().n,1);
});
