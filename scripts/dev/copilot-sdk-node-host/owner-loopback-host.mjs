import { createServer } from 'node:http';
import { createCopilotBackendContract } from '../copilot_sdk_backend_contract.mjs';
import { createPinnedCopilotSdkHost } from '../copilot_sdk_backend_host.mjs';
import { createLocalSdkDependencies } from './adapter.mjs';
import { createWindowsSdkDependencies } from './windows-adapter.mjs';
import { createOwnerLogin } from './owner-login.mjs';
import { createGitHubAppOwnerExchange } from './github-owner-oauth.mjs';
import { openOwnerRequestJournal } from './owner-request-journal.mjs';

const MAX_BODY=50000;
const PORT=/^[1-9][0-9]{0,4}$/;
const reply=(status,body)=>({status,body});
const denied=()=>reply(403,{status:'authorization_required'});
const invalid=()=>reply(400,{status:'invalid_request'});
const notFound=()=>reply(404,{status:'not_found'});
const allowed=['catalog','completed','authorization_required','invalid_request','budget_denied',
  'model_unavailable','host_unavailable','not_authenticated','sdk_pin_mismatch',
  'session_isolation_unavailable','session_policy_unverified','invalid_text_reply',
  'timeout','sdk_failed','cleanup_failed','capacity_reached','request_conflict',
  'in_progress','request_replay_unavailable','session_limit_reached','owner_cleanup_unverified','owner_busy','disabled'];

export function createOwnerLoopbackHandler({port,login,contract,enabled=false}={}) {
  if(!PORT.test(String(port)) || Number(port)<1024 || Number(port)>65535) throw new Error('Exact loopback port required');
  const host='127.0.0.1:'+port;
  return async request=>{
    if(enabled!==true) return reply(503,{status:'disabled'});
    const h=request.headers??{};
    if(request.remoteAddress!=='127.0.0.1' || h.host!==host ||
       h.forwarded!==undefined || Object.keys(h).some(k=>k.startsWith('x-forwarded-')) ||
       h.cookie!==undefined) return denied();
    if(typeof request.path!=='string' || request.path.length>5000 ||
       !request.path.startsWith('/') || request.path.startsWith('//')) return invalid();
    const [path]=request.path.split('?');
    if(path==='/oauth/callback' && request.method==='GET'){
      if(h.authorization!==undefined) return denied();
      let p; try{p=new URL(request.path,'http://'+host).searchParams;}catch{return denied();}
      if(p.getAll('state').length!==1 || p.getAll('code').length!==1 ||
         [...p.keys()].some(k=>k!=='state' && k!=='code')) return denied();
      const result=await login.callback({state:p.get('state'),code:p.get('code')});
      return result.status==='owner_authenticated'
        ? reply(200,{status:'owner_authenticated'})
        : denied();
    }
    // Browser origins cannot operate the native app API; no CORS, cookies,
    // pairing exchange, query-string bearer or verbose failure response.
    if(h.origin!==undefined || h['sec-fetch-site']!==undefined ||
       h.referer!==undefined || request.path!==path) return denied();
    const proof=typeof h.authorization==='string' && /^Bearer [A-Za-z0-9_-]{43}$/.test(h.authorization)
      ? h.authorization.slice(7):null;
    if(!proof || !await login.verifyAppSession(proof)) return denied();
    if(request.method!=='POST' || !['/v1/models','/v1/chat'].includes(path)) return notFound();
    if(h['content-type']!=='application/json' || typeof request.body!=='string' ||
       Buffer.byteLength(request.body,'utf8')>MAX_BODY) return invalid();
    let body;
    try{body=JSON.parse(request.body);}catch{return invalid();}
    try {
      let result;
      if(path==='/v1/models'){
        if(!body || typeof body!=='object' || Array.isArray(body) || Object.keys(body).length) return invalid();
        result=await contract.listModels({proof});
      } else result=await contract.completeText({proof,body});
      if(!await login.verifyAppSession(proof)) return denied();
      if(!allowed.includes(result?.status)) return reply(503,{status:'sdk_failed'});
      const code=result.status==='completed'||result.status==='catalog'?200:
        result.status==='authorization_required'?403:
        result.status==='budget_denied'?402:
        result.status==='invalid_request'?400:503;
      return reply(code,result);
    }catch{return reply(503,{status:'sdk_failed'});}
  };
}

