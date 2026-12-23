// Owner-only Web bridge for the exact public synthetic AI Coder pilot.
// No user prompt, identity, request ID or private project data crosses to GitHub.
// No native auth, provider calls, workflow status claims, merges or general dispatch.
import { createCloudflareAccessPrincipalResolver } from './cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from './web_owner_role.mjs';

export const PILOT_TASK = 'synthetic-addition';
export const PILOT_COMMAND = '/ai correggi la somma in demo/calculator.py';
const COMMAND = Object.freeze({
  savings: PILOT_COMMAND,
  power: '/ai-potenza correggi la somma in demo/calculator.py',
});
const REPO = 'pilialvu75-hue/AIVEXUS-AI-Coder-Pilot';
const OWNER_ID = 277179741;
const REPO_ID = 1508533537;
const ISSUE_ID = 7214064323;
const API = 'https://api.github.com';
const REPO_URL = API + '/repos/' + REPO;
const ISSUE_URL = REPO_URL + '/issues/1';
const ISSUE_WEB = 'https://github.com/' + REPO + '/issues/1';
const REF_URL = REPO_URL + '/git/ref/heads/main';
const ROUTE = '/api/cantiere/ai-coder/jobs';
const HEAD = /^[a-f0-9]{40}$/;
const UUID = /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const FINE_GRAINED = /^github_pat_[A-Za-z0-9_]{20,250}$/;
const JSON_TYPE = /^application\/json(?:\s*;\s*charset=utf-8)?$/i;
const GITHUB_JSON = /^application\/(?:json|vnd\.github\+json)(?:\s*;|$)/i;
const STATES = new Set(['dispatching', 'comment_submitted', 'review_required']);

const reply = (status, data) => new Response(JSON.stringify({version: 1, ...data}), {
  status, headers: {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'no-referrer',
  },
});
const reject = (status, error) => reply(status, {ok: false, error});
const modeValid = value => value === 'savings' || value === 'power';
const validId = value => Number.isSafeInteger(value) && value > 0;
const validTime = value => Number.isSafeInteger(value) && value > 0 && value <= 8640000000000;
const uuid = value => typeof value === 'string' && UUID.test(value);

function validOrigin(value) {
  try {
    const url = new URL(value);
    return typeof value === 'string' && url.protocol === 'https:' &&
      url.origin === value && !url.username && !url.password;
  } catch (_) { return false; }
}

async function boundedText(message, maxBytes) {
  const size = message.headers?.get('content-length');
  if (size != null && (!/^\d+$/.test(size) || Number(size) > maxBytes)) {
    return {error: 'too_large'};
  }
  const reader = message.body?.getReader?.();
  if (!reader) return {error: 'invalid'};
  let count = 0;
  const chunks = [];
  try {
    while (true) {
      const {done, value} = await reader.read();
      if (done) break;
      if (!(value instanceof Uint8Array)) return {error: 'invalid'};
      count += value.byteLength;
      if (count > maxBytes) {
        await reader.cancel().catch(() => {});
        return {error: 'too_large'};
      }
      chunks.push(value);
    }
    const bytes = new Uint8Array(count);
    let at = 0;
    for (const chunk of chunks) { bytes.set(chunk, at); at += chunk.byteLength; }
    return {text: new TextDecoder('utf-8', {fatal: true}).decode(bytes)};
  } catch (_) { return {error: 'invalid'}; }
  finally { reader.releaseLock(); }
}

async function readRequest(request) {
  if (!JSON_TYPE.test(request.headers.get('content-type') || '')) {
    return {error: 'json_required', status: 415};
  }
  const body = await boundedText(request, 1024);
  if (body.error) return body.error === 'too_large' ?
    {error: 'request_too_large', status: 413} : {error: 'invalid_request', status: 400};
  try {
    const value = JSON.parse(body.text);
    // Closed string-only schema: all four values are restricted ASCII strings
    // without quotes/colons. Count key tokens too so duplicate JSON fields
    // cannot be silently collapsed by JSON.parse.
    const keys = body.text.match(/"(?:[^"\\]|\\.)*"\s*:/g);
    if (!value || Array.isArray(value) || typeof value !== 'object' ||
        keys?.length !== 4 || Object.keys(value).sort().join(',') !== 'command,mode,requestId,task' ||
        !uuid(value.requestId) || !modeValid(value.mode) || value.task !== PILOT_TASK ||
        value.command !== PILOT_COMMAND) return {error: 'unsupported_request', status: 400};
    // No browser command or raw input is returned for transmission.
    return {requestId: value.requestId, mode: value.mode};
  } catch (_) { return {error: 'invalid_request', status: 400}; }
}

