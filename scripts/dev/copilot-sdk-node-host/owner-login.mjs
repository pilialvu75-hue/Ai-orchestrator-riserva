import { randomBytes, createHash, timingSafeEqual } from 'node:crypto';
const random = () => randomBytes(32).toString('base64url');
const hash = value => createHash('sha256').update(value).digest('hex');
const isOpaque = value => typeof value === 'string' && /^[A-Za-z0-9_-]{43}$/.test(value);
const isNumericId = value => typeof value === 'string' && /^[1-9][0-9]{0,19}$/.test(value);
const isToken = value => typeof value === 'string' && /^gh[ou]_[A-Za-z0-9_]{12,4096}$/.test(value);
const sameSecret = (a,b) => isOpaque(a) && isOpaque(b) && timingSafeEqual(Buffer.from(a),Buffer.from(b));
const sidTTL = 15*60*1000;
const oauthTTL = 5*60*1000;

/** Trusted local owner controller; no network token exchange or token store
 * implementation. exchangeAndVerifyUser must implement GitHub's official
 * confidential OAuth code exchange and GET /user for the obtained token.
 * The controller never returns the GitHub token to a caller/phone.
 * State and verifier are one-use; no automatic sign-in or fallback.
 */
export function createOwnerLogin({
  enabled=false, ownerId, clientId, redirectUri, exchangeAndVerifyUser,
  requestExpiringGitHubApp=false,
  now=()=>Date.now(),
}={}) {
  let pending=null, authenticated=null, session=null, exchanging=false, generation=0;
  const valid=enabled===true && isNumericId(ownerId) &&
    typeof clientId==='string' && /^[A-Za-z0-9_]{1,128}$/.test(clientId) &&
    typeof redirectUri==='string' &&
    /^http:\/\/127\.0\.0\.1:[1-9][0-9]{0,4}\/oauth\/callback$/.test(redirectUri) &&
    (()=>{try{return Number(new URL(redirectUri).port)>=1024 && Number(new URL(redirectUri).port)<=65535;}catch{return false;}})() &&
    typeof exchangeAndVerifyUser==='function';
  function revoke() {generation++;pending=null;authenticated=null;session=null;}
  function begin() {
    if(!valid || exchanging) return {status:'disabled'};
    revoke();
    const state=random(), verifier=random();
    pending={state,verifier,expiresAt:now()+oauthTTL};
    const url=new URL('https://github.com/login/oauth/authorize');
    url.search=new URLSearchParams({client_id:clientId,redirect_uri:redirectUri,
      state,code_challenge:createHash('sha256').update(verifier).digest('base64url'),
      code_challenge_method:'S256', ...(requestExpiringGitHubApp===true?{scope:'offline_access',allow_signup:'false'}:{})}).toString();
    return {status:'authorization_started',url:url.toString()};
  }
  async function callback({state,code}={}) {
    if(!valid || exchanging || !pending || pending.expiresAt<=now() ||
       !sameSecret(state,pending.state) ||
       typeof code!=='string' || !/^[A-Za-z0-9_-]{1,2048}$/.test(code))
      return {status:'authorization_required'};
    const attempt=pending, epoch=generation;
    pending=null;exchanging=true;
    try {
      const result=await exchangeAndVerifyUser({code,codeVerifier:attempt.verifier,redirectUri});
      if(!isNumericId(result?.ownerId) || result.ownerId!==ownerId ||
        !isToken(result.accessToken) || (requestExpiringGitHubApp===true && !result.accessToken.startsWith('ghu_')) || result.source!=='official-github-user-oauth' ||
        !Number.isSafeInteger(result.expiresAt) || result.expiresAt<=now() ||
        now()>=attempt.expiresAt || epoch!==generation) return {status:'authorization_required'};
      authenticated={ownerId,source:result.source,accessToken:result.accessToken,
        expiresAt:Math.min(result.expiresAt,now()+sidTTL)};
      return {status:'owner_authenticated'};
    } catch {return {status:'authorization_required'};}
    finally {exchanging=false;}
  }
  // For a trusted local owner UI only. Never expose as an HTTP action.
  function issueAndroidSession() {
    if(!authenticated || authenticated.expiresAt<=now()) return {status:'authorization_required'};
    const proof=random();
    session={digest:hash(proof),ownerId,sessionId:random(),audience:'aivexus-copilot',
      expiresAt:authenticated.expiresAt};
    return {status:'paired',proof,expiresAt:session.expiresAt};
  }
  async function verifyAppSession(proof) {
    if(!isOpaque(proof) || !session || session.expiresAt<=now() ||
       !timingSafeEqual(Buffer.from(hash(proof)),Buffer.from(session.digest)) || !authenticated ||
       authenticated.expiresAt<=now()) return null;
    const {digest,...ctx}=session;
    return ctx;
  }
  async function getAuthorizedOAuth(ctx) {
    if(!session || !authenticated || authenticated.expiresAt<=now() ||
       session.expiresAt<=now() || ctx?.ownerId!==ownerId ||
       ctx?.sessionId!==session.sessionId || ctx?.expiresAt!==session.expiresAt) return null;
    return {...authenticated,sessionId:session.sessionId};
  }
  return {begin,callback,issueAndroidSession,verifyAppSession,getAuthorizedOAuth,revoke};
}
