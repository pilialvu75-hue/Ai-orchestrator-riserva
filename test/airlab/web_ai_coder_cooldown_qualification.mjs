import test from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {readFileSync} from 'node:fs';
import {createCooldownQualificationHandler} from '../../scripts/web/ai_coder_cooldown_qualification_worker.mjs';
import {ISSUER,AUDIENCE} from '../../scripts/web/github_actions_oidc_cooldown.mjs';
const T=1798000000, origin='https://qualification.example.test', repo='pilialvu75-hue/AIVEXUS-AI-Coder-Pilot';
const config={callerName:'cooldown-pilot.yml',calledName:'shared-cooldown.yml',
  callerSha:'a'.repeat(40),calledSha:'b'.repeat(40)};
const keys=await crypto.subtle.generateKey({name:'RSASSA-PKCS1-v1_5',modulusLength:2048,
  publicExponent:new Uint8Array([1,0,1]),hash:'SHA-256'},true,['sign','verify']);
const jwk={...await crypto.subtle.exportKey('jwk',keys.publicKey),kid:'synthetic',alg:'RS256',use:'sig'};
const base={iss:ISSUER,aud:AUDIENCE,sub:'repo:pilialvu75-hue@277179741/AIVEXUS-AI-Coder-Pilot@1508533537:ref:refs/heads/main',
  repository:repo,repository_id:'1508533537',repository_owner_id:'277179741',actor_id:'277179741',
  repository_visibility:'public',event_name:'workflow_dispatch',ref:'refs/heads/main',ref_type:'branch',
  runner_environment:'github-hosted',run_attempt:'1',run_id:'123',jti:'sample-jti',
  workflow_ref:repo+'/.github/workflows/'+config.callerName+'@refs/heads/main',workflow_sha:config.callerSha,
  sha:config.callerSha,job_workflow_ref:repo+'/.github/workflows/'+config.calledName+'@'+config.calledSha,
  job_workflow_sha:config.calledSha};
