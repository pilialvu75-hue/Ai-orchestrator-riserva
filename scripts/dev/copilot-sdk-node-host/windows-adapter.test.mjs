import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { randomUUID } from 'node:crypto';
import { realpath,readdir,mkdir,lstat,symlink,unlink,writeFile } from 'node:fs/promises';
import { win32 as path } from 'node:path';
import { tmpdir } from 'node:os';
import { createWindowsSdkDependencies,inspectWindowsInstalledSdk } from './windows-adapter.mjs';
import { createPinnedCopilotSdkHost } from '../copilot_sdk_backend_host.mjs';
import {initializeOwnerRequestJournal,openOwnerRequestJournal} from './owner-request-journal.mjs';
const exec=promisify(execFile);
const ps=(source)=>exec(path.join(process.env.SystemRoot,'System32','WindowsPowerShell','v1.0','powershell.exe'),
  ['-NoLogo','-NoProfile','-NonInteractive','-EncodedCommand',Buffer.from(source,'utf16le').toString('base64')],
  {windowsHide:true,timeout:10000,maxBuffer:16000});
const val=s=>"'"+s.replaceAll("'","''")+"'";
async function make(root,shared=false){
  await ps(`$ErrorActionPreference='Stop'
$root=${val(root)}
if([IO.Directory]::Exists($root) -or [IO.File]::Exists($root)){throw 'Fixture already exists'}
$uid=[Security.Principal.WindowsIdentity]::GetCurrent().User
$security=[Security.AccessControl.DirectorySecurity]::new()
$security.SetOwner($uid)
$security.SetAccessRuleProtection($true,$false)
$inherit=[Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit
$security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($uid,[Security.AccessControl.FileSystemRights]::FullControl,$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))
${shared?"$security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new('S-1-1-0'),[Security.AccessControl.FileSystemRights]::ReadAndExecute,$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))":""}
[void][IO.Directory]::CreateDirectory($root,$security)`);
}
async function fixture(fn){
  const temp=await realpath(tmpdir());
  const root=path.join(temp,'aivexus-windows-test-'+randomUUID());
  assert.equal(path.dirname(root),temp);
  await make(root);
  try{await fn(root);}
  finally{
    // One PowerShell invocation checks exact fresh path and reparse entries
    // without traversing them before deleting the synthetic fixture.
    await ps(`$ErrorActionPreference='Stop'
$root=${val(root)}
$temp=${val(temp)}
if([IO.Path]::GetDirectoryName($root)-ne $temp -or [IO.Path]::GetFileName($root)-notmatch '^aivexus-windows-test-[a-f0-9-]{36}$'){throw 'Invalid fixture'}
$queue=[Collections.Generic.Queue[string]]::new()
$queue.Enqueue($root)
while($queue.Count-gt 0){$dir=$queue.Dequeue();if([IO.File]::GetAttributes($dir)-band [IO.FileAttributes]::ReparsePoint){throw 'Fixture reparse entry'}
foreach($item in [IO.Directory]::EnumerateFileSystemEntries($dir)){
$attrs=[IO.File]::GetAttributes($item);if($attrs-band [IO.FileAttributes]::ReparsePoint){throw 'Fixture reparse entry'}
if($attrs-band [IO.FileAttributes]::Directory){$queue.Enqueue($item)}}}
[IO.Directory]::Delete($root,$true)`);
  }
}
test('official Windows x64 installed SDK and runtime artifacts, no provider start',async()=>{
  assert.equal(process.platform,'win32');assert.equal(process.arch,'x64');
  const actual=await inspectWindowsInstalledSdk();
  assert.equal(actual.name,'@microsoft/copilot-sdk');assert.equal(actual.version,'2.0.16');
});
test('disabled default; inherited, shared and reparse roots rejected',async()=>fixture(async root=>{
  await assert.rejects(createWindowsSdkDependencies({isolationRoot:root}),/disabled/);
  const inherited=path.join(root,'inherited');await mkdir(inherited);
  await assert.rejects(createWindowsSdkDependencies({enabled:true,isolationRoot:inherited}),/unverified/);
  const shared=path.join(root,'shared');await make(shared,true);
  await assert.rejects(createWindowsSdkDependencies({enabled:true,isolationRoot:shared}),/unverified/);
  const link=path.join(root,'link');await symlink(root,link,'junction');
  try{await assert.rejects(createWindowsSdkDependencies({enabled:true,isolationRoot:link}),/resolution|unverified/);}
  finally{await unlink(link);}
}));
test('separate protected owner roots, forged cleanup rejected, reparse cleanup stops',async()=>fixture(async root=>{
  const deps=await createWindowsSdkDependencies({enabled:true,isolationRoot:root});
  const first=await deps.createIsolatedDirectory(),second=await deps.createIsolatedDirectory();
  assert.notEqual(first.work,second.work);
  for(const p of [first.work,first.state,second.work,second.state]){
    const verified=await createWindowsSdkDependencies({enabled:true,isolationRoot:p});
    assert.equal(typeof verified.loadSdk,'function');
  }
  await assert.rejects(deps.removeIsolatedDirectory({...first}),/Unowned/);
  const link=path.join(first.work,'reparse');await symlink(second.work,link,'junction');
  try{
    await assert.rejects(deps.removeIsolatedDirectory(first),/unverified/);
    assert.ok((await lstat(second.work)).isDirectory());
  }finally{await unlink(link);}
  await writeFile(path.join(first.state,'synthetic.txt'),'test only');
  await deps.removeIsolatedDirectory(first);
  await assert.rejects(deps.removeIsolatedDirectory(first),/Unowned/);
  assert.ok((await lstat(second.work)).isDirectory());
  await deps.removeIsolatedDirectory(second);
  assert.deepEqual(await readdir(root),[]);
}));
test('real Windows ACL allocator with mock SDK catalog and exact cap/one text/cleanup',async()=>fixture(async root=>{
  const logs=[];
  const sdk={RuntimeConnection:{forSpawnedStdio:opts=>opts},CopilotClient:class{
    constructor(opts){logs.push(['options',opts]);}
    async start(){logs.push(['start']);}
    async getAuthStatus(){return {isAuthenticated:true};}
    async listModels(){return [{id:'fixture-model',provider:{kind:'copilot'},capabilities:{limits:{max_output_tokens:500}}}]}
    async createSession(opts){logs.push(['session',opts]);return {sessionId:opts.sessionId,
      permissionModeResult:{success:true,mode:'manual'},async sendAndWait(value){logs.push(['send',value]);return {type:'assistant.message',data:{content:'synthetic answer'}};},
      async disconnect(){},async abort(){}};}
    async deleteSession(){logs.push(['delete']);}
    async stop(){logs.push(['stop']);return [];}
    async forceStop(){logs.push(['forceStop']);}
  }};
  const dep=await createWindowsSdkDependencies({enabled:true,isolationRoot:root,
    loadSdk:async()=>({name:'@microsoft/copilot-sdk',version:'2.0.16',sdk})});
  const host=createPinnedCopilotSdkHost({...dep,deadlineMs:60000});
  const oauth={source:'official-github-user-oauth',accessToken:'gho_synthetic_fixture_only'};
  assert.deepEqual(await host.listModels(oauth),{status:'catalog',models:[{id:'fixture-model',maxOutputTokens:500}]});
  const result=await host.completeText({oauth,model:'fixture-model',text:'hello',requestId:'fixture',maxOutputTokens:900,maxAiCredits:0.01});
  assert.deepEqual(result,{status:'completed',text:'synthetic answer',requestedOutputCap:500});
  const runtime=logs.find(([e])=>e==='options')[1].runtime;
  assert.equal(runtime.env.USERPROFILE,runtime.baseDirectory);
  assert.equal(runtime.env.APPDATA,runtime.baseDirectory);
  assert.equal(runtime.env.LOCALAPPDATA,runtime.baseDirectory);
  assert.equal(runtime.env.TEMP,runtime.baseDirectory);
  assert.equal(runtime.env.GITHUB_TOKEN,undefined);
  assert.equal(runtime.env.COPILOT_AUTO_UPDATE,'false');
  const opts=logs.find(([e])=>e==='session')[1];
  assert.equal(opts.inference.capabilities.limits.max_output_tokens,500);
  assert.equal(opts.execution.maxToolTurns,1);
  assert.deepEqual(opts.tools.availableTools,[]);
  assert.deepEqual(opts.permissions.onRequest({kind:'shell'}),{kind:'reject'});
  assert.equal(logs.filter(([e])=>e==='send').length,1);
  assert.equal(logs.filter(([e])=>e==='delete').length,1);
  assert.deepEqual(await readdir(root),[]);
}));