const SELECT = [
  'SELECT request_id AS requestId, job_id AS jobId, task, mode, state,',
  'github_comment_id AS commentId, created_at AS createdAt, outcome_at AS outcomeAt',
  'FROM web_ai_coder_pilot_jobs WHERE owner_subject = ?1',
].join(' ');
const CLAIM = [
  'INSERT INTO web_ai_coder_pilot_jobs',
  '(owner_subject, request_id, job_id, task, mode, expected_head_sha, state)',
  "SELECT ?1, ?2, ?3, 'synthetic-addition', ?4, ?5, 'dispatching'",
  'WHERE NOT EXISTS (SELECT 1 FROM web_ai_coder_pilot_jobs',
  " WHERE owner_subject = ?1 AND (state IN ('dispatching','review_required')",
  ' OR created_at > unixepoch() - 60))',
  'AND (SELECT COUNT(*) FROM web_ai_coder_pilot_jobs WHERE owner_subject = ?1',
  ' AND created_at >= unixepoch() - 86400) < 10',
  'ON CONFLICT(owner_subject, request_id) DO NOTHING',
].join(' ');
const FINISH = [
  'UPDATE web_ai_coder_pilot_jobs SET state = ?5, github_comment_id = ?6, outcome_at = unixepoch()',
  "WHERE owner_subject = ?1 AND request_id = ?2 AND job_id = ?3",
  " AND expected_head_sha = ?4 AND state = 'dispatching'",
].join(' ');

function validateRow(row) {
  if (!row || !uuid(row.requestId) || !uuid(row.jobId) || row.task !== PILOT_TASK ||
      !modeValid(row.mode) || !STATES.has(row.state) || !validTime(row.createdAt) ||
      (row.state === 'dispatching' ? (row.outcomeAt !== null || row.commentId !== null) :
        (!validTime(row.outcomeAt) || row.outcomeAt < row.createdAt)) ||
      (row.commentId !== null && !validId(row.commentId)) ||
      (row.state === 'comment_submitted' && !validId(row.commentId))) {
    throw new Error('inconsistent pilot record');
  }
  return row;
}
async function readJob(db, ownerSubject, key, value) {
  // key is selected by the server, not supplied SQL.
  if (key !== 'request_id' && key !== 'job_id') throw new Error('invalid lookup');
  const row = await db.prepare(SELECT + ' AND ' + key + ' = ?2').bind(ownerSubject, value).first();
  return row == null ? null : validateRow(row);
}
function jobView(row, created) {
  const data = validateRow(row);
  const event = {sequence: 1, actor: 'owner', kind: 'request_accepted',
    at: data.createdAt, evidence: 'durable_claim'};
  const events = [event];
  if (data.state !== 'dispatching') {
    events.push({sequence: 2, actor: 'ai-coder',
      kind: data.state === 'comment_submitted' ? 'github_comment_confirmed' : 'dispatch_review_required',
      at: data.outcomeAt, evidence: data.commentId ? 'github_comment' : 'durable_outcome'});
  }
  return {
    ok: true, ...(typeof created === 'boolean' ? {created} : {}),
    requestId: data.requestId, jobId: data.jobId, task: PILOT_TASK, mode: data.mode,
    state: data.state, events,
    ...(data.commentId ? {githubCommentId: data.commentId,
      githubCommentUrl: ISSUE_WEB + '#issuecomment-' + data.commentId} : {}),
    // A recorded comment is not evidence that a workflow started or passed.
    workflowStatus: 'not_verified',
  };
}
function changes(result) {
  if (result?.success !== true || ![0, 1].includes(result.meta?.changes)) {
    throw new Error('invalid D1 mutation result');
  }
  return result.meta.changes;
}

function dedicatedConfig(token, expectedHeadSha, enabled, tokenVerified) {
  // Fine-grained PAT format alone is not proof of scoped permissions.
  // Operator must separately verify exactly the pilot repository and
  // Issues write (metadata read), no broad runner token, before enabling.
  return enabled === true && tokenVerified === true &&
    typeof token === 'string' && FINE_GRAINED.test(token) &&
    typeof expectedHeadSha === 'string' && HEAD.test(expectedHeadSha);
}

