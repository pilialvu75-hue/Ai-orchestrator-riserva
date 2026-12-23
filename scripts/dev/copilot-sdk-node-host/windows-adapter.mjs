import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { randomUUID } from 'node:crypto';
import { readFile, realpath, stat } from 'node:fs/promises';
import { win32 as path } from 'node:path';
import { fileURLToPath } from 'node:url';
import { inspectInstalledSdk } from './adapter.mjs';

const exec=promisify(execFile);
const packageLocation=new URL('./node_modules/@microsoft/copilot-sdk-win32-x64/',import.meta.url);
const ACL_SCRIPT="$ErrorActionPreference='Stop'\n$ProgressPreference='SilentlyContinue'\n$arg=@{root=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('__ROOT64__'));op='__OP__';id='__ID__'}\n$uid=[Security.Principal.WindowsIdentity]::GetCurrent().User\n$SIDType=[Security.Principal.SecurityIdentifier]\n$Reparse=[IO.FileAttributes]::ReparsePoint\nfunction Assert-NoReparseAncestors([string]$path){\n  $current=[IO.DirectoryInfo]::new($path)\n  while($null-ne $current){\n    if(-not $current.Exists -or ($current.Attributes -band $Reparse)){throw 'Invalid directory'}\n    $current=$current.Parent\n  }\n}\nfunction Assert-OwnerAcl([string]$path){\n  Assert-NoReparseAncestors $path\n  $acl=[IO.Directory]::GetAccessControl($path)\n  if(-not $acl.AreAccessRulesProtected -or $acl.GetOwner($SIDType).Value-ne $uid.Value){throw 'Unverified owner ACL'}\n  $rules=@($acl.GetAccessRules($true,$true,$SIDType))\n  if($rules.Count-ne 1){throw 'Unexpected ACL entries'}\n  $r=$rules[0]\n  if($r.IdentityReference.Value-ne $uid.Value -or $r.IsInherited -or\n    $r.AccessControlType-ne [Security.AccessControl.AccessControlType]::Allow -or\n    $r.FileSystemRights-ne [Security.AccessControl.FileSystemRights]::FullControl -or\n    $r.InheritanceFlags-ne ([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit) -or\n    $r.PropagationFlags-ne [Security.AccessControl.PropagationFlags]::None){throw 'Unexpected ACL'}\n}\nfunction New-OwnerDirectory([string]$path){\n  $parent=[IO.Path]::GetDirectoryName($path)\n  Assert-OwnerAcl $parent\n  if([IO.Directory]::Exists($path) -or [IO.File]::Exists($path)){throw 'Already present'}\n  $security=[Security.AccessControl.DirectorySecurity]::new()\n  $security.SetOwner($uid)\n  $security.SetAccessRuleProtection($true,$false)\n  $rule=[Security.AccessControl.FileSystemAccessRule]::new($uid,\n    [Security.AccessControl.FileSystemRights]::FullControl,\n    ([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit),\n    [Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)\n  $security.AddAccessRule($rule)\n  [void][IO.Directory]::CreateDirectory($path,$security)\n  Assert-OwnerAcl $path\n}\nfunction Assert-NoReparseTree([string]$root){\n  $queue=[Collections.Generic.Queue[string]]::new()\n  $queue.Enqueue($root)\n  $n=0\n  while($queue.Count-gt 0){\n    $dir=$queue.Dequeue()\n    foreach($item in [IO.Directory]::EnumerateFileSystemEntries($dir)){\n      if(++$n-gt 100000){throw 'Cleanup bound exceeded'}\n      $attrs=[IO.File]::GetAttributes($item)\n      if($attrs-band $Reparse){throw 'Reparse entry'}\n      if($attrs-band [IO.FileAttributes]::Directory){$queue.Enqueue($item)}\n    }\n  }\n}\n$root=[IO.Path]::GetFullPath([string]$arg.root)\nAssert-OwnerAcl $root\nif($arg.op-eq 'verify'){Write-Output 'OK'; exit 0}\nif($arg.id-notmatch '^aivexus-copilot-[a-f0-9-]{36}
const isWinPath=value=>typeof value==='string' && /^[A-Za-z]:\\[^\x00-\x1f<>:"|?*]+$/.test(value);
const samePath=(a,b)=>a.toLowerCase()===b.toLowerCase();
function cleanEnvironment(env){
  return !Object.keys(env).some(key=>{
    const n=key.toUpperCase();
    return Boolean(env[key]) && (
      /^(?:GH|GITHUB|COPILOT|AIVEXUS_COPILOT)_(?:.*_)?(?:TOKEN|PAT|API_KEY)$/.test(n) ||
      n.startsWith('COPILOT_') || n==='GH_HOST' ||
      n==='GITHUB_COPILOT_PROMPT_MODE_EXTENSIONS' || n==='NODE_OPTIONS' || n==='NODE_PATH' ||
      n==='LD_PRELOAD' || n.startsWith('DYLD_')
    );
  });
}
/** Native pinned package import and exact x64 artifact presence; no process launch. */
export async function inspectWindowsInstalledSdk(){
  if(process.platform!=='win32' || process.arch!=='x64')throw new Error('Windows x64 required');
  const root=fileURLToPath(packageLocation);
  const actualRoot=await realpath(root);
  if(!samePath(path.resolve(root),path.resolve(actualRoot)))throw new Error('Windows platform package must be local');
  const pkg=JSON.parse(await readFile(path.join(root,'package.json'),'utf8'));
  const lock=JSON.parse(await readFile(new URL('./package-lock.json',import.meta.url),'utf8'));
  const pinned=lock.packages?.['node_modules/@microsoft/copilot-sdk-win32-x64'];
  if(pkg.name!=='@microsoft/copilot-sdk-win32-x64' || pkg.version!=='2.0.16' ||
     pinned?.version!=='2.0.16' || !/^sha512-[A-Za-z0-9+/=]+$/.test(pinned.integrity??''))
    throw new Error('Windows platform package pin mismatch');
  for(const name of ['copilot-runtime.exe','runtime.node']){
    const file=path.join(root,'prebuilds','win32-x64',name);
    const resolved=await realpath(file);
    const info=await stat(file);
    if(!samePath(path.resolve(file),path.resolve(resolved)) || !info.isFile() || info.size<=0)
      throw new Error('Windows platform runtime artifact unavailable');
  }
  return inspectInstalledSdk();
}
async function runAcl({systemRoot,root,op,id}){
  if(!['verify','create','remove'].includes(op) || (op!=='verify' &&
    !/^aivexus-copilot-[a-f0-9-]{36}$/.test(id??'')))throw new Error('Invalid ACL operation');
  const root64=Buffer.from(root,'utf8').toString('base64');
  const code=Buffer.from(ACL_SCRIPT.replace('__ROOT64__',root64).replace('__OP__',op)
    .replace('__ID__',id??''),'utf16le').toString('base64');
  const exe=path.join(systemRoot,'System32','WindowsPowerShell','v1.0','powershell.exe');
  const modules=path.join(systemRoot,'System32','WindowsPowerShell','v1.0','Modules');
  // The trusted fixed ACL helper is not the Copilot runtime. Regular Windows
  // profile paths keep PowerShell's own system initialization functional.
  // Never copy credential variables. Copilot still receives only owned paths.
  const env={SystemRoot:systemRoot,WINDIR:systemRoot,PATH:path.join(systemRoot,'System32'),PSModulePath:modules};
  for(const key of ['USERPROFILE','APPDATA','LOCALAPPDATA','TEMP','TMP','HOMEDRIVE','HOMEPATH','COMSPEC','PATHEXT'])
    if(typeof process.env[key]==='string')env[key]=process.env[key];
  try{
    const {stdout}=await exec(exe,['-NoLogo','-NoProfile','-NonInteractive','-EncodedCommand',code],
      {windowsHide:true,timeout:8000,maxBuffer:16384,env});
    if(stdout.trim()!=='OK')throw new Error('ACL response');
  }catch(error){
    const reason=error?.killed===true || error?.code==='ETIMEDOUT'?'timeout':
      error?.message==='ACL response'?'response':'rejected';
    throw new Error('Windows owner ACL operation unverified ('+reason+')');
  }
}
/** Dedicated developer-only native Windows dependency adapter. No existing ACL
 * is modified. Caller must provision a fresh current-user-only root outside
 * shared folders, then explicitly enable. CI tests use a synthetic root.
 * The upstream owner/budget contract remains necessary before provider calls.
 */
export async function createWindowsSdkDependencies({enabled=false,isolationRoot,
  loadSdk=inspectWindowsInstalledSdk}={}){
  if(enabled!==true)throw new Error('SDK host disabled');
  if(process.platform!=='win32'||process.arch!=='x64'||!cleanEnvironment(process.env))
    throw new Error('Dedicated clean Windows x64 process required');
  const systemRoot=process.env.SystemRoot;
  if(!isWinPath(systemRoot)||!isWinPath(isolationRoot)||
     !samePath(path.resolve(isolationRoot),isolationRoot) ||
     path.parse(isolationRoot).root===isolationRoot)
    throw new Error('Dedicated absolute local Windows root required');
  const root=await realpath(isolationRoot);
  if(!samePath(root,isolationRoot))throw new Error('Root resolution mismatch');
  await runAcl({root,systemRoot,op:'verify'});
  const allocated=new Map();
  return {
    loadSdk:async()=>{
      if(!cleanEnvironment(process.env))throw new Error('Dedicated clean Windows process required');
      const loaded=await loadSdk();
      const original=loaded?.sdk?.RuntimeConnection;
      if(typeof original?.forSpawnedStdio!=='function')throw new Error('SDK runtime interface unavailable');
      const runtime=Object.freeze({forSpawnedStdio(options){
        const owner=[...allocated.values()].find(x=>x.work===options?.workingDirectory &&
          x.state===options?.baseDirectory);
        if(!owner)throw new Error('SDK runtime directory not owned');
        return original.forSpawnedStdio({...options,env:{
          SystemRoot:systemRoot,WINDIR:systemRoot,PATH:path.join(systemRoot,'System32'),
          USERPROFILE:owner.state,HOME:owner.state,LOCALAPPDATA:owner.state,APPDATA:owner.state,
          TEMP:owner.state,TMP:owner.state,
          COPILOT_TELEMETRY_DISABLED:'true',COPILOT_AUTO_UPDATE:'false',
        }});
      }});
      return {...loaded,sdk:{...loaded.sdk,RuntimeConnection:runtime}};
    },
    async createIsolatedDirectory(){
      const id='aivexus-copilot-'+randomUUID();
      const own=path.join(root,id);
      if(!samePath(path.dirname(own),root))throw new Error('Invalid scope');
      await runAcl({root,systemRoot,op:'create',id});
      const result=Object.freeze({id,work:path.join(own,'work'),state:path.join(own,'state')});
      allocated.set(id,result);
      return result;
    },
    async removeIsolatedDirectory(value){
      if(allocated.get(value?.id)!==value)throw new Error('Unowned directory');
      await runAcl({root,systemRoot,op:'remove',id:value.id});
      allocated.delete(value.id);
    },
  };
}
){throw 'Invalid owned directory identifier'}\n$own=[IO.Path]::Combine($root,[string]$arg.id)\nif([IO.Path]::GetDirectoryName($own)-ne $root){throw 'Invalid scope'}\nswitch($arg.op){\n  'create' {\n    $created=$false\n    try {\n      New-OwnerDirectory $own\n      $created=$true\n      New-OwnerDirectory ([IO.Path]::Combine($own,'work'))\n      New-OwnerDirectory ([IO.Path]::Combine($own,'state'))\n    } catch {\n      if($created){\n        Assert-OwnerAcl $own\n        Assert-NoReparseTree $own\n        [IO.Directory]::Delete($own,$true)\n      }\n      throw\n    }\n  }\n  'remove' {\n    Assert-OwnerAcl $own\n    Assert-NoReparseTree $own\n    [IO.Directory]::Delete($own,$true)\n    if([IO.Directory]::Exists($own) -or [IO.File]::Exists($own)){throw 'Cleanup unverified'}\n  }\n  default {throw 'Unsupported operation'}\n}\nWrite-Output 'OK'\n";

