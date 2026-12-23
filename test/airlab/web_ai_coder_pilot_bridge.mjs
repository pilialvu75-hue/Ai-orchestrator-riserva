import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { createAiCoderPilotHandler, PILOT_TASK, PILOT_COMMAND } from '../../scripts/web/ai_coder_pilot_bridge.mjs';
import { onRequest } from '../../functions/api/cantiere/ai-coder/jobs.js';

const schema = readFileSync(new URL('../../scripts/web/sql/021_web_ai_coder_pilot_jobs.sql', import.meta.url), 'utf8');
const origin = 'https://aivexus.pages.dev';
const issuer = 'https://aivexus-test.cloudflareaccess.com';
const audience = 'test-audience';
const owner = 'verified-owner-subject';
const email = 'owner@example.test';
const head = 'a'.repeat(40);
const api = 'https://api.github.com';
const repo = 'pilialvu75-hue/AIVEXUS-AI-Coder-Pilot';
const repoUrl = api + '/repos/' + repo;
const issueUrl = repoUrl + '/issues/1';
const refUrl = repoUrl + '/git/ref/heads/main';
const issueWeb = 'https://github.com/' + repo + '/issues/1';
const route = '/api/cantiere/ai-coder/jobs';
const now = 1794660000;
const token = 'github_pat_SYNTHETIC_OFFLINE_ONLY_TEST_TOKEN';
const ownerId = 277179741;
const repoId = 1508533537;
const issueId = 7214064323;
const commentId = 99999;
const uuid = () => crypto.randomUUID();

const keys = await crypto.subtle.generateKey({
  name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048,
  publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256',
}, true, ['sign', 'verify']);
const publicKey = await crypto.subtle.exportKey('jwk', keys.publicKey);
const jwk = {...publicKey, kid: 'owner-test-key', alg: 'RS256', use: 'sig'};
const b64 = value => Buffer.from(JSON.stringify(value)).toString('base64url');

async function sign(claims = {}) {
  const part = b64({alg: 'RS256', typ: 'JWT', kid: jwk.kid}) + '.' + b64({
    iss: issuer, aud: [audience], sub: owner, email,
    iat: now - 60, nbf: now - 60, exp: now + 300, ...claims,
  });
  const signature = await crypto.subtle.sign({name: 'RSASSA-PKCS1-v1_5'},
    keys.privateKey, new TextEncoder().encode(part));
  return part + '.' + Buffer.from(signature).toString('base64url');
}

function fixture(t, {installSchema = true} = {}) {
  const sqlite = new DatabaseSync(':memory:');
  if (installSchema) sqlite.exec(schema);
  t.after(() => sqlite.close());
  let prepares = 0, writes = 0, failFinish = false;
  const db = {
    prepare(sql) {
      prepares++;
      const statement = sqlite.prepare(sql);
      return {
        bind(...args) {
          const values = Object.fromEntries(args.map((a, i) => ['?' + (i + 1), a]));
          return {
            async first() { return statement.get(values) ?? null; },
            async run() {
              if (failFinish && sql.startsWith('UPDATE web_ai_coder_pilot_jobs')) {
                throw new Error('PRIVATE_RAW_DB_ERROR');
              }
              const changes = Number(statement.run(values).changes);
              writes += changes;
              return {success: true, meta: {changes}};
            },
          };
        },
      };
    },
  };
  return {db, sqlite, get prepares() { return prepares; }, get writes() { return writes; },
    failFinish() { failFinish = true; }};
}

