import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, rm, readFile, chmod, rename, symlink, readdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { initializeOwnerRequestJournal,openOwnerRequestJournal } from './owner-request-journal.mjs';
import { createPinnedCopilotSdkHost } from '../copilot_sdk_backend_host.mjs';
import { createCopilotBackendContract } from '../copilot_sdk_backend_contract.mjs';

const FILE='copilot-request-journal-v1.sqlite';
const ownerId='fixture-owner', journalId='ab'.repeat(32);
const body={requestId:'private-request-1',model:'fixture-model',text:'PRIVATE_SYNTHETIC_PROMPT',maxOutputTokens:100};
const digest=createHash('sha256').update(JSON.stringify([body.model,body.text,body.maxOutputTokens])).digest('hex');
const options=root=>({root,enabled:true,ownerId,journalId});
const req={ownerId,requestId:body.requestId,requestDigest:digest};
const answer='PRIVATE_SYNTHETIC_RESULT';
const token='gho_synthetic_fixture_only';
const distinct={...req,requestId:'private-request-2'};
async function fixture(fn,initialize=true){
  const root=await mkdtemp(join(tmpdir(),'aivexus-request-journal-'));
  await chmod(root,0o700);
  let journals=[];
  const open=async(overrides={})=>{
    const j=await openOwnerRequestJournal({...options(root),...overrides});journals.push(j);return j;
  };
  try {if(initialize) await initializeOwnerRequestJournal(options(root));await fn(root,open);}
  finally{for(const j of journals)j.close();await rm(root,{recursive:true,force:true});}
}
function api(journal,{sessionId='session-a', outcome={status:'completed',text:answer,requestedOutputCap:100},
    budget=true, events=[], now=()=>1000, onSend=()=>{}, isActive=()=>true,onBudget=()=>{},host}={}){
  const ctx={ownerId,sessionId,expiresAt:2000,audience:'aivexus-copilot'};
  return createCopilotBackendContract({
    enabled:true,requestJournal:journal,now,
    verifyAppSession:async()=>isActive()?ctx:null,
    getAuthorizedOAuth:async()=>({...ctx,source:'official-github-user-oauth',accessToken:token}),
    authorizeBudget:async x=>{events.push('budget');await onBudget();return budget?{...x,approved:true,
      noOverageVerified:true,expiresAt:1500,maxAiCredits:0.01}:null;},
    sdkHost:host??{async listModels(){throw Error('not called');},async completeText(){
      events.push('sdk');await onSend();return outcome;
    }},
  });
}
const call=(a,b=body)=>a.completeText({proof:'synthetic-proof',body:b});

test('missing journal is never recreated; one-time setup is explicit and refuses replacement',()=>fixture(async(root,open)=>{
  await assert.rejects(open(),/ENOENT|unavailable/);
  assert.deepEqual(await readdir(root),[]);
  await assert.rejects(initializeOwnerRequestJournal({...options(root),enabled:false}),/disabled/);
  await initializeOwnerRequestJournal(options(root));
  await assert.rejects(initializeOwnerRequestJournal(options(root)),/already exists/);
  await assert.rejects(open({ownerId:'another-owner'}),/invalid/);
  await assert.rejects(open({journalId:'cd'.repeat(32)}),/invalid/);
  await open();
},false));

test('settled exact owner request cannot dispatch again after reopen or new login',()=>fixture(async(root,open)=>{
  const j=await open(),events=[];
  const a=api(j,{events});
  assert.deepEqual(await call(a),{status:'completed',text:answer,requestedOutputCap:100});
  assert.deepEqual(await call(a),{status:'completed',text:answer,requestedOutputCap:100});
  assert.deepEqual(events,['budget','sdk']);
  j.close();
  const next=await open(), b=api(next,{sessionId:'session-b',events});
  assert.deepEqual(await call(b),{status:'request_replay_unavailable'});
  assert.deepEqual(await call(b,{...body,text:'changed'}),{status:'request_conflict'});
  assert.deepEqual(events,['budget','sdk']);
  assert.equal((await call(b,{...body,requestId:distinct.requestId})).status,'completed');
  assert.deepEqual(events,['budget','sdk','budget','sdk']);
  const bytes=await readFile(join(root,FILE));
  for (const raw of [body.text,answer,token,'synthetic-proof',body.requestId,distinct.requestId,
    body.model,digest,ownerId,'session-a','session-b'])
    assert.equal(bytes.includes(Buffer.from(raw)),false,'private data persisted: '+raw);
}));

