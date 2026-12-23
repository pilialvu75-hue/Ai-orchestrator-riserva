import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createGitHubAppOwnerExchange } from './github-owner-oauth.mjs';
import { createOwnerLogin } from './owner-login.mjs';

const EX='https://github.com/login/oauth/access_token',USER='https://api.github.com/user';
const ownerId='12345',clientId='fixture_app',redirectUri='http://127.0.0.1:18551/oauth/callback';
const secret='fixture_secret_only_12345',token='ghu_synthetic_test_token_only';
const request={code:'fixture_code',codeVerifier:'A'.repeat(43),redirectUri};
const auth={access_token:token,token_type:'bearer',scope:'',expires_in:28800,refresh_token:'ghr_never_kept_fixture',refresh_token_expires_in:15897600};
function response(url,json,opts={}){
  const res=new Response(typeof json==='string'?json:JSON.stringify(json),{
    status:opts.status??200,headers:{'content-type':opts.contentType??'application/json',...(opts.headers??{})}});
  Object.defineProperties(res,{url:{value:opts.url??url},redirected:{value:opts.redirected??false}});
  return res;
}
function fixture({tokenResponse=auth,userResponse={id:12345,login:'ignore_fixture'},overrides={},secretValue=secret,fetchImpl}={}){
  const calls=[];let secretCalls=0,now=100000;
  const exchange=createGitHubAppOwnerExchange({enabled:true,ownerId,clientId,redirectUri,
    now:()=>now,getClientSecret:async()=>{secretCalls++;return secretValue;},
    fetchImpl:async(url,init)=>{calls.push({url,init});
      if(fetchImpl)return fetchImpl(url,init);
      return url===EX?response(url,tokenResponse):response(url,userResponse);},...overrides});
  return {exchange,calls,secretCalls:()=>secretCalls,advance:n=>{now+=n;}};
}
test('disabled and malformed exact callback fail before secret or network',async()=>{
  for(const args of [{enabled:false},{ownerId:'non-numeric'},{redirectUri:'http://evil.example/callback'},{deadlineMs:0}]){
    const f=fixture({overrides:args});assert.equal(await f.exchange(request),null);
    assert.equal(f.secretCalls(),0);assert.equal(f.calls.length,0);
  }
  const f=fixture();
  for(const r of [{...request,redirectUri:redirectUri+'/evil'},{...request,codeVerifier:'bad'},{...request,code:'bad!'}])
    assert.equal(await f.exchange(r),null);
  assert.equal(f.secretCalls(),0);assert.equal(f.calls.length,0);
});
test('exact official code exchange and GET user; no refresh/profile/secret returned',async()=>{
  const f=fixture();const result=await f.exchange(request);
  assert.deepEqual(result,{ownerId,source:'official-github-user-oauth',accessToken:token,expiresAt:28900000});
  assert.equal(f.secretCalls(),1);assert.deepEqual(f.calls.map(x=>x.url),[EX,USER]);
  const post=f.calls[0].init;
  assert.equal(post.method,'POST');assert.equal(post.redirect,'error');
  assert.equal(post.credentials,'omit');assert.equal(post.cache,'no-store');
  assert.deepEqual(Object.fromEntries(post.body),{client_id:clientId,client_secret:secret,
    code:request.code,redirect_uri:redirectUri,code_verifier:request.codeVerifier});
  const get=f.calls[1].init;
  assert.equal(get.method,'GET');assert.equal(get.headers.Authorization,'Bearer '+token);
  assert.equal(get.headers['X-GitHub-Api-Version'],'2026-03-10');
  assert.equal(get.body,undefined);assert.equal(get.redirect,'error');
  assert.ok(!JSON.stringify(result).includes('ghr_'));assert.ok(!JSON.stringify(result).includes(secret));
});
test('reject PAT, nonexpiring token, scope, invalid token type and provider errors before GET',async()=>{
  for(const bad of [{...auth,access_token:'ghp_fixture_not_allowed'},{...auth,access_token:'gho_fixture_not_app'},
    {...auth,expires_in:undefined},{...auth,expires_in:28801},{...auth,scope:'repo'},
    {...auth,token_type:'not-bearer'},{...auth,error:'access_denied'}]){
    const f=fixture({tokenResponse:bad});assert.equal(await f.exchange(request),null);
    assert.equal(f.calls.length,1);
  }
});
test('foreign numeric GitHub identity, string or unsafe ID refused',async()=>{
  for(const userResponse of [{id:67890},{id:'12345'},{id:Number.MAX_SAFE_INTEGER+1},{id:12345,error:'invalid'}]){
    const f=fixture({userResponse});assert.equal(await f.exchange(request),null);
    assert.equal(f.calls.length,2);
  }
});
test('redirects, incorrect endpoint, non-JSON, oversize and malformed body fail closed',async()=>{
  for(const make of [
    url=>response(url,auth,{redirected:true}),
    url=>response(url,auth,{url:'https://example.com/'}),
    url=>response(url,auth,{contentType:'text/html'}),
    url=>response(url,auth,{headers:{'content-length':'650000'}}),
    url=>response(url,JSON.stringify({...auth,extra:'a'.repeat(66000)})),
    url=>response(url,'not json'),
    url=>response(url,auth,{status:401}),
  ]){
    const f=fixture({fetchImpl:make});assert.equal(await f.exchange(request),null);
    assert.equal(f.calls.length,1);
  }
});
test('ambiguous exchange timeout does not retry or issue identity lookup',async()=>{
  const f=fixture({overrides:{deadlineMs:15},fetchImpl:async()=>new Promise(()=>{})});
  assert.equal(await f.exchange(request),null);
  assert.equal(f.calls[0].init.signal.aborted,true);
  assert.equal(await f.exchange(request),null);
  assert.equal(f.calls.length,1);
  assert.equal(f.secretCalls(),1);
});
test('late client secret after timeout never triggers network',async()=>{
  let finish;
  const f=fixture({overrides:{deadlineMs:15,getClientSecret:()=>new Promise(resolve=>{finish=resolve;})}});
  assert.equal(await f.exchange(request),null);finish(secret);
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(f.calls.length,0);
});
test('concurrent duplicate consumes before await; mutable request edits cannot change exchange',async()=>{
  let release;
  const f=fixture({overrides:{getClientSecret:()=>new Promise(resolve=>{release=resolve;})}});
  const r={...request};const a=f.exchange(r);
  assert.equal(await f.exchange(r),null);
  r.code='changed';r.codeVerifier='B'.repeat(43);release(secret);
  assert.equal((await a).ownerId,ownerId);
  assert.equal(f.calls[0].init.body.get('code'),request.code);
  assert.equal(f.calls[0].init.body.get('code_verifier'),request.codeVerifier);
});
test('owner login requests expiring GitHub App scope and emits only app proof',async()=>{
  const f=fixture();
  const login=createOwnerLogin({enabled:true,ownerId,clientId,redirectUri,requestExpiringGitHubApp:true,
    exchangeAndVerifyUser:f.exchange,now:()=>100000});
  const u=new URL(login.begin().url);
  assert.equal(u.searchParams.get('scope'),'offline_access');
  assert.equal(u.searchParams.get('allow_signup'),'false');
  assert.equal(u.searchParams.get('code_challenge_method'),'S256');
  const result=await login.callback({state:u.searchParams.get('state'),code:'login_fixture'});
  assert.deepEqual(result,{status:'owner_authenticated'});
  const verifier=f.calls[0].init.body.get('code_verifier');
  assert.equal(createHash('sha256').update(verifier).digest('base64url'),u.searchParams.get('code_challenge'));
  const paired=login.issueAndroidSession();
  assert.equal(paired.status,'paired');assert.equal(paired.expiresAt,100000+15*60*1000);
  assert.deepEqual(Object.keys(paired).sort(),['expiresAt','proof','status']);
  assert.ok(!JSON.stringify(paired).includes(token));
  const ctx=await login.verifyAppSession(paired.proof);
  assert.equal((await login.getAuthorizedOAuth(ctx)).accessToken,token);
});
test('missing client secret and wrong token type in explicit owner login deny',async()=>{
  const f=fixture({secretValue:null});assert.equal(await f.exchange(request),null);assert.equal(f.calls.length,0);
  const login=createOwnerLogin({enabled:true,ownerId,clientId,redirectUri,requestExpiringGitHubApp:true,
    exchangeAndVerifyUser:async()=>({ownerId,source:'official-github-user-oauth',accessToken:'gho_fixture_token_only',expiresAt:999999}),
    now:()=>100000});
  const u=new URL(login.begin().url);
  assert.deepEqual(await login.callback({state:u.searchParams.get('state'),code:'fixture'}),{status:'authorization_required'});
  assert.equal(login.issueAndroidSession().status,'authorization_required');
});