function githubFixture(overrides = {}) {
  const calls = [];
  let refs = 0;
  let posts = 0;
  function response(value, status = 200) { return Response.json(value, {status}); }
  const repoData = {id: repoId, full_name: repo, owner: {id: ownerId}, private: false,
    visibility: 'public', default_branch: 'main', archived: false, disabled: false, has_issues: true};
  const issueData = {id: issueId, number: 1, user: {id: ownerId}, state: 'open', locked: false,
    repository_url: repoUrl, html_url: issueWeb};
  async function fetchImpl(url, options) {
    calls.push({url, method: options.method});
    assert.equal(options.redirect, 'manual');
    assert.equal(options.credentials, 'omit');
    assert.ok(options.signal);
    if (url === api + '/user') {
      assert.equal(options.headers.Authorization, 'Bearer ' + token);
      assert.equal(options.method, 'GET');
      return response({id: ownerId, login: 'pilialvu75-hue', ...overrides.user});
    }
    if (url === issueUrl + '/comments') {
      posts++;
      assert.equal(options.method, 'POST');
      assert.equal(options.headers.Authorization, 'Bearer ' + token);
      const body = JSON.parse(options.body);
      assert.deepEqual(Object.keys(body), ['body']);
      assert.ok([PILOT_COMMAND, '/ai-potenza correggi la somma in demo/calculator.py'].includes(body.body));
      calls.at(-1).command = body.body;
      if (overrides.postThrows) throw new Error('PRIVATE_RAW_NETWORK_ERROR ' + token);
      return response({id: commentId, user: {id: ownerId}, body: body.body,
        issue_url: issueUrl, html_url: issueWeb + '#issuecomment-' + commentId, ...overrides.comment},
      overrides.postStatus ?? 201);
    }
    // Public provenance lookups are deliberately unauthenticated.
    assert.equal(options.headers.Authorization, undefined);
    assert.equal(options.method, 'GET');
    if (url === repoUrl) return response({...repoData, ...overrides.repo});
    if (url === issueUrl) return response({...issueData, ...overrides.issue});
    if (url === refUrl) {
      refs++;
      return response({ref: 'refs/heads/main', object: {type: 'commit',
        sha: overrides.changeAfterPost && posts > 0 || overrides.wrongRef ? 'b'.repeat(40) : head}});
    }
    throw new Error('unexpected URL');
  }
  return {fetchImpl, calls, get posts() {return posts;}, get refs() {return refs;}};
}

function setup(t, options = {}) {
  const f = fixture(t, options);
  const github = githubFixture(options.github);
  let jwksCalls = 0;
  const config = {
    expectedOrigin: origin, accessIssuer: issuer, accessAudience: audience,
    configuredOwnerSubject: owner, configuredOwnerEmail: email,
    db: f.db, token, expectedHeadSha: head, enabled: true, tokenVerified: true,
    nowSeconds: () => now,
    accessFetch: async (url, opts) => {
      jwksCalls++;
      assert.equal(url, issuer + '/cdn-cgi/access/certs');
      assert.equal(opts.headers.Authorization, undefined);
      return Response.json({keys: [jwk]});
    },
    githubFetch: github.fetchImpl,
  };
  return {f, github, handler: createAiCoderPilotHandler({...config, ...options.config}),
    config, get jwksCalls() { return jwksCalls; }};
}
function payload(requestId = uuid(), mode = 'savings') {
  return {requestId, mode, task: PILOT_TASK, command: PILOT_COMMAND};
}
function request(assertion, body, options = {}) {
  const method = options.method || 'POST';
  const headers = new Headers();
  if (assertion !== null) headers.set('Cf-Access-Jwt-Assertion', assertion);
  if (options.origin !== null && method === 'POST') headers.set('Origin', options.origin ?? origin);
  if (options.site !== null) headers.set('Sec-Fetch-Site', options.site ?? 'same-origin');
  if (options.type !== null && method === 'POST') headers.set('Content-Type', options.type ?? 'application/json');
  if (options.extraHeaders) for (const [k,v] of Object.entries(options.extraHeaders)) headers.set(k,v);
  return new Request((options.url ?? origin) + (options.path ?? route), {
    method, headers, ...(method === 'POST' ? {body: typeof body === 'string' ? body : JSON.stringify(body)} : {}),
  });
}
async function result(res, status) {
  assert.equal(res.status, status);
  assert.equal(res.headers.get('cache-control'), 'no-store');
  assert.equal(res.headers.get('access-control-allow-origin'), null);
  assert.equal(res.headers.get('x-content-type-options'), 'nosniff');
  const data = await res.json();
  assert.equal(data.version, 1);
  assert.doesNotMatch(JSON.stringify(data), /verified-owner-subject|owner@example\.test|SYNTHETIC_OFFLINE_ONLY_TEST_TOKEN|PRIVATE_RAW/);
  return data;
}