const isWinPath=value=>typeof value==='string' && /^[A-Za-z]:\\[^\x00-\x1f<>:"|?*]+$/.test(value);
const samePath=(a,b)=>a.toLowerCase()===b.toLowerCase();
function cleanEnvironment(env){
  return !Object.keys(env).some(key=>{
    const n=key.toUpperCase();
    return Boolean(env[key]) && (
      /^(?:GH|GITHUB|COPILOT|AIVEXUS_COPILOT)_(?:.*_)?(?:TOKEN|PAT|API_KEY)$/.test(n) ||
      n.startsWith('COPILOT_') || n==='GH_HOST' ||
      n==='GITHUB_COPILOT_PROMPT_MODE_EXTENSIONS' || n==='NODE_OPTIONS' || n==='NODE_PATH' ||
      n==='LD_PRELOAD' || n.startsWith('DYLD_')
    );
  });
}
/** Native pinned package import and exact x64 artifact presence; no process launch. */
export async function inspectWindowsInstalledSdk(){
  if(process.platform!=='win32' || process.arch!=='x64')throw new Error('Windows x64 required');
  const root=fileURLToPath(packageLocation);
  const actualRoot=await realpath(root);
  if(!samePath(path.resolve(root),path.resolve(actualRoot)))throw new Error('Windows platform package must be local');
  const pkg=JSON.parse(await readFile(path.join(root,'package.json'),'utf8'));
  const lock=JSON.parse(await readFile(new URL('./package-lock.json',import.meta.url),'utf8'));
  const pinned=lock.packages?.['node_modules/@microsoft/copilot-sdk-win32-x64'];
  if(pkg.name!=='@microsoft/copilot-sdk-win32-x64' || pkg.version!=='2.0.16' ||
     pinned?.version!=='2.0.16' || !/^sha512-[A-Za-z0-9+/=]+$/.test(pinned.integrity??''))
    throw new Error('Windows platform package pin mismatch');
  for(const name of ['copilot-runtime.exe','runtime.node']){
    const file=path.join(root,'prebuilds','win32-x64',name);
    const resolved=await realpath(file);
    const info=await stat(file);
    if(!samePath(path.resolve(file),path.resolve(resolved)) || !info.isFile() || info.size<=0)
      throw new Error('Windows platform runtime artifact unavailable');
  }
  return inspectInstalledSdk();
}
async function runAcl({systemRoot,root,op,id}){
  const payload=Buffer.from(JSON.stringify({root,op,id}),'utf8').toString('base64');
  const code=Buffer.from(ACL_SCRIPT.replace('__PAYLOAD__',payload),'utf16le').toString('base64');
  const exe=path.join(systemRoot,'System32','WindowsPowerShell','v1.0','powershell.exe');
  const modules=path.join(systemRoot,'System32','WindowsPowerShell','v1.0','Modules');
  try{
    const {stdout}=await exec(exe,['-NoLogo','-NoProfile','-NonInteractive','-EncodedCommand',code],
      {windowsHide:true,timeout:8000,maxBuffer:16384,env:{SystemRoot:systemRoot,WINDIR:systemRoot,
        PATH:path.join(systemRoot,'System32'),PSModulePath:modules}});
    if(stdout.trim()!=='OK')throw new Error('ACL response');
  }catch{throw new Error('Windows owner ACL operation unverified');}
}
/** Dedicated developer-only native Windows dependency adapter. No existing ACL
 * is modified. Caller must provision a fresh current-user-only root outside
 * shared folders, then explicitly enable. CI tests use a synthetic root.
 * The upstream owner/budget contract remains necessary before provider calls.
 */
export async function createWindowsSdkDependencies({enabled=false,isolationRoot,
  loadSdk=inspectWindowsInstalledSdk}={}){
  if(enabled!==true)throw new Error('SDK host disabled');
  if(process.platform!=='win32'||process.arch!=='x64'||!cleanEnvironment(process.env))
    throw new Error('Dedicated clean Windows x64 process required');
  const systemRoot=process.env.SystemRoot;
  if(!isWinPath(systemRoot)||!isWinPath(isolationRoot)||
     !samePath(path.resolve(isolationRoot),isolationRoot) ||
     path.parse(isolationRoot).root===isolationRoot)
    throw new Error('Dedicated absolute local Windows root required');
  const root=await realpath(isolationRoot);
  if(!samePath(root,isolationRoot))throw new Error('Root resolution mismatch');
  await runAcl({root,systemRoot,op:'verify'});
  const allocated=new Map();
  return {
    loadSdk:async()=>{
      if(!cleanEnvironment(process.env))throw new Error('Dedicated clean Windows process required');
      const loaded=await loadSdk();
      const original=loaded?.sdk?.RuntimeConnection;
      if(typeof original?.forSpawnedStdio!=='function')throw new Error('SDK runtime interface unavailable');
      const runtime=Object.freeze({forSpawnedStdio(options){
        const owner=[...allocated.values()].find(x=>x.work===options?.workingDirectory &&
          x.state===options?.baseDirectory);
        if(!owner)throw new Error('SDK runtime directory not owned');
        return original.forSpawnedStdio({...options,env:{
          SystemRoot:systemRoot,WINDIR:systemRoot,PATH:path.join(systemRoot,'System32'),
          USERPROFILE:owner.state,HOME:owner.state,LOCALAPPDATA:owner.state,APPDATA:owner.state,
          TEMP:owner.state,TMP:owner.state,
          COPILOT_TELEMETRY_DISABLED:'true',COPILOT_AUTO_UPDATE:'false',
        }});
      }});
      return {...loaded,sdk:{...loaded.sdk,RuntimeConnection:runtime}};
    },
    async createIsolatedDirectory(){
      const id='aivexus-copilot-'+randomUUID();
      const own=path.join(root,id);
      if(!samePath(path.dirname(own),root))throw new Error('Invalid scope');
      await runAcl({root,systemRoot,op:'create',id});
      const result=Object.freeze({id,work:path.join(own,'work'),state:path.join(own,'state')});
      allocated.set(id,result);
      return result;
    },
    async removeIsolatedDirectory(value){
      if(allocated.get(value?.id)!==value)throw new Error('Unowned directory');
      await runAcl({root,systemRoot,op:'remove',id:value.id});
      allocated.delete(value.id);
    },
  };
}
