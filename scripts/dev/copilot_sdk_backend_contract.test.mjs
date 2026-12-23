import test from 'node:test';
import assert from 'node:assert/strict';
import { createPinnedCopilotSdkHost } from './copilot_sdk_backend_host.mjs';
import { createCopilotBackendContract } from './copilot_sdk_backend_contract.mjs';

const base = 100000;
const owner = {ownerId:'owner-a',sessionId:'session-a',expiresAt:base+2000,audience:'aivexus-copilot'};
const other = {...owner,ownerId:'owner-b',sessionId:'session-b'};
const validBody = {requestId:'request-1',model:'fixture-model',text:'synthetic hello',maxOutputTokens:900};
const oauthFor = ctx => ({ownerId:ctx.ownerId,sessionId:ctx.sessionId,expiresAt:ctx.expiresAt,
  source:'official-github-user-oauth',accessToken:'gho_synthetic_fixture_only'});
const approved = x => ({...x,approved:true,noOverageVerified:true,expiresAt:base+1500,
  maxOutputTokens:700,maxAiCredits:0.01});
const catalog = [
  {id:'fixture-model',provider:{kind:'copilot'},capabilities:{limits:{max_output_tokens:600}}},
  {id:'fixture-unbounded',provider:{kind:'copilot'}},
  {id:'fixture-byok',provider:{kind:'byok'},capabilities:{limits:{max_output_tokens:500}}},
  {id:'auto',provider:{kind:'copilot'},capabilities:{limits:{max_output_tokens:500}}},
  {id:'fixture-utility',provider:{kind:'copilot'},utility:true,capabilities:{limits:{max_output_tokens:500}}},
  {id:'fixture-duplicate',provider:{kind:'copilot'},capabilities:{limits:{max_output_tokens:500}}},
  {id:'fixture-duplicate',provider:{kind:'copilot'},capabilities:{limits:{max_output_tokens:500}}},
];

function fixture({pin='2.0.16', rows=catalog, reply={type:'assistant.message',data:{content:'synthetic answer'}},
    permission=true, cleanupFails=false, authOk=true, budget=approved, oauth=oauthFor, enabled=true,
    verify, clock=()=>base, deadlineMs=30000, waitForever=false, invalidDirectory=false}={}) {
  const events=[];
  let counter=0;
  let owned=[];
  const sdk={
    RuntimeConnection:{forSpawnedStdio: options => options},
    CopilotClient: class {
      constructor(options) { events.push(['options',options]); }
      async start(){events.push(['start']);}
      async getAuthStatus(){events.push(['auth']);return {isAuthenticated:authOk};}
      async listModels(){events.push(['catalog']);return rows;}
      async createSession(options){
        events.push(['session',options]);
        return {
          sessionId:options.sessionId,
          permissionModeResult:{success:permission,mode:'manual'},
          async sendAndWait(value){events.push(['send',value]);if(waitForever)return new Promise(()=>{});return reply;},
          async abort(){events.push(['abort']);},
          async disconnect(){events.push(['disconnect']);},
        };
      }
      async deleteSession(id){events.push(['delete',id]);}
      async stop(){events.push(['stop']);return [];}
      async forceStop(){events.push(['forceStop']);}
    },
  };
  const host=createPinnedCopilotSdkHost({
    deadlineMs,
    loadSdk:async()=>({name:'@microsoft/copilot-sdk',version:pin,sdk}),
    createIsolatedDirectory:async()=>{
      const id='isolated-'+(++counter);
      const dirs={id,work:'/synthetic/'+id+'/work',state:invalidDirectory?'/synthetic/'+id+'/work':'/synthetic/'+id+'/state'};
      owned.push(dirs);events.push(['allocate',dirs]);return dirs;
    },
    removeIsolatedDirectory:async value=>{
      events.push(['remove',value.id]);owned=owned.filter(x=>x!==value);
      if(cleanupFails) throw new Error('private cleanup details');
    },
  });
  const api=createCopilotBackendContract({
    enabled, now:clock,
    verifyAppSession:verify??(async proof=>proof==='a'?owner:proof==='b'?other:null),
    getAuthorizedOAuth:async ctx=>oauth(ctx),
    authorizeBudget:async request=>{events.push(['budget',request]);return budget(request);},
    sdkHost:host,
  });
  return {api,events,owned:()=>owned};
}
const count=(f,name)=>f.events.filter(x=>x[0]===name).length;
const send=(f,body=validBody,proof='a')=>f.api.completeText({proof,body});