test('native protected Windows journal persists exact reservation and refuses broadened file ACL',()=>fixture(async root=>{
  const options={enabled:true,root,ownerId:'fixture-owner',journalId:'cd'.repeat(32)};
  const request={ownerId:options.ownerId,requestId:'synthetic-1',requestDigest:'ab'.repeat(32)};
  await assert.rejects(openOwnerRequestJournal(options));
  await initializeOwnerRequestJournal(options);
  let journal=await openOwnerRequestJournal(options);
  try{
    const claim=journal.reserve(request);assert.equal(claim.status,'reserved');
    assert.equal(journal.finish({...request,lease:claim.lease,state:'settled'}),true);
  }finally{journal.close();}
  journal=await openOwnerRequestJournal(options);
  try{
    assert.deepEqual(journal.reserve(request),{status:'request_replay_unavailable'});
    const next={...request,requestId:'synthetic-2'};
    assert.equal(journal.reserve(next).status,'reserved');
  }finally{journal.close();}
  journal=await openOwnerRequestJournal(options);
  try{
    assert.deepEqual(journal.reserve({...request,requestId:'synthetic-2'}),{status:'in_progress'});
    assert.deepEqual(journal.reserve({...request,requestId:'synthetic-3'}),{status:'owner_cleanup_unverified'});
  }finally{journal.close();}
  const file=path.join(root,'copilot-request-journal-v1.sqlite');
  await ps(`$ErrorActionPreference='Stop'
$file=${val(file)}
$acl=[IO.File]::GetAccessControl($file)
$world=[Security.Principal.SecurityIdentifier]::new('S-1-1-0')
$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($world,[Security.AccessControl.FileSystemRights]::Read,[Security.AccessControl.AccessControlType]::Allow))
[IO.File]::SetAccessControl($file,$acl)`);
  await assert.rejects(openOwnerRequestJournal(options),/unverified/);
}));