test('actual signed owner sends fixed savings command and status retrieves verified comment only', async t => {
  const s = setup(t), auth = await sign(), p = payload();
  const first = await result(await s.handler(request(auth, p)), 202);
  assert.equal(first.created, true);
  assert.equal(first.state, 'comment_submitted');
  assert.equal(first.workflowStatus, 'not_verified');
  assert.equal(first.githubCommentUrl, issueWeb + '#issuecomment-' + commentId);
  assert.equal(first.events[0].actor, 'owner');
  assert.equal(first.events[1].kind, 'github_comment_confirmed');
  assert.equal(s.github.posts, 1);
  assert.equal(s.github.calls.find(x => x.method === 'POST').command, PILOT_COMMAND);
  assert.equal(s.f.writes, 2);
  const replay = await result(await s.handler(request(auth, p)), 200);
  assert.equal(replay.created, false);
  assert.equal(replay.jobId, first.jobId);
  assert.equal(s.github.posts, 1);
  for (const query of ['requestId=' + p.requestId, 'jobId=' + first.jobId]) {
    const read = await result(await s.handler(request(auth, null, {method: 'GET', path: route + '?' + query})), 200);
    assert.equal(read.jobId, first.jobId);
    assert.equal(read.workflowStatus, 'not_verified');
  }
  assert.equal(s.f.writes, 2);
});

test('power uses only its fixed owner command, replay cannot change mode', async t => {
  const s = setup(t), auth = await sign(), p = payload(uuid(), 'power');
  await result(await s.handler(request(auth, p)), 202);
  assert.equal(s.github.calls.find(x => x.method === 'POST').command,
    '/ai-potenza correggi la somma in demo/calculator.py');
  assert.equal((await result(await s.handler(request(auth, {...p, mode: 'savings'})), 409)).error, 'replay_conflict');
  assert.equal(s.github.posts, 1);
});

test('25 simultaneous same-request submissions have one claim/post; fresh UUID rate-limited', async t => {
  const s = setup(t), auth = await sign(), p = payload();
  const response = await Promise.all(Array.from({length: 25}, () => s.handler(request(auth, p))));
  const values = await Promise.all(response.map(async r => {
    assert.ok([200, 202].includes(r.status)); return r.json();
  }));
  assert.equal(values.filter(x => x.created).length, 1);
  assert.equal(new Set(values.map(x => x.jobId)).size, 1);
  assert.equal(s.f.sqlite.prepare('SELECT COUNT(*) AS n FROM web_ai_coder_pilot_jobs').get().n, 1);
  assert.equal(s.github.posts, 1);
  assert.equal((await result(await s.handler(request(auth, payload())), 409)).error, 'pilot_busy_or_limit');
  assert.equal(s.github.posts, 1);
});

test('absent/forged/wrong-audience Access claims and nonowner cannot read or write', async t => {
  const s = setup(t), p = payload();
  for (const assertion of [null, 'forged.jwt.value', await sign({aud: 'another'}), await sign({exp: now - 1})]) {
    await result(await s.handler(request(assertion, p, {extraHeaders: {
      Cookie: 'CF_Authorization=forged', Authorization: 'Bearer user-supplied', 'X-Principal': owner,
    }})), 401);
  }
  const legacyMismatch = await sign({email: 'tester@example.test'});
  await result(await s.handler(request(legacyMismatch, p)), 403);
  await result(await s.handler(request(legacyMismatch, null, {method: 'GET', path: route + '?requestId=' + p.requestId})), 403);
  assert.equal(s.f.prepares, 0);
  assert.equal(s.github.calls.length, 0);
});

test('strict same-origin and fetch-site guard before Access or storage', async t => {
  const s = setup(t), auth = await sign(), p = payload();
  for (const options of [{origin: null}, {origin: 'https://other.example'}, {site: 'cross-site'},
    {site: 'same-site'}, {url: 'https://preview.aivexus.pages.dev'}]) {
    await result(await s.handler(request(auth, p, options)), 403);
  }
  await result(await s.handler(request(auth, null, {method: 'GET', site: 'cross-site', path: route + '?requestId=' + p.requestId})), 403);
  assert.equal(s.jwksCalls, 0);
  assert.equal(s.f.prepares, 0);
});