const b64=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
async function token(run,jti,now,changes={}) {
  const part=b64({alg:'RS256',typ:'JWT',kid:jwk.kid})+'.'+b64({...base,run_id:run,jti,
    iat:now-10,nbf:now-10,exp:now+300,...changes});
  const sig=await crypto.subtle.sign('RSASSA-PKCS1-v1_5',keys.privateKey,new TextEncoder().encode(part));
  return part+'.'+Buffer.from(sig).toString('base64url');
}
function fixture(t) {
  const sqlite=new DatabaseSync(':memory:');
  for(const name of ['ai_coder_provider_cooldown.sql','ai_coder_cooldown_qualification.sql'])
    sqlite.exec(readFileSync(new URL('./fixtures/'+name,import.meta.url),'utf8'));
  sqlite.prepare('INSERT INTO ai_coder_cooldown_clock VALUES (1,?)').run(T);
  t.after(()=>sqlite.close());
  let stamp=T, dbCalls=0, jwksCalls=0, failBatch=false;
  const db={
    prepare(sql) {
      return {bind(...args){
        const stmt=sqlite.prepare(sql), vals=Object.fromEntries(args.map((a,i)=>['?'+(i+1),a]));
        const params=args.length?[vals]:[];
        return {sql,args, async run(){dbCalls++;return {success:true,meta:{changes:Number(stmt.run(...params).changes)}};},
          async first(){dbCalls++;return stmt.get(...params)??null;}};
      }};
    },
    async batch(parts){
      dbCalls++;
      if(failBatch)throw Error('private raw failure');
      sqlite.exec('BEGIN IMMEDIATE');
      try {
        const results=parts.map(({sql,args})=>{
          const st=sqlite.prepare(sql),vals=Object.fromEntries(args.map((a,i)=>['?'+(i+1),a]));
          const p=args.length?[vals]:[];
          return sql.startsWith('SELECT')?{success:true,results:st.all(...p)}:
            {success:true,meta:{changes:Number(st.run(...p).changes)}};
        });
        sqlite.exec('COMMIT');return results;
      }catch(e){sqlite.exec('ROLLBACK');throw e;}
    }
  };
  const env={AI_CODER_QUALIFICATION_ENABLED:'true',AI_CODER_QUALIFICATION_FREE_VERIFIED:'true',
    AI_CODER_QUALIFICATION_ORIGIN:origin,AI_CODER_QUALIFICATION_D1:db,
    AI_CODER_QUALIFICATION_CALLER_NAME:config.callerName,AI_CODER_QUALIFICATION_CALLER_SHA:config.callerSha,
    AI_CODER_QUALIFICATION_CALLED_NAME:config.calledName,AI_CODER_QUALIFICATION_CALLED_SHA:config.calledSha};
  const fetchImpl=async(url,opts)=>{
    jwksCalls++;
    assert.equal(url,'https://token.actions.githubusercontent.com/.well-known/jwks');
    assert.equal(opts.credentials,'omit');assert.equal(opts.redirect,'manual');
    assert.equal(opts.headers.Authorization,undefined);
    return Response.json({keys:[jwk]});
  };
  const handler=()=>createCooldownQualificationHandler({env,fetchImpl,nowSeconds:()=>stamp});
  const call=(phase,auth,options={})=>handler()(new Request(origin+'/v1/qualify/'+phase,
    {method:'POST',headers:auth?{Authorization:'Bearer '+auth}:{},...options}));
  return {env,sqlite,call,setNow:n=>stamp=n,fail:()=>failBatch=true,get dbCalls(){return dbCalls;},get jwksCalls(){return jwksCalls;}};
}
test('distinct signed runs prove durable write, read and real expiry; no same-run replay',async t=>{
  const f=fixture(t);
  const a=await f.call('write',await token('123','one',T));
  assert.equal(a.status,200);assert.deepEqual(await a.json(),{ok:true,phase:'write',eligible:false,expires:T+600});
  f.setNow(T+10);
  assert.equal((await f.call('read',await token('123','other',T+10))).status,409);
  assert.equal((await f.call('write',await token('124','third',T+10))).status,409);
  const b=await f.call('read',await token('125','fourth',T+10));
  assert.equal(b.status,200);assert.deepEqual(await b.json(),{ok:true,phase:'read',eligible:false,expires:T+600});
  assert.equal((await f.call('expiry',await token('126','early',T+10))).status,409);
  f.setNow(T+600);
  const c=await f.call('expiry',await token('127','expiry',T+600));
  assert.equal(c.status,200);assert.deepEqual(await c.json(),{ok:true,phase:'expiry',eligible:true,expires:T+600});
  assert.equal(f.sqlite.prepare("SELECT count(*) n FROM ai_coder_cooldown_qualification WHERE status='completed'").get().n,3);
  assert.equal(f.sqlite.prepare('SELECT count(*) n FROM ai_coder_provider_cooldowns').get().n,0);
});
test('disabled, absent/forged/wrong-repository token and arbitrary route/body deny before DB',async t=>{
  const f=fixture(t);f.env.AI_CODER_QUALIFICATION_FREE_VERIFIED='false';
  assert.equal((await f.call('write',await token('123','one',T))).status,503);
  assert.equal(f.jwksCalls,0);f.env.AI_CODER_QUALIFICATION_FREE_VERIFIED='true';
  assert.equal((await f.call('write')).status,401);
  assert.equal((await f.call('write',await token('123','one',T,{repository_id:'1'}))).status,403);
  assert.equal((await f.call('unknown',await token('123','one',T))).status,404);
  assert.equal((await f.call('write',await token('123','one',T),{body:'arbitrary'})).status,404);
  assert.equal(f.dbCalls,0);
});
test('uncertain write remains blocked rather than replayed',async t=>{
  const f=fixture(t);f.fail();
  const a=await f.call('write',await token('123','one',T));assert.equal(a.status,503);
  assert.doesNotMatch(await a.text(),/private raw failure/);
  assert.equal((await f.call('write',await token('124','two',T))).status,409);
  assert.equal((await f.call('read',await token('125','three',T))).status,409);
  assert.equal(f.sqlite.prepare('SELECT status FROM ai_coder_cooldown_qualification').get().status,'started');
});
