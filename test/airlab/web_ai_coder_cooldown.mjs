import test from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {readFileSync} from 'node:fs';
import {verifyGithubCooldownIdentity,ISSUER,AUDIENCE} from '../../scripts/web/github_actions_oidc_cooldown.mjs';
import {createD1CooldownOperation,CooldownRejected} from '../../scripts/web/d1_provider_cooldown_store.mjs';

const now=1798000000, repo='pilialvu75-hue/AIVEXUS-AI-Coder-Pilot';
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
  job_workflow_sha:config.calledSha,iat:now-10,nbf:now-10,exp:now+300};
const b64=x=>Buffer.from(JSON.stringify(x)).toString('base64url');
async function sign(changes={}, header={}) {
  const part=b64({alg:'RS256',typ:'JWT',kid:jwk.kid,...header})+'.'+b64({...base,...changes});
  const sig=await crypto.subtle.sign('RSASSA-PKCS1-v1_5',keys.privateKey,new TextEncoder().encode(part));
  return part+'.'+Buffer.from(sig).toString('base64url');
}
const verify=(token,options={})=>verifyGithubCooldownIdentity({token,config,jwks:{keys:[jwk]},nowSeconds:now,...options});
test('exact signed identity and no raw claim return',async()=>{
  const result=await verify(await sign());
  assert.deepEqual(Object.keys(result),['ok','receiptDigest','runDigest','tokenExpires']);
  assert.equal(result.ok,true); assert.match(result.receiptDigest,/^[a-f0-9]{64}$/);
  assert.equal(result.tokenExpires,now+300);
  const another=await verify(await sign({jti:'another-jti'}));
  assert.notEqual(another.receiptDigest,result.receiptDigest);
  assert.equal(another.runDigest,result.runDigest);
  assert.notEqual((await verify(await sign({run_id:'124'}))).runDigest,result.runDigest);
});
test('deny every route identity mutation, stale or oversized claims',async()=>{
  for(const [key,value] of Object.entries({iss:'https://example.test',aud:'other',sub:'other',
    repository:'fork/else',repository_id:'1',repository_owner_id:'1',actor_id:'1',repository_visibility:'private',
    event_name:'pull_request',ref:'refs/heads/evil',ref_type:'tag',runner_environment:'self-hosted',
    run_attempt:'2',run_id:'junk',jti:'secret raw data',workflow_ref:'other',workflow_sha:'c'.repeat(40),
    sha:'c'.repeat(40),job_workflow_ref:'other',job_workflow_sha:'c'.repeat(40),
    exp:now,iat:now+10,nbf:now+10})) {
    assert.deepEqual(await verify(await sign({[key]:value})),{ok:false},key);
  }
  assert.deepEqual(await verify(await sign({exp:now+1000})),{ok:false});
  assert.deepEqual(await verify(await sign({}, {jku:'https://evil.test'})),{ok:false});
  assert.deepEqual(await verify(await sign({}, {alg:'none'})),{ok:false});
  assert.deepEqual(await verify(await sign(),{jwks:{keys:[jwk,jwk]}}),{ok:false});
  const token=await sign();
  const part=token.split('.'); part[1]=b64({...base,jti:'tampered'});
  assert.deepEqual(await verify(part.join('.')),{ok:false});
  assert.deepEqual(await verify('malformed'),{ok:false});
});
function fixture(t, initialize=true) {
  const sqlite=new DatabaseSync(':memory:');
  sqlite.exec(readFileSync(new URL('./fixtures/ai_coder_provider_cooldown.sql',import.meta.url),'utf8'));
  if(initialize)sqlite.prepare('INSERT INTO ai_coder_cooldown_clock VALUES (1,?)').run(now);
  t.after(()=>sqlite.close());
  let stamp=now, writes=0, batches=0;
  const db={
    prepare(sql) {
      return {bind(...args){ return {sql,args}; }};
    },
    async batch(parts){
      batches++;
      sqlite.exec('BEGIN IMMEDIATE');
      try {
        const results=parts.map(({sql,args})=>{
          const statement=sqlite.prepare(sql),values=Object.fromEntries(args.map((a,i)=>['?'+(i+1),a]));
          const params=args.length?[values]:[];
          if(sql.startsWith('SELECT'))return {success:true,results:statement.all(...params)};
          const changes=Number(statement.run(...params).changes); writes+=changes;
          return {success:true,meta:{changes}};
        });
        sqlite.exec('COMMIT'); return results;
      } catch(e){sqlite.exec('ROLLBACK');throw e;}
    }
  };
  return {sqlite,db,setNow:x=>stamp=x,get batches(){return batches;},get writes(){return writes;},
    op:()=>createD1CooldownOperation({db,allowedProviders:['gemini','groq-gpt-oss-120b'],nowSeconds:()=>stamp})};
}
const identity=async jti=>verify(await sign({jti}));
test('one-use receipt, longest TTL and READY cannot clear',async t=>{
  const f=fixture(t), first=await identity('first'), next=await identity('next');
  assert.deepEqual(await f.op().apply({identity:first,provider:'gemini',status:'rate_limited',retryAfter:600}),{eligible:false,replay:false});
  f.setNow(now+10);
  assert.deepEqual(await f.op().apply({identity:first,provider:'gemini',status:'rate_limited',retryAfter:600}),{eligible:false,replay:true});
  await assert.rejects(f.op().apply({identity:first,provider:'gemini',status:'temporary'}),CooldownRejected);
  await f.op().apply({identity:next,provider:'gemini',status:'ready'});
  const row=f.sqlite.prepare('SELECT expires FROM ai_coder_provider_cooldowns').get();
  assert.equal(row.expires,now+600);
  f.setNow(now+299);
  assert.equal((await f.op().apply({identity:await identity('third'),provider:'groq-gpt-oss-120b',status:'ready'})).eligible,true);
  f.setNow(now+600);
  const fresh=await verify(await sign({jti:'fresh',iat:now+590,nbf:now+590,exp:now+900}),
    {nowSeconds:now+600});
  assert.deepEqual(await f.op().apply({identity:fresh,provider:'gemini',status:'ready'}),{eligible:true,replay:false});
});
test('refusal stops entire operation; bad/missing/rollback state fails closed',async t=>{
  const f=fixture(t), one=await identity('one'), op=f.op();
  await assert.rejects(op.apply({identity:one,provider:'gemini',status:'refused'}),CooldownRejected);
  await assert.rejects(op.apply({identity:one,provider:'groq-gpt-oss-120b',status:'ready'}),CooldownRejected);
  assert.equal(f.batches,0);
  await assert.rejects(f.op().apply({identity:one,provider:'copilot',status:'ready'}),CooldownRejected);
  await assert.rejects(f.op().apply({identity:{ok:false},provider:'gemini',status:'ready'}),CooldownRejected);
  assert.equal(f.batches,0);
  await f.op().apply({identity:one,provider:'gemini',status:'temporary'});
  f.setNow(now-1);
  await assert.rejects(f.op().apply({identity:await identity('two'),provider:'gemini',status:'ready'}),CooldownRejected);
  assert.equal(f.sqlite.prepare('SELECT expires FROM ai_coder_provider_cooldowns').get().expires,now+60);
  const empty=fixture(t,false);
  await assert.rejects(empty.op().apply({identity:one,provider:'gemini',status:'ready'}),CooldownRejected);
  assert.equal(empty.sqlite.prepare('SELECT count(*) n FROM ai_coder_cooldown_receipts').get().n,0);
});
