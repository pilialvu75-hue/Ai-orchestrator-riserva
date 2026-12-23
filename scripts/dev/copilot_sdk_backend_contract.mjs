// No HTTP listener, OAuth endpoint, background job, or live provider adapter.
// Pure owner-scoped backend contract for offline synthetic tests only.
import { createHash } from 'node:crypto';
import { isExactCopilotModel } from './copilot_sdk_backend_host.mjs';

const validId = x => typeof x === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(x);
const validCap = x => Number.isSafeInteger(x) && x > 0 && x <= 32768;
const validCredits = x => typeof x === 'number' && Number.isFinite(x) && x > 0;
const status = code => ({status:code});
const SESSION_TTL_MS = 15 * 60 * 1000;
const MAX_REQUESTS_PER_SESSION = 32;
const MAX_SESSIONS = 128;
// Pinned SDK host returns these before sendAndWait (cleanup failure overrides them).
const provenBeforeSend = new Set(['not_authenticated','model_unavailable','host_unavailable',
  'authorization_required','invalid_request','sdk_pin_mismatch','session_isolation_unavailable',
  'session_policy_unverified']);
const durableDenials=new Set(['request_conflict','request_replay_unavailable','in_progress',
  'owner_cleanup_unverified','capacity_reached']);
const permitted = new Set(['not_authenticated','model_unavailable','host_unavailable',
  'authorization_required','invalid_request','sdk_pin_mismatch','session_isolation_unavailable',
  'session_policy_unverified','invalid_text_reply','timeout','sdk_failed','cleanup_failed']);