test('arbitrary or duplicate JSON fields and unknown mode are never accepted', async t => {
  const s = setup(t), auth = await sign(), p = payload();
  for (const value of [
    {...p, command: 'my private prompt'}, {...p, task: 'other'}, {...p, mode: 'copilot'},
    {...p, requestId: 'not-an-id'}, {...p, repo: 'another'}, {...p, ownerSubject: owner},
    JSON.stringify(p).replace('"mode":"savings"', '"mode":"power","mode":"savings"'),
    '{malformed',
  ]) await result(await s.handler(request(auth, value)), 400);
  await result(await s.handler(request(auth, p, {type: 'text/plain'})), 415);
  await result(await s.handler(request(auth, {...p, command: 'x'.repeat(1500)})), 413);
  await result(await s.handler(request(auth, p, {path: route + '?extra=1'})), 400);
  assert.equal(s.f.prepares, 0);
  assert.equal(s.github.calls.length, 0);
});

test('missing dedicated fine-grained token, verified flag or head fails with no D1 or GitHub operations', async t => {
  const s = setup(t), auth = await sign(), p = payload();
  for (const config of [{enabled: false}, {tokenVerified: false}, {token: undefined},
    {token: 'ghp_classic_token_should_not_run'}, {expectedHeadSha: 'main'}]) {
    const off = createAiCoderPilotHandler({...s.config, ...config});
    assert.equal((await result(await off(request(auth,p)),503)).error, 'pilot_not_commissioned');
  }
  assert.equal(s.f.prepares, 0);
  assert.equal(s.github.calls.length, 0);
});

test('a different verified access subject cannot read another subject job even with configured email', async t => {
  const s = setup(t), auth = await sign(), p = payload();
  await result(await s.handler(request(auth, p)), 202);
  // Same verified owner email but changed subject must not inherit previous rows.
  const newer = await sign({sub: 'different-verified-subject'});
  await result(await s.handler(request(newer, null, {method: 'GET', path: route + '?requestId=' + p.requestId})), 404);
  const off = createAiCoderPilotHandler({...s.config, enabled: false, token: null});
  const old = await result(await off(request(auth, null, {method: 'GET', path: route + '?requestId=' + p.requestId})), 200);
  assert.equal(old.state, 'comment_submitted');
});

test('invalid lookup parameters rejected, no storage side effects', async t => {
  const s = setup(t), auth = await sign();
  for (const q of ['', '?unknown=' + uuid(), '?requestId=bad',
    '?requestId=' + uuid() + '&requestId=' + uuid(), '?requestId=' + uuid() + '&jobId=' + uuid()]) {
    await result(await s.handler(request(auth, null, {method: 'GET', path: route + q})), 400);
  }
  assert.equal(s.f.prepares, 0);
  assert.equal(s.github.calls.length, 0);
});

test('GitHub wrong owner, visibility, issue identity or pinned ref cannot claim or post', async t => {
  const auth = await sign();
  for (const github of [{user: {id: 1}}, {repo: {id: 1}}, {repo: {private: true}},
    {repo: {default_branch: 'other'}}, {issue: {id: 1}}, {issue: {locked: true}},
    {issue: {pull_request: {}}}, {wrongRef: true}]) {
    const s = setup(t, {github});
    assert.equal((await result(await s.handler(request(auth, payload())), 503)).error, 'pilot_preflight_failed');
    assert.equal(s.f.writes, 0);
    assert.equal(s.github.posts, 0);
  }
});

test('existing D1 schema missing fails closed before public preflight', async t => {
  const s = setup(t, {installSchema: false});
  await result(await s.handler(request(await sign(), payload())), 503);
  assert.equal(s.github.calls.length, 0);
});