function createPilotGitHubClient({token, expectedHeadSha, fetchImpl}) {
  async function json(url, {useToken = false, body, expectedStatus = 200} = {}) {
    // All endpoints are fixed constants controlled by this module.
    try {
      const response = await fetchImpl(url, {
        method: body === undefined ? 'GET' : 'POST',
        redirect: 'manual', credentials: 'omit', cache: 'no-store',
        signal: AbortSignal.timeout(5000),
        headers: {
          Accept: 'application/vnd.github+json',
          'X-GitHub-Api-Version': '2026-03-10',
          'User-Agent': 'Aivexus-Web-AI-Coder-Pilot',
          ...(useToken ? {Authorization: 'Bearer ' + token} : {}),
          ...(body === undefined ? {} : {'Content-Type': 'application/json'}),
        },
        ...(body === undefined ? {} : {body: JSON.stringify(body)}),
      });
      if (response?.status !== expectedStatus || response.redirected ||
          (response.url && response.url !== url) ||
          !GITHUB_JSON.test(response.headers?.get('content-type') || '')) return null;
      const read = await boundedText(response, 65536);
      if (read.error) return null;
      const data = JSON.parse(read.text);
      return data && typeof data === 'object' && !Array.isArray(data) ? data : null;
    } catch (_) { return null; }
  }

  async function pinnedHead() {
    // Public GET, no credential: the PAT does not need Contents permissions.
    const ref = await json(REF_URL);
    return ref?.ref === 'refs/heads/main' && ref.object?.type === 'commit' &&
      ref.object?.sha === expectedHeadSha;
  }

  async function preflight() {
    const user = await json(API + '/user', {useToken: true});
    if (user?.id !== OWNER_ID || user.login !== 'pilialvu75-hue') return false;
    const repo = await json(REPO_URL);
    if (repo?.id !== REPO_ID || repo.full_name !== REPO || repo.owner?.id !== OWNER_ID ||
        repo.private !== false || repo.visibility !== 'public' || repo.default_branch !== 'main' ||
        repo.archived !== false || repo.disabled !== false || repo.has_issues !== true) return false;
    const issue = await json(ISSUE_URL);
    if (issue?.id !== ISSUE_ID || issue.number !== 1 || issue.user?.id !== OWNER_ID ||
        issue.state !== 'open' || issue.locked !== false || issue.pull_request != null ||
        issue.html_url !== ISSUE_WEB || issue.repository_url !== REPO_URL) return false;
    return pinnedHead();
  }

  async function submit(mode) {
    // Check the expected reviewed main immediately before the single POST.
    // Unknown outcome including timeout/invalid response is NEVER retried.
    if (!modeValid(mode) || !await pinnedHead()) return {state: 'review_required', commentId: null};
    const command = COMMAND[mode];
    const comment = await json(ISSUE_URL + '/comments', {
      useToken: true, expectedStatus: 201, body: {body: command},
    });
    if (!validId(comment?.id) || comment.user?.id !== OWNER_ID ||
        comment.body !== command || comment.issue_url !== ISSUE_URL ||
        comment.html_url !== ISSUE_WEB + '#issuecomment-' + comment.id) {
      return {state: 'review_required', commentId: null};
    }
    // A moved/unknown branch after POST is explicitly marked for review;
    // a known comment remains recorded, not silently resubmitted.
    return {state: await pinnedHead() ? 'comment_submitted' : 'review_required',
      commentId: comment.id};
  }
  return {preflight, submit};
}

/**
 * Trusted server-only constructor. Neither credentials/expected head nor
 * Access owner bindings, origin, dependencies or policy come from request JSON.
 */