test('disabled default/missing or foreign authentication denies without SDK',async()=>{
  const disabled=createCopilotBackendContract();
  assert.deepEqual(await disabled.completeText({proof:'a',body:validBody}),{status:'disabled'});
  const f=fixture({oauth:ctx=>({...oauthFor(ctx),ownerId:'wrong-owner'})});
  assert.deepEqual(await send(f),{status:'authorization_required'});
  assert.deepEqual(await f.api.listModels({proof:'a'}),{status:'authorization_required'});
  assert.equal(count(f,'start'),0);
  assert.deepEqual(await send(f,validBody,'bad'),{status:'authorization_required'});
});
test('catalog exact owner OAuth, safe unique native models, no session or prompt',async()=>{
  const f=fixture();
  assert.deepEqual(await f.api.listModels({proof:'a'}),
    {status:'catalog',models:[{id:'fixture-model',maxOutputTokens:600}]});
  assert.equal(count(f,'start'),1);assert.equal(count(f,'send'),0);
  assert.deepEqual(f.owned(),[]);
  const opts=f.events.find(x=>x[0]==='options')[1];
  assert.equal(opts.mode,'empty');assert.equal(opts.github.useLoggedInUser,false);
  assert.equal(opts.runtime.env.GITHUB_TOKEN,undefined);
});
test('budget absent/no-overage false or foreign request denies before SDK',async()=>{
  for(const budget of [
    ()=>null,x=>({...approved(x),noOverageVerified:false}),
    x=>({...approved(x),requestId:'other-id'}),
    x=>({...approved(x),model:'other-model'}),
    x=>({...approved(x),requestDigest:'not-bound-to-this-text'}),
  ]){
    const f=fixture({budget});
    assert.deepEqual(await send(f),{status:'budget_denied'});
    assert.equal(count(f,'start'),0);assert.equal(count(f,'send'),0);
  }
});
test('only explicit exact text request schema; rejects tools and auto',async()=>{
  const f=fixture();
  for(const body of [{...validBody,model:'auto'},{...validBody,tools:['shell']},
      {...validBody,maxOutputTokens:0},{...validBody,text:''}]){
    assert.deepEqual(await send(f,body),{status:'invalid_request'});
  }
  assert.equal(count(f,'budget'),0);assert.equal(count(f,'start'),0);
});
test('exact SDK cap=min requested, grant, catalog, one turn and denied tools',async()=>{
  const f=fixture(), answer=await send(f);
  assert.deepEqual(answer,{status:'completed',text:'synthetic answer',requestedOutputCap:600});
  const config=f.events.find(x=>x[0]==='session')[1];
  assert.equal(config.model,'fixture-model');
  assert.equal(config.inference.capabilities.limits.max_output_tokens,600);
  assert.equal(config.execution.maxToolTurns,1);
  assert.equal(config.execution.limits.maxAiCredits,0.01);
  assert.equal(config.execution.autopilot.continuationEnabled,false);
  assert.deepEqual(config.tools.availableTools,[]);
  assert.deepEqual(config.permissions.onRequest({kind:'shell'}),{kind:'reject'});
  assert.deepEqual(config.mcp.servers,{});
  assert.equal(config.state.memory.enabled,false);
  assert.equal(config.git.enableHostGitOperations,false);
  assert.deepEqual(f.events.find(x=>x[0]==='send')[1],{prompt:'synthetic hello',maxToolTurns:1});
  const budgetRequest=f.events.find(x=>x[0]==='budget')[1];
  assert.match(budgetRequest.requestDigest,/^[a-f0-9]{64}$/);
  assert.equal(budgetRequest.inputBytes,Buffer.byteLength(validBody.text));
  assert.equal(budgetRequest.text,undefined);
  assert.equal(count(f,'send'),1);assert.deepEqual(f.owned(),[]);
  assert.equal(count(f,'delete'),1);assert.equal(count(f,'remove'),1);
});
test('replay same owner/session/request returns receipt without second send',async()=>{
  const f=fixture(), original=await send(f);
  assert.deepEqual(await send(f),original);
  assert.equal(count(f,'send'),1);
  assert.deepEqual(await send(f,{...validBody,text:'different'}),{status:'request_conflict'});
  assert.equal(count(f,'send'),1);
  assert.deepEqual(await send(f,validBody,'b'),original);
  assert.equal(count(f,'send'),2);
  const dirs=f.events.filter(x=>x[0]==='allocate').map(x=>x[1]);
  assert.equal(new Set(dirs.map(x=>x.work)).size,2);
  assert.equal(new Set(dirs.map(x=>x.state)).size,2);
});
test('concurrent replay reserves before async budget and blocks other owner turn',async()=>{
  let release, entered;
  const started=new Promise(resolve=>{entered=resolve;});
  const gate=new Promise(resolve=>{release=resolve;});
  const f=fixture({budget:async x=>{entered();await gate;return approved(x);}});
  const pending=send(f);await started;
  assert.deepEqual(await send(f),{status:'in_progress'});
  assert.deepEqual(await send(f,{...validBody,requestId:'request-2'}),{status:'owner_busy'});
  release();assert.equal((await pending).status,'completed');
  assert.equal(count(f,'send'),1);
});
test('session TTL denies replay even for retained request, no token copied',async()=>{
  let time=base;
  const f=fixture({clock:()=>time});
  assert.equal((await send(f)).status,'completed');
  time=owner.expiresAt;
  assert.deepEqual(await send(f),{status:'authorization_required'});
  assert.equal(count(f,'send'),1);
});
test('unknown model, SDK pin, authorization, permission and nontext reply fail closed',async()=>{
  const variants=[
    [{rows:[]},'model_unavailable'],
    [{pin:'2.0.17'},'sdk_pin_mismatch'],
    [{authOk:false},'not_authenticated'],
    [{permission:false},'session_policy_unverified'],
    [{reply:{type:'assistant.message',data:{content:'text',toolRequests:[{}]}}},'invalid_text_reply'],
    [{cleanupFails:true},'cleanup_failed'],
  ];
  for(const [settings,expected] of variants){
    const f=fixture(settings);
    assert.deepEqual(await send(f),{status:expected});
    assert.deepEqual(f.owned(),[]);
    if(!['invalid_text_reply','cleanup_failed'].includes(expected))assert.equal(count(f,'send'),0);
  }
});
test('session owner-bound app proof and expiry remain untrusted',async()=>{
  const f=fixture({verify:async()=>({...owner,audience:'other-service'})});
  assert.deepEqual(await send(f),{status:'authorization_required'});
  assert.equal(count(f,'start'),0);
  const expired=fixture({oauth:ctx=>({...oauthFor(ctx),expiresAt:base})});
  assert.deepEqual(await send(expired),{status:'authorization_required'});
  assert.equal(count(expired,'start'),0);
});