test('ambiguous timeout or malformed GitHub response is review_required, never replays', async t => {
  const auth = await sign();
  for (const github of [{postThrows: true}, {comment: {body: 'unexpected'}}, {postStatus: 429}]) {
    const s = setup(t, {github}), p = payload();
    const status = await result(await s.handler(request(auth,p)),202);
    assert.equal(status.state,'review_required');
    assert.equal(status.githubCommentId, undefined);
    assert.equal(status.workflowStatus, 'not_verified');
    assert.equal((await result(await s.handler(request(auth,p)),200)).state,'review_required');
    await result(await s.handler(request(auth,payload())),409);
    assert.equal(s.github.posts,1);
  }
});

test('main moved after POST records known comment but requires review', async t => {
  const s = setup(t, {github: {changeAfterPost:true}});
  const status = await result(await s.handler(request(await sign(),payload())),202);
  assert.equal(status.state,'review_required');
  assert.equal(status.githubCommentId,commentId);
  assert.equal(status.workflowStatus,'not_verified');
  assert.equal(s.github.posts,1);
});

test('post-before-storage failure leaves durable dispatching claim and stops replay', async t => {
  const s = setup(t), auth = await sign(), p = payload();
  s.f.failFinish();
  assert.equal((await result(await s.handler(request(auth,p)),503)).error,'dispatch_outcome_unavailable');
  const again = await result(await s.handler(request(auth,p)),200);
  assert.equal(again.state,'dispatching');
  assert.equal(again.githubCommentId,undefined);
  await result(await s.handler(request(auth,payload())),409);
  assert.equal(s.github.posts,1);
});

test('impossible stored state rejected by SQL CHECK; migration is idempotent', async t => {
  const f = fixture(t);
  f.sqlite.exec(schema);
  assert.throws(() => f.sqlite.prepare([
    'INSERT INTO web_ai_coder_pilot_jobs(owner_subject,request_id,job_id,task,mode,expected_head_sha,state)',
    "VALUES(?,?,?,'synthetic-addition','savings',?,'comment_submitted')",
  ].join(' ')).run(owner,uuid(),uuid(),head));
});

test('actual Pages adapter defaults off and ignores broader runner credential', async t => {
  const f = fixture(t);
  const fresh = Math.floor(Date.now()/1000);
  const assertion = await sign({iat:fresh-30,nbf:fresh-30,exp:fresh+300});
  let githubCalls = 0;
  t.mock.method(globalThis, 'fetch', async url => {
    if(url===issuer+'/cdn-cgi/access/certs') return Response.json({keys:[jwk]});
    githubCalls++;
    throw new Error('must not fetch');
  });
  const env = {
    AIVEXUS_WEB_ORIGIN:origin, AIVEXUS_WEB_ACCESS_ISSUER:issuer,
    AIVEXUS_WEB_ACCESS_AUDIENCE:audience, AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT:owner,
    AIVEXUS_WEB_OWNER_EMAIL:email, AIVEXUS_WEB_D1:f.db,
    AIVEXUS_WEB_GITHUB_TOKEN:token, AI_CODER_PILOT_EXPECTED_SHA:head,
  };
  assert.equal((await result(await onRequest({request:request(assertion,payload()),env}),503)).error,
    'pilot_not_commissioned');
  assert.equal(githubCalls,0);
  assert.equal(f.writes,0);
});

test('owner-only capability is local, fail-closed and does not dispatch', async t => {
  const s = setup(t), auth = await sign();
  const options = {method:'GET',path:route+'?capability=1'};
  const ready = await result(await s.handler(request(auth,null,options)),200);
  assert.deepEqual(ready,{version:1,ok:true,task:PILOT_TASK,ready:true});
  assert.equal(s.f.writes,0);
  assert.equal(s.github.calls.length,0);
  const off = createAiCoderPilotHandler({...s.config,enabled:false});
  assert.equal((await result(await off(request(auth,null,options)),200)).ready,false);
  const missing = setup(t,{installSchema:false});
  assert.equal((await result(await missing.handler(request(auth,null,options)),200)).ready,false);
  await result(await s.handler(request(null,null,options)),401);
  await result(await s.handler(request(await sign({email:'tester@example.test'}),null,options)),403);
  await result(await s.handler(request(auth,null,{...options,site:'cross-site'})),403);
  await result(await s.handler(request(auth,null,{...options,path:route+'?capability=2'})),400);
  assert.equal(s.github.calls.length,0);
});
