import { createHash } from 'node:crypto';

const EXCHANGE='https://github.com/login/oauth/access_token';
const USER='https://api.github.com/user';
const TTL=5*60*1000;
const MAX_BODY=64*1024;
const MAX_CODES=128;
const opaque=value=>typeof value==='string' && /^[A-Za-z0-9_-]{43}$/.test(value);
const id=value=>typeof value==='string' && /^[1-9][0-9]{0,15}$/.test(value) && Number.isSafeInteger(Number(value));
const callback=value=>{
  if(typeof value!=='string' || !/^http:\/\/127\.0\.0\.1:[1-9][0-9]{0,4}\/oauth\/callback$/.test(value))return false;
  try{const u=new URL(value);return Number(u.port)>=1024&&Number(u.port)<=65535&&u.toString()===value;}catch{return false;}
};

async function readJson(response, endpoint, controller) {
  if(response?.status!==200 || response.redirected!==false || response.url!==endpoint ||
     !/^application\/(?:json|vnd\.github\+json)(?:\s*;|$)/i.test(response.headers?.get('content-type')??''))
    throw new Error('Rejected response');
  const length=response.headers.get('content-length');
  if(length!==null && (!/^\d+$/.test(length)||Number(length)>MAX_BODY)) throw new Error('Rejected length');
  const reader=response.body?.getReader();
  if(!reader)throw new Error('Missing stream');
  const parts=[];let total=0;
  try{
    while(true){
      const {value,done}=await reader.read();
      if(done)break;
      if(!(value instanceof Uint8Array))throw new Error('Invalid stream');
      total+=value.byteLength;
      if(total>MAX_BODY)throw new Error('Response too large');
      parts.push(value);
    }
    const data=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(Buffer.concat(parts,total)));
    if(!data || typeof data!=='object' || Array.isArray(data))throw new Error('Invalid JSON');
    return data;
  }catch(error){controller.abort();throw error;}
  finally{reader.releaseLock();}
}

/** Official confidential GitHub App web OAuth flow, disabled by default.
 * Only a trusted local owner host supplies the registered App secret getter.
 * No ambient credentials, refresh, automatic login, token persistence, or
 * provider inference. The callback never logs raw server responses.
 */
export function createGitHubAppOwnerExchange({
  enabled=false, ownerId, clientId, redirectUri, getClientSecret,
  fetchImpl=globalThis.fetch, deadlineMs=12000, now=()=>Date.now(),
}={}) {
  const valid=enabled===true && id(ownerId) &&
    typeof clientId==='string'&&/^[A-Za-z0-9_]{1,128}$/.test(clientId) &&
    callback(redirectUri) && typeof getClientSecret==='function' &&
    typeof fetchImpl==='function' && Number.isSafeInteger(deadlineMs)&&deadlineMs>=10&&deadlineMs<=30000;
  const consumed=new Map();
  return async request=>{
    if(!valid || request?.redirectUri!==redirectUri || !opaque(request?.codeVerifier) ||
       typeof request.code!=='string'||!/^[A-Za-z0-9_-]{1,2048}$/.test(request.code))return null;
    const code=request.code, codeVerifier=request.codeVerifier;
    const began=now();
    if(!Number.isSafeInteger(began)||began<0||began>Number.MAX_SAFE_INTEGER-28800000)return null;
    for(const [key,expiry] of consumed)if(expiry<=began)consumed.delete(key);
    const digest=createHash('sha256').update(code).digest('hex');
    if(consumed.has(digest)||consumed.size>=MAX_CODES)return null;
    // Reserve BEFORE any await. An ambiguous exchange is never retried.
    consumed.set(digest,began+TTL);
    const controller=new AbortController();
    let timer;
    try{
      return await Promise.race([
        (async()=>{
          const secret=await getClientSecret();
          if(controller.signal.aborted || typeof secret!=='string' ||
             !/^[A-Za-z0-9_-]{16,512}$/.test(secret))return null;
          const tokenResponse=await fetchImpl(EXCHANGE,{
            method:'POST',headers:{Accept:'application/json','Content-Type':'application/x-www-form-urlencoded'},
            body:new URLSearchParams({client_id:clientId,client_secret:secret,code,
              redirect_uri:redirectUri,code_verifier:codeVerifier}),
            redirect:'error',cache:'no-store',credentials:'omit',signal:controller.signal,
          });
          if(controller.signal.aborted)return null;
          const token=await readJson(tokenResponse,EXCHANGE,controller);
          if(controller.signal.aborted || token.error!==undefined || token.token_type!=='bearer' ||
             token.scope!=='' || typeof token.access_token!=='string' || !/^ghu_[A-Za-z0-9_]{12,4096}$/.test(token.access_token??'') ||
             token.expires_in!==28800)return null;
          // Official GitHub App expiring token; refresh token is never kept or used.
          const userResponse=await fetchImpl(USER,{
            method:'GET',headers:{Accept:'application/vnd.github+json',
              Authorization:'Bearer '+token.access_token,'X-GitHub-Api-Version':'2026-03-10'},
            redirect:'error',cache:'no-store',credentials:'omit',signal:controller.signal,
          });
          if(controller.signal.aborted)return null;
          const user=await readJson(userResponse,USER,controller);
          if(controller.signal.aborted||user.error!==undefined||
             !Number.isSafeInteger(user.id)||String(user.id)!==ownerId||
             now()>=began+TTL)return null;
          return {ownerId,source:'official-github-user-oauth',accessToken:token.access_token,
            expiresAt:began+token.expires_in*1000};
        })(),
        new Promise(resolve=>{timer=setTimeout(()=>{controller.abort();resolve(null);},deadlineMs);}),
      ]);
    }catch{return null;}
    finally{clearTimeout(timer);controller.abort();}
  };
}