/** Compose the pinned SDK with a trusted host owner controller. Does not
 * bind a socket; only a future owner-authorized launch may do that.
 * Real operation remains gated by supplied durable replay/process isolation
 * and verified account budget proof; no built-in provider/auth shortcut.
 */
export async function prepareOwnerLoopbackHost({
  enabled=false, port, ownerId, clientId, exchangeAndVerifyUser, getGitHubAppClientSecret,
  isolationRoot, requestJournalId, authorizeBudget, attestOwnerHost,
}={}) {
  const officialFlow=typeof getGitHubAppClientSecret==='function';
  const injectedFlow=typeof exchangeAndVerifyUser==='function';
  if(enabled!==true || typeof attestOwnerHost!=='function' ||
    typeof authorizeBudget!=='function' || officialFlow===injectedFlow)
    throw new Error('Owner host disabled');
  if(!PORT.test(String(port)) || Number(port)<1024 || Number(port)>65535) throw new Error('Exact loopback port required');
  const attestation=await attestOwnerHost();
  if(attestation?.ownerId!==ownerId || attestation?.durableReplayVerified!==true ||
     attestation?.isolatedProcessVerified!==true || attestation?.noOverageVerified!==true)
    throw new Error('Owner host prerequisites unverified');
  if(typeof requestJournalId!=='string'||!/^[a-f0-9]{64}$/.test(requestJournalId)||
    attestation.requestJournalId!==requestJournalId||attestation.journalRoot!==isolationRoot)
    throw new Error('Exact durable journal attestation required');
  const makeDependencies=process.platform==='win32' ? createWindowsSdkDependencies : createLocalSdkDependencies;
  const deps=await makeDependencies({enabled:true,isolationRoot});
  const redirectUri='http://127.0.0.1:'+port+'/oauth/callback';
  const exchange=officialFlow ? createGitHubAppOwnerExchange({enabled:true,ownerId,clientId,redirectUri,
    getClientSecret:getGitHubAppClientSecret}) : exchangeAndVerifyUser;
  const login=createOwnerLogin({enabled:true,ownerId,clientId,redirectUri,
    exchangeAndVerifyUser:exchange,requestExpiringGitHubApp:officialFlow});
  // Never create a new receipt database during account login or host startup.
  // Use only the previously provisioned owner-bound, durable journal identity.
  const requestJournal=await openOwnerRequestJournal({enabled:true,root:isolationRoot,
    ownerId,journalId:requestJournalId});
  const contract=createCopilotBackendContract({enabled:true,
    verifyAppSession:login.verifyAppSession,getAuthorizedOAuth:login.getAuthorizedOAuth,
    authorizeBudget,requestJournal,sdkHost:createPinnedCopilotSdkHost(deps)});
  const handler=createOwnerLoopbackHandler({enabled:true,port,login,contract});
  // No listen() here. Future entrypoint must restrict to 127.0.0.1; the
  // request handler independently rejects all other addresses/Host headers.
  const server=createServer({requestTimeout:70000,headersTimeout:5000,maxHeaderSize:8192},async(req,res)=>{
    const send=(code,body)=>{
      if(res.writableEnded)return;
      res.writeHead(code,{'content-type':'application/json; charset=utf-8','cache-control':'no-store',
        'x-content-type-options':'nosniff','referrer-policy':'no-referrer'});
      res.end(JSON.stringify(body));
    };
    try{
      let length=0;const chunks=[];
      for await(const chunk of req){
        length+=chunk.length;
        if(length>MAX_BODY){send(413,{status:'invalid_request'});req.destroy();return;}
        chunks.push(chunk);
      }
      const result=await handler({remoteAddress:req.socket.remoteAddress,headers:req.headers,
        method:req.method,path:req.url,body:Buffer.concat(chunks).toString('utf8')});
      send(result.status,result.body);
    } catch {send(400,{status:'invalid_request'});}
  });
  server.once('close',()=>requestJournal.close());
  return {server,login,port,bindAddress:'127.0.0.1'};
}
