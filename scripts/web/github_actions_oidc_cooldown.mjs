// Offline-only GitHub Actions OIDC verifier. No fetch, endpoint, Access policy,
// token acquisition, production configuration or credential in this module.
export const ISSUER = 'https://token.actions.githubusercontent.com';
export const AUDIENCE = 'aivexus-ai-coder-cooldown-v1';
const REPO = 'pilialvu75-hue/AIVEXUS-AI-Coder-Pilot';
const OWNER_ID = '277179741';
const REPO_ID = '1508533537';
const SHA = /^[a-f0-9]{40}$/;
const SUBJECT = 'repo:pilialvu75-hue@277179741/AIVEXUS-AI-Coder-Pilot@1508533537:ref:refs/heads/main';
const ROUTE_PREFIX = REPO + '/.github/workflows/';
const B64 = /^[A-Za-z0-9_-]+$/;
const MAX_TTL = 600;
const bad = () => ({ok: false});

function bytes(segment, cap) {
  if (typeof segment !== 'string' || !B64.test(segment) ||
      segment.length > Math.ceil(cap * 4 / 3) || segment.length % 4 === 1) throw Error();
  const raw = Uint8Array.from(atob(segment.replace(/-/g,'+').replace(/_/g,'/')), x => x.charCodeAt(0));
  if (raw.length > cap) throw Error();
  return raw;
}
function object(segment) {
  const x = JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes(segment,8192)));
  if (!x || typeof x !== 'object' || Array.isArray(x)) throw Error();
  return x;
}
function matchWorkflow(config) {
  // Trusted server configuration, never supplied in a request.
  return config && typeof config.callerSha === 'string' && typeof config.calledSha === 'string' &&
    SHA.test(config.callerSha) && SHA.test(config.calledSha) &&
    typeof config.callerName === 'string' && /^[a-z0-9-]+\.yml$/.test(config.callerName) &&
    typeof config.calledName === 'string' && /^[a-z0-9-]+\.yml$/.test(config.calledName);
}
function atTime(value) {
  return Number.isSafeInteger(value) && value > 0;
}
function isKey(jwk, kid) {
  return jwk && jwk.kid === kid && jwk.kty === 'RSA' &&
    (jwk.alg === undefined || jwk.alg === 'RS256') &&
    (jwk.use === undefined || jwk.use === 'sig') &&
    (jwk.key_ops === undefined || (Array.isArray(jwk.key_ops) && jwk.key_ops.includes('verify'))) &&
    bytes(jwk.n,1024).length >= 256 && bytes(jwk.e,8).length > 0;
}

/** Pure signed-claim verifier. JWKS must be fetched by a future broker from
 * GitHub's pinned discovery/JWKS endpoint; never trust a token-supplied URL.
 * Success returns one-use receipt and stable run digests plus expiry, not raw claims.
 * The D1 operation must enforce receipt consumption atomically. */
export async function verifyGithubCooldownIdentity({token, config, jwks, nowSeconds = Math.floor(Date.now()/1000)} = {}) {
  try {
    if (!matchWorkflow(config) || !atTime(nowSeconds) || typeof token !== 'string' || token.length > 20000)
      return bad();
    const parts = token.split('.');
    if (parts.length !== 3) return bad();
    const [header, claims] = [object(parts[0]),object(parts[1])];
    if (header.alg !== 'RS256' || (header.typ !== undefined && header.typ !== 'JWT') ||
        typeof header.kid !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(header.kid) ||
        Object.keys(header).some(k => !['alg','typ','kid','x5t','x5t#S256'].includes(k)))
      return bad();
    if (claims.iss !== ISSUER || claims.aud !== AUDIENCE || claims.sub !== SUBJECT ||
        claims.repository !== REPO || claims.repository_id !== REPO_ID ||
        claims.repository_owner_id !== OWNER_ID || claims.actor_id !== OWNER_ID ||
        claims.repository_visibility !== 'public' || claims.event_name !== 'workflow_dispatch' ||
        claims.ref !== 'refs/heads/main' || claims.ref_type !== 'branch' ||
        claims.runner_environment !== 'github-hosted' || claims.run_attempt !== '1' ||
        claims.workflow_ref !== ROUTE_PREFIX+config.callerName+'@refs/heads/main' ||
        claims.workflow_sha !== config.callerSha || claims.sha !== config.callerSha ||
        claims.job_workflow_ref !== ROUTE_PREFIX+config.calledName+'@'+config.calledSha ||
        claims.job_workflow_sha !== config.calledSha ||
        typeof claims.run_id !== 'string' || !/^[1-9][0-9]{0,19}$/.test(claims.run_id) ||
        typeof claims.jti !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(claims.jti) ||
        !atTime(claims.iat) || !atTime(claims.nbf) || !atTime(claims.exp) ||
        claims.iat > nowSeconds || claims.nbf > nowSeconds || claims.nbf > claims.exp ||
        claims.exp <= nowSeconds || claims.exp-claims.iat > MAX_TTL || claims.exp <= claims.iat)
      return bad();
    if (!jwks || !Array.isArray(jwks.keys) || jwks.keys.length > 64) return bad();
    const keys = jwks.keys.filter(k=>k?.kid===header.kid);
    if (keys.length!==1 || !isKey(keys[0],header.kid)) return bad();
    const pub = await crypto.subtle.importKey('jwk',{kty:'RSA',n:keys[0].n,e:keys[0].e,
      alg:'RS256',ext:true,key_ops:['verify']}, {name:'RSASSA-PKCS1-v1_5',hash:'SHA-256'},false,['verify']);
    if (!await crypto.subtle.verify('RSASSA-PKCS1-v1_5',pub,bytes(parts[2],1024),
      new TextEncoder().encode(parts[0]+'.'+parts[1]))) return bad();
    const digest=async value=>Array.from(new Uint8Array(await crypto.subtle.digest(
      'SHA-256',new TextEncoder().encode(value))),b=>b.toString(16).padStart(2,'0')).join('');
    return {ok:true, receiptDigest:await digest(ISSUER+'\n'+claims.jti),
      runDigest:await digest(ISSUER+'\n'+REPO_ID+'\n'+claims.run_id+'\n'+claims.run_attempt),
      tokenExpires:claims.exp};
  } catch (_) { return bad(); }
}