export function createAiCoderPilotHandler({
  expectedOrigin, accessIssuer, accessAudience, configuredOwnerSubject, configuredOwnerEmail,
  db, token, expectedHeadSha, enabled = false, tokenVerified = false,
  accessFetch, githubFetch = fetch, nowSeconds,
} = {}) {
  const resolver = createCloudflareAccessPrincipalResolver({
    expectedIssuer: accessIssuer, expectedAudience: accessAudience,
    ...(accessFetch ? {fetchImpl: accessFetch} : {}),
    ...(nowSeconds ? {nowSeconds} : {}),
  });
  return async request => {
    if (!validOrigin(expectedOrigin) || typeof db?.prepare !== 'function') {
      return reject(503, 'bridge_unavailable');
    }
    if (!request?.headers || !['GET', 'POST'].includes(request.method)) {
      return reject(405, 'method_not_allowed');
    }
    let url;
    try { url = new URL(request.url); } catch (_) { return reject(400, 'invalid_request'); }
    const post = request.method === 'POST';
    const origin = request.headers.get('origin');
    const site = request.headers.get('sec-fetch-site');
    if (url.origin !== expectedOrigin || (post ? origin !== expectedOrigin :
        origin !== null && origin !== expectedOrigin) ||
        (site !== null && site !== 'same-origin' && !(!post && site === 'none'))) {
      return reject(403, 'origin_forbidden');
    }
    if (url.pathname !== ROUTE || (post && url.searchParams.size)) {
      return reject(400, 'invalid_request');
    }

    let verified;
    try { verified = await resolver.resolve(request); }
    catch (_) { return reject(503, 'access_unavailable'); }
    if (!verified?.ok || verified.principal?.verifiedBy !== 'cloudflare-access-jwt') {
      return ['access_keys_unavailable','invalid_access_configuration'].includes(verified?.reason) ?
        reject(503, 'access_unavailable') : reject(401, 'access_denied');
    }
    const ownerSubject = existingWebOwnerSubject({
      principal: verified.principal, configuredSubject: configuredOwnerSubject,
      configuredEmail: configuredOwnerEmail,
    });
    if (!ownerSubject) return reject(403, 'owner_required');

    if (!post) {
      // Readiness is an owner-only local configuration/schema check, not a
      // provider availability assertion or an external GitHub preflight.
      if (url.searchParams.size === 1 && url.searchParams.get('capability') === '1') {
        const configured = dedicatedConfig(token, expectedHeadSha, enabled, tokenVerified) &&
          typeof githubFetch === 'function';
        if (!configured) return reply(200, {ok: true, task: PILOT_TASK, ready: false});
        try {
          await db.prepare(SELECT + ' LIMIT 1').bind(ownerSubject).first();
          return reply(200, {ok: true, task: PILOT_TASK, ready: true});
        } catch (_) { return reply(200, {ok: true, task: PILOT_TASK, ready: false}); }
      }
      const requestId = url.searchParams.get('requestId');
      const jobId = url.searchParams.get('jobId');
      if (url.searchParams.size !== 1 ||
          !(uuid(requestId) && jobId === null || uuid(jobId) && requestId === null)) {
        return reject(400, 'invalid_request');
      }
      try {
        const row = await readJob(db, ownerSubject, requestId ? 'request_id' : 'job_id', requestId || jobId);
        return row ? reply(200, jobView(row)) : reject(404, 'job_not_found');
      } catch (_) { return reject(503, 'storage_unavailable'); }
    }

    const input = await readRequest(request);
    if (input.error) return reject(input.status, input.error);
    if (!dedicatedConfig(token, expectedHeadSha, enabled, tokenVerified) ||
        typeof githubFetch !== 'function') return reject(503, 'pilot_not_commissioned');
    const {requestId, mode} = input;
    let jobId;
    const github = createPilotGitHubClient({token, expectedHeadSha, fetchImpl: githubFetch});
    try {
      const prior = await readJob(db, ownerSubject, 'request_id', requestId);
      if (prior) return prior.mode === mode ? reply(200, jobView(prior, false)) :
        reject(409, 'replay_conflict');
      // Schema/binding failures above and remote identity/provenance failures
      // here prevent any write or command submission.
      if (!await github.preflight()) return reject(503, 'pilot_preflight_failed');
      jobId = crypto.randomUUID();
      const claim = await db.prepare(CLAIM).bind(ownerSubject, requestId, jobId, mode, expectedHeadSha).run();
      if (changes(claim) === 0) {
        const existing = await readJob(db, ownerSubject, 'request_id', requestId);
        if (!existing) return reject(409, 'pilot_busy_or_limit');
        return existing.mode === mode ? reply(200, jobView(existing, false)) :
          reject(409, 'replay_conflict');
      }
      // Only a durable unique claim holder can post, even under concurrency.
      // No automatic lease release: a process death or storage error after
      // POST leaves the claim persistent for explicit operator reconciliation.
      const outcome = await github.submit(mode);
      if (changes(await db.prepare(FINISH).bind(ownerSubject, requestId, jobId, expectedHeadSha,
        outcome.state, outcome.commentId).run()) !== 1) {
        return reject(503, 'dispatch_outcome_unavailable');
      }
      const saved = await readJob(db, ownerSubject, 'request_id', requestId);
      if (!saved) return reject(503, 'dispatch_outcome_unavailable');
      return reply(202, jobView(saved, true));
    } catch (_) {
      // If a claim or POST may have succeeded, status lookup with the same
      // requestId is safe; never replay with a fresh request ID automatically.
      return reject(503, jobId ? 'dispatch_outcome_unavailable' : 'storage_unavailable');
    }
  };
}
