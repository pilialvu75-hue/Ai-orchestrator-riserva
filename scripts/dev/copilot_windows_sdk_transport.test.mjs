import test from 'node:test';
import assert from 'node:assert/strict';
import { completeOfficialWindowsCopilot } from './copilot_windows_sdk_transport.mjs';

const exactModel = 'copilot-real-id';
const accountModel = {id:exactModel, provider:{kind:'copilot', id:'copilot'}};
function fixture({
  catalog=[accountModel], auth=true,
  permissionMode={success:true,mode:'manual'},
  response={type:'assistant.message', data:{content:'synthetic reply'}},
  sendError, hangs=false, stopErrors=[],
}={}) {
  const calls = [];
  let sessionOptions;
  class Client {
    constructor(opts) { calls.push(['client',opts]); }
    async start() { calls.push(['start']); }
    async getAuthStatus() { calls.push(['auth']); return {isAuthenticated:auth}; }
    async listModels() { calls.push(['catalog']); return catalog; }
    async createSession(opts) {
      sessionOptions = opts;
      calls.push(['create',opts]);
      return {
        sessionId:opts.sessionId,
        permissionModeResult:permissionMode,
        async sendAndWait(input, timeout) {
          calls.push(['send',input,timeout]);
          if (hangs) return new Promise(() => {});
          if (sendError) throw sendError;
          return response;
        },
        async abort() { calls.push(['abort']); },
        async disconnect() { calls.push(['disconnect']); },
      };
    }
    async deleteSession(id) { calls.push(['delete',id]); }
    async stop() { calls.push(['stop']); return stopErrors; }
    async forceStop() { calls.push(['forceStop']); }
  }
  return {
    calls,
    session:() => sessionOptions,
    args:{
      platform:'win32',windowsSignin:true,allowInference:true,
      model:exactModel,text:'synthetic question',timeoutMs:1000,
      getAuthorizedGitHubOAuth:async () => {calls.push(['signin']); return {source:'official-github-user-oauth',accessToken:'gho_synthetic_fixture_only'};},
      env:{USERPROFILE:'C:/MockProfile',PATH:'C:/MockPath',HTTP_PROXY:'discard me'},
      loadSdk:async () => {
        calls.push(['load']);
        return {CopilotClient:Client,RuntimeConnection:{
          forSpawnedStdio:opts => {calls.push(['stdio',opts]); return {kind:'stdio'};},
        }};
      },
      makeDirectory:async () => {calls.push(['directory']); return {root:'C:/MockTemp',work:'C:/MockTemp/work',base:'C:/MockTemp/state'};},
      removeDirectory:async path => {calls.push(['remove',path]);},
    },
  };
}
const labels = calls => calls.map(c=>c[0]);
test('explicit Windows sign-in AND inference consent required before SDK', async () => {
  const f=fixture();
  for (const change of [{allowInference:false},{windowsSignin:false}]) {
    assert.equal((await completeOfficialWindowsCopilot({...f.args,...change})).status,
      'explicit_opt_in_required');
  }
  assert.equal((await completeOfficialWindowsCopilot({...f.args,platform:'android'})).status,'windows_only');
  assert.deepEqual(f.calls,[]);
});
test('reject aliases, malformed model/text and invalid deadline before SDK', async () => {
  const f=fixture();
  for (const model of ['auto','Fusion',' model','model plus','']) {
    assert.equal((await completeOfficialWindowsCopilot({...f.args,model})).status,'exact_model_required');
  }
  assert.equal((await completeOfficialWindowsCopilot({...f.args,text:'  '})).status,'text_required');
  assert.equal((await completeOfficialWindowsCopilot({...f.args,timeoutMs:60001})).status,'invalid_deadline');
  assert.deepEqual(f.calls,[]);
});
test('ambient credential/CLI overrides fail closed before SDK', async () => {
  const f=fixture();
  for (const key of ['GITHUB_TOKEN','GH_TOKEN','COPILOT_GITHUB_TOKEN','COPILOT_CLI_PATH','COPILOT_HOME']) {
    const r=await completeOfficialWindowsCopilot({...f.args,env:{...f.args.env,[key]:'synthetic'}});
    assert.equal(r.status,'clean_host_required');
  }
  assert.deepEqual(f.calls,[]);
});
test('missing OAuth callback or non-user OAuth result does not load or start SDK', async () => {
  const f=fixture();
  assert.equal((await completeOfficialWindowsCopilot({...f.args,getAuthorizedGitHubOAuth:undefined})).status,
    'official_signin_required');
  for (const credential of [undefined,{source:'official-github-user-oauth',accessToken:'github_pat_fake_not_allowed'},
    {source:'unknown',accessToken:'gho_synthetic_fixture_only'}]) {
    assert.equal((await completeOfficialWindowsCopilot({...f.args,
      getAuthorizedGitHubOAuth:async () => credential})).status,'official_signin_required');
  }
  assert.deepEqual(f.calls,[]);
});
test('OAuth deadline and missing installed pinned SDK do not start a runtime', async () => {
  const f=fixture();
  const timeout=await completeOfficialWindowsCopilot({...f.args,timeoutMs:20,
    getAuthorizedGitHubOAuth:()=>new Promise(()=>{})});
  assert.equal(timeout.status,'timeout');
  assert.deepEqual(f.calls,[]);
  const unavailable=await completeOfficialWindowsCopilot({...f.args,
    loadSdk:async ()=>{throw Error('private package path');}});
  assert.deepEqual(unavailable,{status:'sdk_failed'});
  assert.deepEqual(labels(f.calls),['signin']);
});
test('auth failure does not enumerate models or make a session', async () => {
  const f=fixture({auth:false});
  assert.equal((await completeOfficialWindowsCopilot(f.args)).status,'not_authenticated');
  assert.deepEqual(labels(f.calls),['signin','load','directory','stdio','client','start','auth','stop','remove']);
});
test('exact ID only: missing, ambiguous and case-insensitive matches are rejected', async () => {
  for (const catalog of [[],[accountModel,accountModel],[{...accountModel,id:exactModel.toUpperCase()}]]) {
    const f=fixture({catalog});
    assert.equal((await completeOfficialWindowsCopilot(f.args)).status,'model_unavailable');
    assert.ok(!labels(f.calls).includes('create'));
  }
});
test('reject utility and non-official or unattributed provider without fallback', async () => {
  for (const row of [{id:exactModel},{...accountModel,utility:true},
    {...accountModel,provider:{kind:'loki',id:'alternate'}}]) {
    const f=fixture({catalog:[row]});
    assert.equal((await completeOfficialWindowsCopilot(f.args)).status,'model_provider_unverified');
    assert.ok(!labels(f.calls).includes('create'));
  }
});
test('actual SDK contract: isolated stdio, explicit model, no tools, manual rejection, one text-only turn', async () => {
  const f=fixture();
  const r=await completeOfficialWindowsCopilot(f.args);
  assert.deepEqual(r,{status:'completed',text:'synthetic reply'});
  const o=f.session();
  assert.equal(o.model,exactModel);
  assert.deepEqual(o.tools,{availableTools:[],definitions:[],manageScheduleEnabled:false});
  assert.equal(o.permissions.mode,'manual');
  assert.deepEqual(o.permissions.onRequest({kind:'shell'}),{kind:'reject'});
  assert.deepEqual(o.permissions.onRequest({kind:'extension-launch'}),{kind:'reject'});
  assert.equal(o.github.telemetryEnabled,false);
  assert.equal(o.state.memory.enabled,false);
  assert.equal(o.execution.autopilot.continuationEnabled,false);
  const c=f.calls.find(x=>x[0]==='client')[1];
  assert.deepEqual(c.github,{token:'gho_synthetic_fixture_only',useLoggedInUser:false});
  assert.equal(c.mode,'empty');
  const stdio=f.calls.find(x=>x[0]==='stdio')[1];
  assert.equal(stdio.workingDirectory,'C:/MockTemp/work');
  assert.equal(stdio.baseDirectory,'C:/MockTemp/state');
  assert.notEqual(stdio.workingDirectory,stdio.baseDirectory);
  assert.equal(o.workingDirectory,stdio.workingDirectory);
  assert.equal(stdio.env.HTTP_PROXY,undefined);
  assert.equal(stdio.env.COPILOT_TELEMETRY_DISABLED,'true');
  const send=f.calls.filter(x=>x[0]==='send');
  assert.equal(send.length,1);
  assert.deepEqual(send[0][1],{prompt:'synthetic question'});
  assert.ok(send[0][2]>0 && send[0][2]<=f.args.timeoutMs);
  assert.deepEqual(f.calls.find(x=>x[0]==='delete'),['delete',o.sessionId]);
  assert.deepEqual(labels(f.calls).slice(-4),['disconnect','delete','stop','remove']);
});
test('runtime refusal to enforce manual permissions stops before text inference', async () => {
  const f=fixture({permissionMode:{success:false,mode:'allow-all'}});
  assert.equal((await completeOfficialWindowsCopilot(f.args)).status,'session_policy_unverified');
  assert.ok(!labels(f.calls).includes('send'));
  assert.ok(labels(f.calls).includes('delete'));
});
test('deadline expires a hung SDK turn, aborts, and cleans owned session without retry', async () => {
  const f=fixture({hangs:true});
  assert.equal((await completeOfficialWindowsCopilot({...f.args,timeoutMs:40})).status,'timeout');
  assert.equal(labels(f.calls).filter(x=>x==='send').length,1);
  assert.deepEqual(labels(f.calls).slice(-5),['abort','disconnect','delete','stop','remove']);
});
test('invalid reply or SDK exception returns only closed failure with cleanup', async () => {
  for (const [options,expected] of [
    [{response:{type:'tool',data:{content:'not text'}}},'invalid_text_reply'],
    [{response:{type:'assistant.message',data:{content:'not text',toolRequests:[{id:'unexpected'}]}}},'invalid_text_reply'],
    [{sendError:new Error('private credential must not appear')},'completion_failed'],
  ]) {
    const f=fixture(options);
    assert.deepEqual(await completeOfficialWindowsCopilot(f.args),{status:expected});
    assert.ok(labels(f.calls).includes('abort'));
  }
});
test('stop failure force-stops and suppresses otherwise valid reply', async () => {
  const f=fixture({stopErrors:[new Error('private cleanup detail')]});
  assert.deepEqual(await completeOfficialWindowsCopilot(f.args),{status:'cleanup_failed'});
  assert.deepEqual(labels(f.calls).slice(-3),['stop','forceStop','remove']);
});
