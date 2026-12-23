// Source-only, isolated Worker qualification. No production Pages route or deployment.
// Dedicated synthetic-only D1 database. Never bind to AIVEXUS_WEB_D1.
import {verifyGithubCooldownIdentity} from './github_actions_oidc_cooldown.mjs';
import {createD1CooldownOperation} from './d1_provider_cooldown_store.mjs';

const JWKS = 'https://token.actions.githubusercontent.com/.well-known/jwks';
const PROVIDER = 'gemini'; // Synthetic sentinel only. No Gemini call.
const TTL = 600;
const MAX_JWKS = 65536;
const CLAIM = `INSERT INTO ai_coder_cooldown_qualification(phase,run_digest,created,status)
SELECT ?1,?2,?3,'started'
WHERE NOT EXISTS(SELECT 1 FROM ai_coder_cooldown_qualification WHERE phase=?1 OR run_digest=?2)
  AND ((?1='write' AND NOT EXISTS(SELECT 1 FROM ai_coder_cooldown_qualification))
    OR (?1='read' AND EXISTS(SELECT 1 FROM ai_coder_cooldown_qualification
      WHERE phase='write' AND status='completed' AND created<=?3 AND created+600>?3))
    OR (?1='expiry' AND EXISTS(SELECT 1 FROM ai_coder_cooldown_qualification
      WHERE phase='write' AND status='completed' AND created+600<=?3)
      AND EXISTS(SELECT 1 FROM ai_coder_cooldown_qualification WHERE phase='read' AND status='completed')))
ON CONFLICT DO NOTHING`;
const FINISH = `UPDATE ai_coder_cooldown_qualification SET status='completed'
WHERE phase=?1 AND run_digest=?2 AND status='started'`;
const WRITE_TIME = `SELECT created FROM ai_coder_cooldown_qualification WHERE phase='write' AND status='completed'`;
const response=(status,body)=>Response.json(body,{status,headers:{
  'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}});
const blocked=(status,code)=>response(status,{ok:false,code});

async function fetchJwks(fetchImpl) {
  const result=await fetchImpl(JWKS,{method:'GET',redirect:'manual',credentials:'omit',
    signal:AbortSignal.timeout(5000),headers:{Accept:'application/json'}});
  if(result.status!==200 || !result.body) throw Error();
  const reader=result.body.getReader();
  const chunks=[]; let size=0;
  try {
    while(true) {
      const {done,value}=await reader.read();
      if(done)break;
      size+=value.byteLength;
      if(size>MAX_JWKS) throw Error();
      chunks.push(value);
    }
  } finally {await reader.cancel().catch(()=>{});}
  const raw=new Uint8Array(size);
  let offset=0;
  for(const chunk of chunks){raw.set(chunk,offset);offset+=chunk.length;}
  return JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(raw));
}

export function createCooldownQualificationHandler({env,fetchImpl=fetch,nowSeconds=()=>Math.floor(Date.now()/1000)}={}) {
  return async request=>{
    // Explicit no-spend gate. Account Free Plan and runtime eligibility must be
    // verified at commissioning; this flag is not an API billing proof.
    if(env?.AI_CODER_QUALIFICATION_ENABLED!=='true' ||
       env?.AI_CODER_QUALIFICATION_FREE_VERIFIED!=='true' ||
       !env?.AI_CODER_QUALIFICATION_D1 ||
       typeof env?.AI_CODER_QUALIFICATION_ORIGIN!=='string') return blocked(503,'disabled');
    const url=new URL(request.url);
    const phase=({'/v1/qualify/write':'write','/v1/qualify/read':'read','/v1/qualify/expiry':'expiry'})[url.pathname];
    if(url.protocol!=='https:' || url.origin!==env.AI_CODER_QUALIFICATION_ORIGIN || url.search ||
       !phase || request.method!=='POST' || request.body!==null || request.headers.get('Content-Length')>0)
      return blocked(404,'route_not_allowed');
    const auth=request.headers.get('Authorization');
    if(typeof auth!=='string' || auth.length>20007 || !/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(auth))
      return blocked(401,'identity_required');
    try {
      const now=nowSeconds();
      const identity=await verifyGithubCooldownIdentity({token:auth.slice(7),nowSeconds:now,
        config:{callerName:env.AI_CODER_QUALIFICATION_CALLER_NAME,callerSha:env.AI_CODER_QUALIFICATION_CALLER_SHA,
          calledName:env.AI_CODER_QUALIFICATION_CALLED_NAME,calledSha:env.AI_CODER_QUALIFICATION_CALLED_SHA},
        jwks:await fetchJwks(fetchImpl)});
      if(!identity.ok)return blocked(403,'identity_denied');
      const db=env.AI_CODER_QUALIFICATION_D1;
      const source=typeof db.withSession==='function'?db.withSession('first-primary'):db;
      const claim=await source.prepare(CLAIM).bind(phase,identity.runDigest,now).run();
      // One distinct workflow run per phase. Uncertain claim or interrupted
      // state remains blocked for administrator review, not retried blindly.
      if(claim?.success!==true || claim?.meta?.changes!==1)return blocked(409,'phase_unavailable');
      const op=createD1CooldownOperation({db,allowedProviders:[PROVIDER],nowSeconds:()=>now});
      const data=await op.apply({identity,provider:PROVIDER,status:phase==='write'?'temporary':'ready',
        ...(phase==='write'?{retryAfter:TTL}:{})});
      if(data.replay || data.eligible!==(phase==='expiry')) return blocked(503,'qualification_incomplete');
      const done=await source.prepare(FINISH).bind(phase,identity.runDigest).run();
      if(done?.success!==true || done.meta?.changes!==1)return blocked(503,'qualification_incomplete');
      const written=await source.prepare(WRITE_TIME).bind().first();
      if(!Number.isSafeInteger(written?.created))return blocked(503,'qualification_incomplete');
      return response(200,{ok:true,phase,eligible:data.eligible,expires:written.created+TTL});
    } catch (_) {
      // No raw provider/DB/token errors, no retry/fallback on uncertain state.
      return blocked(503,'qualification_unavailable');
    }
  };
}
export default {fetch(request,env){return createCooldownQualificationHandler({env})(request);}};