test('timeout aborts owned session and replay never dispatches again',async()=>{
  const f=fixture({deadlineMs:250,waitForever:true});
  assert.deepEqual(await send(f),{status:'timeout'});
  assert.equal(count(f,'send'),1);assert.equal(count(f,'abort'),1);
  assert.equal(count(f,'delete'),1);assert.deepEqual(f.owned(),[]);
  assert.deepEqual(await send(f),{status:'timeout'});
  assert.equal(count(f,'send'),1);
});
test('failed cleanup suppresses text and quarantines owner against new dispatch',async()=>{
  const f=fixture({cleanupFails:true});
  assert.deepEqual(await send(f),{status:'cleanup_failed'});
  assert.deepEqual(await send(f,{...validBody,requestId:'request-2'}),{status:'owner_cleanup_unverified'});
  assert.deepEqual(await send(f),{status:'cleanup_failed'});
  assert.equal(count(f,'send'),1);
});
test('expiry during asynchronous budget preflight prevents SDK use',async()=>{
  let time=base;
  const f=fixture({clock:()=>time,budget:x=>{time=owner.expiresAt;return approved(x);}});
  assert.deepEqual(await send(f),{status:'authorization_required'});
  assert.equal(count(f,'start'),0);
});

test('invalid allocated directory always cleans up; failed cleanup overrides pre-send result',async()=>{
  for(const cleanupFails of [false,true]){
    const f=fixture({invalidDirectory:true,cleanupFails});
    const expected=cleanupFails?'cleanup_failed':'session_isolation_unavailable';
    assert.deepEqual(await send(f),{status:expected});
    assert.equal(count(f,'start'),0);assert.equal(count(f,'send'),0);
    assert.equal(count(f,'remove'),1);
    assert.deepEqual(await send(f,{...validBody,requestId:'request-2'}),
      {status:cleanupFails?'owner_cleanup_unverified':'session_isolation_unavailable'});
    assert.equal(count(f,'send'),0);
  }
});
