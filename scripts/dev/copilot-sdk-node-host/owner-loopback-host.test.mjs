import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createOwnerLogin } from './owner-login.mjs';
import { createOwnerLoopbackHandler,prepareOwnerLoopbackHost } from './owner-loopback-host.mjs';
import { createCopilotBackendContract } from '../copilot_sdk_backend_contract.mjs';

const ownerId='12345';
const port=18551;
const redirectUri='http://127.0.0.1:'+port+'/oauth/callback';
function fixture({wrongOwner=false,delay=false}={}){
  let time=100000, count=0, finish;
  const calls=[];
  const login=createOwnerLogin({enabled:true,ownerId,clientId:'fixture_app',redirectUri,
    now:()=>time,async exchangeAndVerifyUser(input){
      count++;calls.push(input);
      if(delay)await new Promise(resolve=>{finish=resolve;});
      return {ownerId:wrongOwner?'67890':ownerId,source:'official-github-user-oauth',
        accessToken:'gho_synthetic_fixture_only',expiresAt:time+900000};
    }});
  return {login,calls,count:()=>count,advance:n=>{time+=n;},now:()=>time,finish:()=>finish()};
}
const begin=f=>new URL(f.login.begin().url);
async function pair(f){
  const u=begin(f);
  assert.deepEqual(await f.login.callback({state:u.searchParams.get('state'),code:'synthetic_code'}),{status:'owner_authenticated'});
  return f.login.issueAndroidSession();
}
test('disabled by default; wrong state, expired state, callback replay do not exchange',async()=>{
  assert.equal(createOwnerLogin().begin().status,'disabled');
  const f=fixture(),u=begin(f);
  assert.equal((await f.login.callback({state:'invalid',code:'fixture'})).status,'authorization_required');
  assert.equal(f.count(),0);
  f.advance(300001);
  assert.equal((await f.login.callback({state:u.searchParams.get('state'),code:'fixture'})).status,'authorization_required');
  assert.equal(f.count(),0);
  const p=await pair(f);
  assert.equal(p.status,'paired');
  assert.equal((await f.login.callback({state:u.searchParams.get('state'),code:'fixture'})).status,'authorization_required');
  assert.equal(f.count(),1);
});
test('official authorization URL PKCE and owner-bound exchange; phone gets app proof only',async()=>{
  const f=fixture(),u=begin(f);
  assert.equal(u.origin,'https://github.com');
  assert.equal(u.pathname,'/login/oauth/authorize');
  assert.equal(u.searchParams.get('redirect_uri'),redirectUri);
  assert.equal(u.searchParams.get('code_challenge_method'),'S256');
  const state=u.searchParams.get('state');
  assert.match(state,/^[A-Za-z0-9_-]{43}$/);
  assert.deepEqual(await f.login.callback({state,code:'synthetic'}),{status:'owner_authenticated'});
  assert.equal(f.calls[0].redirectUri,redirectUri);
  assert.equal(createHash('sha256').update(f.calls[0].codeVerifier).digest('base64url'),u.searchParams.get('code_challenge'));
  const paired=f.login.issueAndroidSession();
  assert.deepEqual(Object.keys(paired).sort(),['expiresAt','proof','status']);
  assert.ok(!JSON.stringify(paired).includes('gho_'));
  const ctx=await f.login.verifyAppSession(paired.proof);
  assert.equal(ctx.ownerId,ownerId);
  assert.equal((await f.login.getAuthorizedOAuth(ctx)).accessToken,'gho_synthetic_fixture_only');
  assert.equal(await f.login.getAuthorizedOAuth({...ctx,ownerId:'other'}),null);
  const next=f.login.issueAndroidSession();
  assert.equal(await f.login.verifyAppSession(paired.proof),null);
  assert.notEqual(next.proof,paired.proof);
  f.advance(900001);
  assert.equal(await f.login.verifyAppSession(next.proof),null);
});
test('wrong authenticated GitHub owner and revoke during exchange fail closed',async()=>{
  const wrong=fixture({wrongOwner:true}),u=begin(wrong);
  assert.equal((await wrong.login.callback({state:u.searchParams.get('state'),code:'fixture'})).status,'authorization_required');
  assert.equal(wrong.login.issueAndroidSession().status,'authorization_required');
  const f=fixture({delay:true}),v=begin(f);
  const pending=f.login.callback({state:v.searchParams.get('state'),code:'fixture'});
  f.login.revoke();f.finish();
  assert.equal((await pending).status,'authorization_required');
  assert.equal(f.login.issueAndroidSession().status,'authorization_required');
});
test('loopback handler refuses remote, hostile Browser, forwarding, wrong host and missing bearer',async()=>{
  const f=fixture(), p=await pair(f);
  let calls=0;
  const handler=createOwnerLoopbackHandler({enabled:true,port,login:f.login,
    contract:{listModels:async()=>{calls++;return {status:'catalog',models:[]};}}});
  const base={remoteAddress:'127.0.0.1',headers:{host:'127.0.0.1:'+port,
    'content-type':'application/json',authorization:'Bearer '+p.proof},method:'POST',path:'/v1/models',body:'{}'};
  for(const request of [{...base,remoteAddress:'192.0.2.1'},
    {...base,headers:{...base.headers,host:'attacker.example'}},
    {...base,headers:{...base.headers,'x-forwarded-host':'127.0.0.1'}},
    {...base,headers:{...base.headers,origin:'https://example.com'}},
    {...base,headers:{...base.headers,authorization:undefined}},
    {...base,path:'/v1/models?proof='+p.proof}]){
    assert.equal((await handler(request)).status,403);
  }
  assert.equal(calls,0);
  assert.equal((await handler({...base,body:'{"extra":true}'})).status,400);
  assert.equal((await handler(base)).status,200);
  assert.equal(calls,1);
});
test('same handler uses contract owner auth/catalog/budget; no unapproved completion',async()=>{
  const f=fixture();
  let catalogCalls=0,sendCalls=0;
  const contract=createCopilotBackendContract({enabled:true,now:f.now,
    verifyAppSession:f.login.verifyAppSession,getAuthorizedOAuth:f.login.getAuthorizedOAuth,
    authorizeBudget:async()=>null,
    sdkHost:{async listModels(){catalogCalls++;return {status:'catalog',models:[{id:'fixture-model',maxOutputTokens:500}]}},
      async completeText(){sendCalls++;throw new Error('must not send');}}});
  const handler=createOwnerLoopbackHandler({enabled:true,port,login:f.login,contract});
  const base={remoteAddress:'127.0.0.1',headers:{host:'127.0.0.1:'+port},method:'GET'};
  const u=begin(f);
  const callback='/oauth/callback?state='+u.searchParams.get('state')+'&code=fixture';
  assert.equal((await handler({...base,path:callback+'&state=duplicate'})).status,403);
  assert.deepEqual(await handler({...base,path:callback}),{status:200,body:{status:'owner_authenticated'}});
  const p=f.login.issueAndroidSession();
  const native={...base,method:'POST',headers:{...base.headers,'content-type':'application/json',authorization:'Bearer '+p.proof}};
  assert.deepEqual(await handler({...native,path:'/v1/models',body:'{}'}),{
    status:200,body:{status:'catalog',models:[{id:'fixture-model',maxOutputTokens:500}]}});
  const body=JSON.stringify({requestId:'fixture-1',model:'fixture-model',text:'hello',maxOutputTokens:800});
  assert.deepEqual(await handler({...native,path:'/v1/chat',body}),{status:402,body:{status:'budget_denied'}});
  assert.equal(catalogCalls,1);assert.equal(sendCalls,0);
  f.login.revoke();
  assert.equal((await handler({...native,path:'/v1/models',body:'{}'})).status,403);
});
test('host composition refuses without real prerequisite attestation; do not bind',async()=>{
  await assert.rejects(prepareOwnerLoopbackHost(),/disabled/);
  await assert.rejects(prepareOwnerLoopbackHost({enabled:true,port,ownerId,
    exchangeAndVerifyUser:()=>{},authorizeBudget:()=>{},attestOwnerHost:async()=>({ownerId,noOverageVerified:false})}),/unverified/);
});

test('generic prerequisite booleans alone cannot compose host without exact commissioned journal',async()=>{
  const ready={ownerId,isolatedProcessVerified:true,durableReplayVerified:true,noOverageVerified:true};
  const base={enabled:true,port,ownerId,clientId:'fixture_app',
    exchangeAndVerifyUser:()=>{},authorizeBudget:()=>{},isolationRoot:'/synthetic-owner-journal'};
  await assert.rejects(prepareOwnerLoopbackHost({...base,attestOwnerHost:async()=>ready}),/durable journal attestation/);
  await assert.rejects(prepareOwnerLoopbackHost({...base,requestJournalId:'ab'.repeat(32),
    attestOwnerHost:async()=>({...ready,requestJournalId:'cd'.repeat(32),journalRoot:base.isolationRoot})}),
    /durable journal attestation/);
});