test('independent database connections reserve once, block distinct and changed pending requests',()=>fixture(async(root,open)=>{
  const a=await open(),b=await open();
  const claim=a.reserve(req);
  assert.match(claim.lease,/^[a-f0-9]{64}$/);
  assert.equal(claim.status,'reserved');
  assert.deepEqual(b.reserve(req),{status:'in_progress'});
  assert.deepEqual(b.reserve({...req,requestDigest:'0'.repeat(64)}),{status:'request_conflict'});
  assert.deepEqual(b.reserve(distinct),{status:'owner_cleanup_unverified'});
  assert.throws(()=>b.finish({...req,lease:'0'.repeat(64),state:'settled'}),/unverified/);
  assert.deepEqual(b.reserve(req),{status:'in_progress'});
  assert.equal(a.finish({...req,lease:claim.lease,state:'settled'}),true);
  assert.deepEqual(b.reserve(req),{status:'request_replay_unavailable'});
  assert.equal(b.reserve(distinct).status,'reserved');
}));

test('real child exits after committed reservation; another process never automatically reissues',()=>fixture(async(root,open)=>{
  const moduleUrl=new URL('./owner-request-journal.mjs',import.meta.url).href;
  const source=`import {openOwnerRequestJournal} from ${JSON.stringify(moduleUrl)};
    const j=await openOwnerRequestJournal(${JSON.stringify(options(root))});
    if(j.reserve(${JSON.stringify(req)}).status!=='reserved')process.exit(91);
    process.exit(0);`;
  const child=spawnSync(process.execPath,['--input-type=module','-e',source],{encoding:'utf8',timeout:12000});
  assert.equal(child.status,0,child.stderr);
  const j=await open(),events=[];
  const a=api(j,{events});
  assert.deepEqual(await call(a),{status:'in_progress'});
  assert.deepEqual(await call(a,{...body,requestId:distinct.requestId}),{status:'owner_cleanup_unverified'});
  assert.deepEqual(events,[]);
}));

test('missing hard no-overage grant denies before SDK; durable result still consumes request ID',()=>fixture(async(root,open)=>{
  const j=await open(),events=[];
  assert.deepEqual(await call(api(j,{budget:false,events})),{status:'budget_denied'});
  j.close();
  const b=api(await open(),{events});
  assert.deepEqual(await call(b),{status:'request_replay_unavailable'});
  assert.deepEqual(events,['budget']);
}));

test('ambiguous upstream or failed cleanup stays owner-quarantined after restart',async()=>{
  for(const status of ['timeout','cleanup_failed','sdk_failed','invalid_text_reply'])await fixture(async(root,open)=>{
    const j=await open(), events=[];
    assert.deepEqual(await call(api(j,{outcome:{status},events})),{status});
    j.close();
    const a=api(await open(),{sessionId:'second',events});
    assert.deepEqual(await call(a),{status:'owner_cleanup_unverified'});
    assert.deepEqual(await call(a,{...body,requestId:distinct.requestId}),{status:'owner_cleanup_unverified'});
    assert.deepEqual(events,['budget','sdk']);
  });
});

test('pinned model-unavailable before send can release owner, not reuse exact request ID',()=>fixture(async(root,open)=>{
  const j=await open(),events=[];
  assert.deepEqual(await call(api(j,{outcome:{status:'model_unavailable'},events})),{status:'model_unavailable'});
  j.close();
  const a=api(await open(),{events});
  assert.equal((await call(a)).status,'request_replay_unavailable');
  assert.equal((await call(a,{...body,requestId:distinct.requestId})).status,'completed');
}));

test('broken storage before reserve refuses without budget or SDK; failure after reserve suppresses text',()=>fixture(async(root,open)=>{
  let j=await open(),events=[];
  j.close();
  assert.deepEqual(await call(api(j,{events})),{status:'host_unavailable'});
  assert.deepEqual(events,[]);
  j=await open();
  const a=api(j,{events,onSend:()=>j.close()});
  assert.deepEqual(await call(a),{status:'owner_cleanup_unverified'});
  const next=api(await open(),{events});
  assert.deepEqual(await call(next),{status:'in_progress'});
  assert.deepEqual(await call(next,{...body,requestId:distinct.requestId}),{status:'owner_cleanup_unverified'});
  assert.deepEqual(events,['budget','sdk']);
}));

test('reject shared root, symlinked file, nonprivate file, and lost storage without recreating',()=>fixture(async(root,open)=>{
  const file=join(root,FILE), backup=join(root,'backup.sqlite');
  await chmod(root,0o755);try{await assert.rejects(open(),/owner-only/);}finally{await chmod(root,0o700);}
  await chmod(file,0o644);try{await assert.rejects(open(),/not private/);}finally{await chmod(file,0o600);}
  await rename(file,backup);await symlink(backup,file);
  try{await assert.rejects(open(),/unverified/);}finally{await rm(file);await rename(backup,file);}
  const j=await open();
  await rename(file,backup);
  try{assert.throws(()=>j.reserve(req));}finally{await rename(backup,file);}
}));

