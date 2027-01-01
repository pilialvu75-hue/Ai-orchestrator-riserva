import test from 'node:test';
import assert from 'node:assert/strict';
import {syncInvitations,safeSyncFailureCode} from '../../scripts/web/reconcile_client_access.mjs';

const id=n=>'10000000-0000-4000-8000-'+String(n).padStart(12,'0');
const env={
  INVITE_SYNC_ACCOUNT_ID:'a'.repeat(32), INVITE_SYNC_DB_ID:id(1),
  INVITE_SYNC_APP_ID:id(2), INVITE_SYNC_POLICY_ID:id(3),
  INVITE_SYNC_OWNER_POLICY_ID:id(4), INVITE_SYNC_OWNER_SUBJECT:'fixture-owner',
  INVITE_SYNC_OWNER_EMAIL:'owner@example.test', INVITE_SYNC_POLICY_NAME:'Private testers',
  INVITE_SYNC_D1_READ_TOKEN:'fixture-read', INVITE_SYNC_ACCESS_TOKEN:'fixture-access',
  INVITE_SYNC_ENABLED:'true',
};
const rules=xs=>xs.map(email=>({email:{email}}));
function fake(opts={}){
  const app={id:id(2),type:'self_hosted',domain:'aivexus.pages.dev',self_hosted_domains:['aivexus.pages.dev']};
  const owner={id:id(4),decision:'allow',include:rules(['owner@example.test'])};
  let policy={id:id(3),account_id:env.INVITE_SYNC_ACCOUNT_ID,name:'Private testers',
    app_count:1,reusable:true,decision:'allow',include:rules(['old@example.test']),
    require:[],exclude:[],session_duration:'24h',approval_required:false,
    connection_rules:{rdp:{allowed_clipboard_local_to_remote_formats:[]}},
    updated_at:'2026-12-24T00:00:00Z',...opts.policy};
  let rows=opts.rows??[{email:'old@example.test',active:0},{email:'new@example.test',active:1}];
  let reads=0, policyReads=0, puts=0, bodies=[];
  function response(result,extra={}){
    return new Response(JSON.stringify({success:true,result,...extra}),{status:200});
  }
  async function fetcher(url,req){
    assert.ok(url.startsWith('https://api.cloudflare.com/client/v4/accounts/'+env.INVITE_SYNC_ACCOUNT_ID));
    assert.equal(req.redirect,'error');
    const path=new URL(url).pathname.split('/accounts/')[1].slice(32);
    if(path.startsWith('/d1/')){
      assert.equal(req.headers.Authorization,'Bearer fixture-read');
      if(req.method==='GET') return response({uuid:id(1),name:opts.dbName??'aivexus-web'});
      assert.equal(req.method,'POST');
      const body=JSON.parse(req.body);
      if (body.sql.startsWith('SELECT COUNT(*) AS profile_schema')) {
        assert.deepEqual(body.params,[]);
        return response([{success:true,results:[{profile_schema:opts.modernSchema?1:0}],meta:{changes:0}}]);
      }
      assert.match(body.sql,/^SELECT recipient_email AS email,/);
      if(opts.modernSchema) assert.match(body.sql,/UNION ALL.*web_tester_profile_invitations/);
      assert.deepEqual(body.params,['fixture-owner']);
      reads++;
      const out=opts.race&&reads>1?[...rows,{email:'later@example.test',active:1}]:rows;
      return response([{success:true,results:out,meta:{changes:0}}]);
    }
    assert.equal(req.headers.Authorization,'Bearer fixture-access');
    if(path.endsWith('/access/apps/'+id(2))) return response({...app,...opts.app});
    if(path.endsWith('/access/apps/'+id(2)+'/policies')) return response(
      opts.extraPolicy?[{id:id(3)},{id:id(4)},{id:id(5)}]:[{id:id(3)},{id:id(4)}],
      {result_info:{total_count:opts.extraPolicy?3:2}});
    if(path.endsWith('/access/policies/'+id(4))) return response({...owner,...opts.owner});
    if(path.endsWith('/access/policies/'+id(3)+'/usage')) return response(
      {apps:[{id:id(2)}],cross_account:opts.crossAccount?[{account_tag:'x',app_count:1}]:[],...opts.usage},
      {result_info:{total_count:1,...opts.usageInfo}});
    assert.ok(path.endsWith('/access/policies/'+id(3)));
    if(req.method==='PUT'){
      puts++;
      const body=JSON.parse(req.body); bodies.push(body);
      if(!opts.badReadback) policy={...policy,...body,updated_at:'2026-12-25T00:00:00Z'};
      return response(policy);
    }
    policyReads++;
    return response(opts.policyRace&&policyReads===2?{...policy,updated_at:'changed'}:policy);
  }
  return {fetcher,get puts(){return puts},get bodies(){return bodies}};
}
test('audit calculates pending addition and expired removal without a write',async()=>{
  const f=fake(); assert.deepEqual(await syncInvitations({env,fetcher:f.fetcher}),
    {status:'audit',active:1,add:1,remove:1}); assert.equal(f.puts,0);
});
test('apply replaces only includes and verifies policy readback',async()=>{
  const f=fake(); assert.deepEqual(await syncInvitations({env,mode:'apply',fetcher:f.fetcher}),
    {status:'applied_verified',active:1,add:1,remove:1});
  assert.equal(f.puts,1); assert.deepEqual(f.bodies[0].include,rules(['new@example.test']));
  assert.equal(f.bodies[0].session_duration,'24h');
  assert.deepEqual(f.bodies[0].connection_rules,{rdp:{allowed_clipboard_local_to_remote_formats:[]}});
});
test('empty active set uses only the independently verified owner, never Everyone',async()=>{
  const f=fake({rows:[{email:'old@example.test',active:0}]});
  await syncInvitations({env,mode:'apply',fetcher:f.fetcher});
  assert.deepEqual(f.bodies[0].include,rules(['owner@example.test']));
});
test('already synchronized does not write',async()=>{
  const f=fake({rows:[{email:'old@example.test',active:1}]});
  assert.equal((await syncInvitations({env,mode:'apply',fetcher:f.fetcher})).status,'unchanged');
  assert.equal(f.puts,0);
});
test('disabled apply and missing credentials fail before network',async()=>{
  const never=()=>{throw new Error('network called')};
  await assert.rejects(syncInvitations({env:{...env,INVITE_SYNC_ENABLED:'false'},mode:'apply',fetcher:never}),/apply_not_enabled/);
  await assert.rejects(syncInvitations({env:{},fetcher:never}),/configuration_missing/);
});
for(const [name,opts,error] of [
 ['unknown existing address',{rows:[{email:'new@example.test',active:1}]},/untracked_existing_address/],
 ['wrong DB',{dbName:'aivexus-web-owner-preview'},/wrong_database/],
 ['wrong host',{app:{domain:'owner-preview.aivexus.pages.dev'}},/wrong_application/],
 ['unknown app policy',{extraPolicy:true},/unexpected_application_policies/],
 ['wildcard selector',{policy:{include:[{everyone:{}}]}},/non_email_selector/],
 ['owner policy changed',{owner:{include:rules(['different@example.test'])}},/owner_rule_not_verified/],
 ['shared tester policy',{crossAccount:true},/tester_policy_used_elsewhere/],
 ['foreign policy',{policy:{id:id(9)}},/wrong_tester_policy/],
 ['unknown policy setting',{policy:{unrecognized:true}},/unknown_policy_field/],
 ['bad address',{rows:[{email:'*@example.test',active:1}]},/invalid_email/],
 ['D1 changed midflight',{race:true},/concurrent_change/],
 ['policy changed midflight',{policyRace:true},/concurrent_change/],
]) test(name+' fails closed',async()=>{
  const f=fake(opts);
  await assert.rejects(syncInvitations({env,mode:'apply',fetcher:f.fetcher}),error);
  assert.equal(f.puts,0);
});
test('readback mismatch does not claim success or retry the mutation',async()=>{
  const f=fake({badReadback:true});
  await assert.rejects(syncInvitations({env,mode:'apply',fetcher:f.fetcher}),/access_readback_mismatch/);
  assert.equal(f.puts,1);
});

