import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, chmod, realpath, readdir, rm, stat, symlink } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { inspectInstalledSdk, createLocalSdkDependencies } from './adapter.mjs';
import { createPinnedCopilotSdkHost } from '../copilot_sdk_backend_host.mjs';
import { createCopilotBackendContract } from '../copilot_sdk_backend_contract.mjs';

async function fixture(fn) {
  const parent = await realpath(await mkdtemp(join(tmpdir(),'aivexus-sdk-adapter-test-')));
  try {
    const isolationRoot=join(parent,'dedicated');
    await mkdir(isolationRoot,{mode:0o700});
    return await fn({parent,isolationRoot});
  } finally { await rm(parent,{recursive:true,force:true}); }
}

test('actual npm ci package import and exact SDK exports; never instantiate client', async()=>{
  const result=await inspectInstalledSdk();
  assert.equal(result.version,'2.0.16');
  assert.equal(result.name,'@microsoft/copilot-sdk');
  assert.equal(typeof result.sdk.CopilotClient,'function');
});

test('disabled default, bad env, unsupported host and unsafe roots refused',async()=>fixture(async({parent,isolationRoot})=>{
  await assert.rejects(createLocalSdkDependencies({isolationRoot}),/disabled/);
  const options={enabled:true,isolationRoot};
  await assert.rejects(createLocalSdkDependencies({...options,env:{GH_TOKEN:'fixture'}}),/clean/);
  await assert.rejects(createLocalSdkDependencies({...options,env:{COPILOT_CLI_PATH:'/fixture'}}),/clean/);
  await assert.rejects(createLocalSdkDependencies({...options,platform:'android'}),/clean/);
  await chmod(isolationRoot,0o755);
  await assert.rejects(createLocalSdkDependencies(options),/owner-only/);
  await chmod(isolationRoot,0o700);
  const linked=join(parent,'linked');await symlink(isolationRoot,linked);
  await assert.rejects(createLocalSdkDependencies({...options,isolationRoot:linked}),/symlink/);
}));

test('owned paths distinct, owner-only, forged cleanup never removes other dirs',async()=>fixture(async({parent,isolationRoot})=>{
  const deps=await createLocalSdkDependencies({enabled:true,isolationRoot});
  const first=await deps.createIsolatedDirectory(),second=await deps.createIsolatedDirectory();
  assert.notEqual(first.work,second.work);
  for(const path of [first.work,first.state,second.work,second.state]) assert.equal((await stat(path)).mode&0o777,0o700);
  await assert.rejects(deps.removeIsolatedDirectory({...first,work:parent}),/unowned/);
  await assert.rejects(deps.removeIsolatedDirectory({...first}),/unowned/);
  await deps.removeIsolatedDirectory(first);
  await assert.rejects(deps.removeIsolatedDirectory(first),/unowned/);
  assert.equal((await stat(second.work)).isDirectory(),true);
  await deps.removeIsolatedDirectory(second);
  assert.deepEqual(await readdir(isolationRoot),[]);
}));

test('real allocation + full owner contract + mock SDK, catalog limit and cleanup',async()=>fixture(async({isolationRoot})=>{
  const events=[];
  const now=100000;
  const owner={ownerId:'owner',sessionId:'session',audience:'aivexus-copilot',expiresAt:now+2000};
  const sdk={
    RuntimeConnection:{forSpawnedStdio:options=>options},
    CopilotClient:class {
      constructor(options){events.push(['client',options]);}
      async start(){events.push(['start']);}
      async getAuthStatus(){return {isAuthenticated:true};}
      async listModels(){return [
        {id:'fixture-model',provider:{kind:'copilot'},capabilities:{limits:{max_output_tokens:500}}},
        {id:'fixture-byok',provider:{kind:'byok'},capabilities:{limits:{max_output_tokens:1000}}},
      ];}
      async createSession(options){
        events.push(['session',options]);
        return {sessionId:options.sessionId,permissionModeResult:{success:true,mode:'manual'},
          async sendAndWait(value){events.push(['send',value]);return {type:'assistant.message',data:{content:'synthetic answer'}};},
          async disconnect(){events.push(['disconnect']);}, async abort(){events.push(['abort']);}};
      }
      async deleteSession(){events.push(['delete']);}
      async stop(){events.push(['stop']);return [];}
      async forceStop(){events.push(['forceStop']);}
    },
  };
  const deps=await createLocalSdkDependencies({enabled:true,isolationRoot,
    loadSdk:async()=>({name:'@microsoft/copilot-sdk',version:'2.0.16',sdk})});
  const contract=createCopilotBackendContract({
    enabled:true, now:()=>now, verifyAppSession:async proof=>proof==='fixture'?owner:null,
    getAuthorizedOAuth:async()=>({...owner,source:'official-github-user-oauth',accessToken:'gho_synthetic_fixture_only'}),
    authorizeBudget:async request=>({...request,approved:true,noOverageVerified:true,expiresAt:now+1000,maxOutputTokens:600,maxAiCredits:0.01}),
    sdkHost:createPinnedCopilotSdkHost(deps),
  });
  const req={proof:'fixture',body:{requestId:'fixture-1',model:'fixture-model',text:'synthetic hello',maxOutputTokens:900}};
  assert.deepEqual(await contract.completeText({...req,proof:'bad'}),{status:'authorization_required'});
  assert.equal(events.length,0);
  assert.deepEqual(await contract.listModels({proof:'fixture'}),{status:'catalog',models:[{id:'fixture-model',maxOutputTokens:500}]});
  const answer=await contract.completeText(req);
  assert.deepEqual(answer,{status:'completed',text:'synthetic answer',requestedOutputCap:500});
  assert.deepEqual(await contract.completeText(req),answer);
  const session=events.find(([event])=>event==='session')[1];
  assert.equal(session.inference.capabilities.limits.max_output_tokens,500);
  assert.equal(session.execution.maxToolTurns,1);
  assert.equal(session.execution.limits.maxAiCredits,0.01);
  assert.deepEqual(session.tools.availableTools,[]);
  assert.deepEqual(session.permissions.onRequest({kind:'shell'}),{kind:'reject'});
  assert.equal(events.filter(([event])=>event==='send').length,1);
  assert.equal(events.filter(([event])=>event==='delete').length,1);
  assert.equal(events.filter(([event])=>event==='stop').length,2);
  assert.deepEqual(await readdir(isolationRoot),[]);
}));