test('fixed cap is fail-closed and does not prune exact receipts',()=>fixture(async(root,open)=>{
  const file=join(root,FILE), db=new DatabaseSync(file);
  try{
    db.exec('BEGIN IMMEDIATE');
    const insert=db.prepare("INSERT INTO receipts VALUES (?,?,?,'settled')");
    for(let i=0;i<4096;i++)insert.run(i.toString(16).padStart(64,'0'),'a'.repeat(64),'b'.repeat(64));
    db.exec('COMMIT');
  }finally{db.close();}
  const j=await open();
  assert.deepEqual(j.reserve(req),{status:'capacity_reached'});
  const read=new DatabaseSync(file,{readOnly:true});
  try{assert.equal(read.prepare('SELECT count(*) AS n FROM receipts').get().n,4096);}
  finally{read.close();}
}));

test('database lock contention does not call budget or SDK or create a memory-only reservation',()=>fixture(async(root,open)=>{
  const j=await open(),other=new DatabaseSync(join(root,FILE)),events=[];
  const a=api(j,{events});
  other.exec('BEGIN IMMEDIATE');
  try{assert.deepEqual(await call(a),{status:'host_unavailable'});assert.deepEqual(events,[]);}
  finally{other.exec('ROLLBACK');other.close();}
  assert.deepEqual(await call(a),{status:'completed',text:answer,requestedOutputCap:100});
  assert.deepEqual(events,['budget','sdk']);
}));

test('revocation during budget preflight prevents SDK and burns only that request ID',()=>fixture(async(root,open)=>{
  let active=true;const j=await open(),events=[];
  const a=api(j,{events,isActive:()=>active,onBudget:()=>{active=false;}});
  assert.deepEqual(await call(a),{status:'authorization_required'});
  assert.deepEqual(events,['budget']);
  j.close();
  assert.deepEqual(await call(api(await open(),{events})),{status:'request_replay_unavailable'});
}));

test('reject same-name substituted table that no longer has the exact constraints',()=>fixture(async(root,open)=>{
  const db=new DatabaseSync(join(root,FILE));
  try{
    db.exec("DROP TABLE receipts; CREATE TABLE receipts (request_key TEXT PRIMARY KEY NOT NULL, digest TEXT NOT NULL, lease TEXT NOT NULL, state TEXT NOT NULL) STRICT;");
  }finally{db.close();}
  await assert.rejects(open(),/invalid/);
}));

test('revocation during SDK response suppresses the successful answer and retains settled receipt',()=>fixture(async(root,open)=>{
  let active=true;const j=await open(),events=[];
  const a=api(j,{events,isActive:()=>active,onSend:()=>{active=false;}});
  assert.deepEqual(await call(a),{status:'authorization_required'});
  assert.deepEqual(events,['budget','sdk']);
  // Even if a synthetic verifier incorrectly restores the same proof, the
  // completed answer was not cached and that exact request cannot be retried.
  active=true;
  assert.deepEqual(await call(a),{status:'authorization_required'});
  j.close();
  const next=api(await open(),{events,sessionId:'session-b'});
  assert.deepEqual(await call(next),{status:'request_replay_unavailable'});
  assert.deepEqual(events,['budget','sdk']);
  assert.deepEqual(await call(next,{...body,requestId:distinct.requestId}),
    {status:'completed',text:answer,requestedOutputCap:100});
}));

test('revocation during ambiguous SDK outcome preserves durable owner quarantine',()=>fixture(async(root,open)=>{
  let active=true;const j=await open(),events=[];
  const a=api(j,{events,outcome:{status:'cleanup_failed'},isActive:()=>active,onSend:()=>{active=false;}});
  assert.deepEqual(await call(a),{status:'authorization_required'});
  j.close();
  const next=api(await open(),{events,sessionId:'session-b'});
  assert.deepEqual(await call(next),{status:'owner_cleanup_unverified'});
  assert.deepEqual(await call(next,{...body,requestId:distinct.requestId}),{status:'owner_cleanup_unverified'});
  assert.deepEqual(events,['budget','sdk']);
}));

test('real pinned host malformed allocation with cleanup failure cannot be settled as pre-send',()=>fixture(async(root,open)=>{
  const j=await open(),events=[];
  const host=createPinnedCopilotSdkHost({
    loadSdk:async()=>({name:'@microsoft/copilot-sdk',version:'2.0.16',
      sdk:{CopilotClient:class{constructor(){throw Error('unexpected SDK dispatch');}},RuntimeConnection:{}}}),
    createIsolatedDirectory:async()=>({id:'invalid',work:'/same',state:'/same'}),
    removeIsolatedDirectory:async()=>{events.push('cleanup');throw Error('unverified cleanup');},
  });
  assert.deepEqual(await call(api(j,{events,host})),{status:'cleanup_failed'});
  assert.deepEqual(events,['budget','cleanup']);
  j.close();
  const next=api(await open(),{events,sessionId:'session-b'});
  assert.deepEqual(await call(next,{...body,requestId:distinct.requestId}),{status:'owner_cleanup_unverified'});
  assert.deepEqual(events,['budget','cleanup']);
}));