export function createCopilotBackendContract({
  enabled = false,
  verifyAppSession, getAuthorizedOAuth, authorizeBudget,
  sdkHost, requestJournal, now = () => Date.now(),
} = {}) {
  const sessions = new Map();
  const inflightOwners = new Set();
  // Cleanup uncertainty is a fail-closed owner quarantine, not a retry signal.
  const blockedOwners = new Set();
  const configured = enabled === true &&
    typeof verifyAppSession === 'function' && typeof getAuthorizedOAuth === 'function' &&
    typeof authorizeBudget === 'function' && typeof sdkHost?.listModels === 'function' &&
    typeof sdkHost?.completeText === 'function' &&
    // Omission exists only for the standalone synthetic contract. The owner
    // loopback host always opens its persistent journal before composition.
    (requestJournal===undefined || typeof requestJournal?.reserve==='function' &&
      typeof requestJournal?.finish==='function');
  async function context(proof) {
    if (!configured) return null;
    const verified = await verifyAppSession(proof);
    const time = now();
    if (!validId(verified?.ownerId) || !validId(verified?.sessionId) ||
        !Number.isSafeInteger(verified?.expiresAt) || verified.expiresAt <= time ||
        verified.expiresAt > time + SESSION_TTL_MS || verified.audience !== 'aivexus-copilot')
      return null;
    return Object.freeze({ownerId:verified.ownerId,sessionId:verified.sessionId,
      expiresAt:verified.expiresAt,audience:verified.audience});
  }
  function sameOwner(a, b) {
    return a?.ownerId === b.ownerId && a.sessionId === b.sessionId;
  }
  async function auth(ctx) {
    const oauth = await getAuthorizedOAuth(ctx);
    if (!sameOwner(oauth, ctx) || oauth.source !== 'official-github-user-oauth' ||
        !Number.isSafeInteger(oauth.expiresAt) || oauth.expiresAt <= now() ||
        typeof oauth.accessToken !== 'string' ||
        !/^gh[ou]_[A-Za-z0-9_]{12,4096}$/.test(oauth.accessToken)) return null;
    return Object.freeze({ownerId:oauth.ownerId,sessionId:oauth.sessionId,
      expiresAt:oauth.expiresAt,source:oauth.source,accessToken:oauth.accessToken});
  }
  function purge() {
    for (const [key, state] of sessions)
      if (state.expiresAt <= now() && state.pending === 0) sessions.delete(key);
  }
  function safeFailure(value) {
    return status(permitted.has(value?.status) ? value.status : 'sdk_failed');
  }
  function validBody(body) {
    return body && typeof body === 'object' && !Array.isArray(body) &&
      Object.keys(body).sort().join(',') === 'maxOutputTokens,model,requestId,text' &&
      validId(body.requestId) && isExactCopilotModel(body.model) &&
      typeof body.text === 'string' && body.text.trim() && body.text.length <= 12000 &&
      validCap(body.maxOutputTokens);
  }
  return {
    async listModels({proof} = {}) {
      try {
        const ctx = await context(proof);
        if (!ctx) return status(configured ? 'authorization_required' : 'disabled');
        const oauth = await auth(ctx);
        if (!oauth) return status('authorization_required');
        const value = await sdkHost.listModels(oauth);
        if (value?.status !== 'catalog' || !Array.isArray(value.models))
          return safeFailure(value);
        if (ctx.expiresAt <= now()) return status('authorization_required');
        return {status:'catalog', models:value.models.flatMap(row =>
          isExactCopilotModel(row?.id) && validCap(row.maxOutputTokens) &&
          value.models.filter(other => other?.id === row.id).length === 1
            ? [{id:row.id,maxOutputTokens:row.maxOutputTokens}] : [])};
      } catch { return status('authorization_required'); }
    },
    async completeText({proof, body} = {}) {
      let ctx, oauth;
      try {
        ctx = await context(proof);
        if (!ctx) return status(configured ? 'authorization_required' : 'disabled');
        if (!validBody(body)) return status('invalid_request');
        // Snapshot exact input; never allow caller mutations after reservation.
        body = Object.freeze({...body});
        oauth = await auth(ctx);
        if (!oauth) return status('authorization_required');
      } catch { return status('authorization_required'); }

      purge();
      const sessionKey = JSON.stringify([ctx.ownerId,ctx.sessionId]);
      let state = sessions.get(sessionKey);
      if (!state) {
        if (sessions.size >= MAX_SESSIONS) return status('capacity_reached');
        state = {expiresAt:ctx.expiresAt,pending:0,receipts:new Map()};
        sessions.set(sessionKey,state);
      }
      // A server-side session identifier must never be extended or reused.
      if (ctx.expiresAt !== state.expiresAt || ctx.expiresAt <= now())
        return status('authorization_required');
      const digest = createHash('sha256').update(JSON.stringify([
        body.model,body.text,body.maxOutputTokens,
      ])).digest('hex');
      const old = state.receipts.get(body.requestId);
      if (old) {
        if (old.digest !== digest) return status('request_conflict');
        return old.result ? {...old.result} : status('in_progress');
      }
      if (state.receipts.size >= MAX_REQUESTS_PER_SESSION)
        return status('session_limit_reached');
      if (blockedOwners.has(ctx.ownerId) || blockedOwners.size >= MAX_SESSIONS)
        return status('owner_cleanup_unverified');
      if (inflightOwners.has(ctx.ownerId)) return status('owner_busy');
      // Durable reservation uses the owner + request identity across renewed
      // app proofs, host restarts and processes. It must commit before any
      // asynchronous budget/SDK work. Response text lives only in memory.
      let lease=null;
      if(requestJournal!==undefined){
        let claim;
        try{claim=requestJournal.reserve({ownerId:ctx.ownerId,requestId:body.requestId,requestDigest:digest});}
        catch{return status('host_unavailable');}
        if(claim?.status!=='reserved')
          return status(durableDenials.has(claim?.status)?claim.status:'host_unavailable');
        if(typeof claim.lease!=='string'||!/^[a-f0-9]{64}$/.test(claim.lease))return status('host_unavailable');
        lease=claim.lease;
      }
      const receipt = {digest,result:null};
      state.receipts.set(body.requestId,receipt);
      state.pending++;
      inflightOwners.add(ctx.ownerId);
      let outcome = status('budget_denied');
      let sdkEntered=false, authorizedDelivery=true;
      try {
        const grant = await authorizeBudget({
          ownerId:ctx.ownerId,sessionId:ctx.sessionId,requestId:body.requestId,
          model:body.model,maxOutputTokens:body.maxOutputTokens,
          requestDigest:digest,inputBytes:Buffer.byteLength(body.text,'utf8'),
        });
        if (sameOwner(grant,ctx) && grant.requestId === body.requestId &&
            grant.model === body.model && grant.requestDigest === digest &&
            grant.approved === true &&
            grant.noOverageVerified === true &&
            Number.isSafeInteger(grant.expiresAt) && grant.expiresAt > now() &&
            grant.expiresAt <= ctx.expiresAt &&
            validCap(grant.maxOutputTokens) && validCredits(grant.maxAiCredits) &&
            ctx.expiresAt > now() && oauth.expiresAt > now()) {
          const refreshed=await context(proof);
          if(!refreshed||!sameOwner(refreshed,ctx)||refreshed.expiresAt!==ctx.expiresAt||
            ctx.expiresAt<=now()||oauth.expiresAt<=now()||grant.expiresAt<=now()){
            outcome=status('authorization_required');
          } else {
            const cap = Math.min(grant.maxOutputTokens,body.maxOutputTokens);
            sdkEntered=true;
            const value = await sdkHost.completeText({
              oauth,model:body.model,text:body.text,
              requestId:body.requestId,maxOutputTokens:cap,maxAiCredits:grant.maxAiCredits,
            });
            if (value?.status === 'completed' && typeof value.text === 'string' &&
                value.text.trim() && value.text.length <= 96000 &&
                validCap(value.requestedOutputCap) && value.requestedOutputCap <= cap) {
              outcome = {status:'completed',text:value.text,
                requestedOutputCap:value.requestedOutputCap};
            } else outcome = safeFailure(value);
          }
        }
      } catch { outcome = status('sdk_failed'); }
      finally {
        // Refresh the exact proof after the asynchronous SDK call. A revoked
        // proof must not receive or retain response text, but does not erase
        // knowledge of a completed or uncertain provider outcome.
        if(sdkEntered){
          try{
            const refreshed=await context(proof);
            authorizedDelivery=!!refreshed&&sameOwner(refreshed,ctx)&&refreshed.expiresAt===ctx.expiresAt;
          }catch{authorizedDelivery=false;}
        }
        if(lease!==null){
          // Timeout, cleanup failure or ambiguous/invalid upstream result after
          // entry into the SDK must not become a reusable grant. Quarantine the
          // owner durably until separately reconciled; there is no reset path.
          const uncertain=sdkEntered&&outcome.status!=='completed'&&!provenBeforeSend.has(outcome.status);
          try{
            if(requestJournal.finish({ownerId:ctx.ownerId,requestId:body.requestId,lease,
              state:uncertain?'uncertain':'settled'})!==true)throw new Error('Unverified settlement');
            if(uncertain)blockedOwners.add(ctx.ownerId);
          }catch{
            blockedOwners.add(ctx.ownerId);
            outcome=status('owner_cleanup_unverified');
          }
        }
        if (outcome.status === 'cleanup_failed') blockedOwners.add(ctx.ownerId);
        receipt.result = Object.freeze(authorizedDelivery ? outcome : status('authorization_required'));
        state.pending--;
        inflightOwners.delete(ctx.ownerId);
      }
      // A session that expired during work cannot receive retained text.
      return authorizedDelivery && ctx.expiresAt > now() ? {...outcome} : status('authorization_required');
    },
  };
}