test('safe error diagnostics report stage and status, never upstream response or arbitrary exception',async()=>{
  const f=async()=>new Response(JSON.stringify({success:false,errors:[{message:'private-credential-or-address'}]}),{status:403});
  await assert.rejects(syncInvitations({env,fetcher:f}),error=>{
    assert.equal(safeSyncFailureCode(error),'cloudflare_http_failed:database_metadata:403');
    return true;
  });
  assert.equal(safeSyncFailureCode(new Error('private-credential-or-address')),'unexpected_failure');
});

test('optional reusable-policy metadata may be omitted only with independent usage proof',async()=>{
  // JSON.stringify omits undefined keys; live optional metadata may be absent.
  const policy={reusable:undefined,app_count:undefined,account_id:undefined};
  const admitted=fake({policy});
  assert.deepEqual(await syncInvitations({env,fetcher:admitted.fetcher}),
    {status:'audit',active:1,add:1,remove:1});
  assert.equal(admitted.puts,0);
  assert.equal((await syncInvitations({env,mode:'apply',fetcher:admitted.fetcher})).status,
    'applied_verified');
  assert.equal(admitted.puts,1);
  for(const opts of [{crossAccount:true},{usage:{apps:[{id:id(9)}]}},
    {usage:{cross_account:undefined}},{usageInfo:{total_count:undefined}},
    {usageInfo:{total_count:2}},{extraPolicy:true}]){
    const denied=fake({policy,...opts});
    await assert.rejects(syncInvitations({env,mode:'apply',fetcher:denied.fetcher}));
    assert.equal(denied.puts,0);
  }
});
for(const [field,value,code] of [
  ['name','Other policy','name'],['decision','bypass','decision'],
  ['reusable',false,'reusable'],['account_id','b'.repeat(32),'account'],
  ['app_count',2,'app_count'],['reusable',null,'reusable'],
  ['account_id',null,'account'],['app_count',null,'app_count'],
]) test('contradictory tester policy '+field+' rejected with safe diagnostic',async()=>{
  const denied=fake({policy:{[field]:value}});
  await assert.rejects(syncInvitations({env,mode:'apply',fetcher:denied.fetcher}),error=>{
    assert.equal(safeSyncFailureCode(error),'wrong_tester_policy_'+code);
    return true;
  });
  assert.equal(denied.puts,0);
});


test('application-only precedence is diagnosed but not silently admitted as reusable metadata',async()=>{
  for(const mode of ['audit','apply']){
    const denied=fake({policy:{precedence:1}});
    await assert.rejects(syncInvitations({env,mode,fetcher:denied.fetcher}),error=>{
      assert.equal(safeSyncFailureCode(error),'unknown_policy_field:app_precedence_1:unclassified_count_0');
      return true;
    });
    assert.equal(denied.puts,0);
  }
});

test('unclassified policy keys and values are never emitted in diagnostics',async()=>{
  for(const [policy,expected] of [
    [{'private_owner@example.test':'fixture-sensitive-value'},
      'unknown_policy_field:app_precedence_0:unclassified_count_1'],
    [{precedence:'fixture-sensitive-value','arbitrary_key_credential':'private@example.test',
      'private\nkey':'unexpected'},
      'unknown_policy_field:app_precedence_1:unclassified_count_2'],
  ]){
    const denied=fake({policy});
    await assert.rejects(syncInvitations({env,mode:'apply',fetcher:denied.fetcher}),error=>{
      assert.equal(safeSyncFailureCode(error),expected);
      assert.equal(error.message,expected);
      return true;
    });
    assert.equal(denied.puts,0);
  }
});

test('documented account-policy PUT retains every present mutable setting and omits only documented metadata',async()=>{
  const existing={
    name:'Private testers',decision:'allow',include:rules(['old@example.test']),
    require:rules(['approved@example.test']),exclude:rules(['excluded@example.test']),
    session_duration:'24h',
    approval_groups:[{approvals_needed:1,email_addresses:['approver@example.test']}],
    approval_required:true,
    connection_rules:{rdp:{allowed_clipboard_local_to_remote_formats:['text'],
      allowed_clipboard_remote_to_local_formats:[]}},
    isolation_required:true,
    mfa_config:{allowed_authenticators:['totp'],mfa_disabled:false,session_duration:'2h'},
    policy_resolution_account_id:'c'.repeat(32),
    purpose_justification_prompt:'fixture-only purpose',
    purpose_justification_required:true,
  };
  const f=fake({policy:{...existing,created_at:'2026-12-01T00:00:00Z'}});
  assert.equal((await syncInvitations({env,mode:'apply',fetcher:f.fetcher})).status,
    'applied_verified');
  assert.equal(f.puts,1);
  assert.deepEqual(f.bodies[0],{...existing,include:rules(['new@example.test'])});
});

test('additive tester schema uses a combined private allowlist snapshot',async()=>{
 const f=fake({modernSchema:true,rows:[{email:'old@example.test',active:0},{email:'new@example.test',active:1}]});
 assert.deepEqual(await syncInvitations({env,fetcher:f.fetcher}),{status:'audit',active:1,add:1,remove:1});
 assert.equal(f.puts,0);
});
