// Source-only D1 cooldown transaction. No endpoint, credentials or provider call.
// The caller must pass a verified identity and a server-classified outcome from
// its exact authorized route plan. This module is NOT an HTTP authorization gate.
const CATALOG = Object.freeze(['copilot','gemini','nvidia-kimi','nvidia-nemotron',
  'openrouter-nemotron','openrouter-particle','openrouter-flint',
  'groq-gpt-oss-120b','groq-qwen-27b','groq-gpt-oss-20b']);
const SHA256 = /^[a-f0-9]{64}$/;
export class CooldownRejected extends Error {
  constructor() {super('cooldown operation rejected');}
}
function require(ok) { if (!ok) throw new CooldownRejected(); }
const safeTime = t => Number.isSafeInteger(t) && t>0 && t<=253402297199;

// One D1 batch, ordered atomic SQL statements; no explicit BEGIN on D1.
const CLOCK = `UPDATE ai_coder_cooldown_clock SET watermark=?1 WHERE id=1`;
const PRUNE_RECEIPTS = `DELETE FROM ai_coder_cooldown_receipts
WHERE token_expires<=?1 AND EXISTS(SELECT 1 FROM ai_coder_cooldown_clock WHERE id=1)`;
const PRUNE_COOLDOWNS = `DELETE FROM ai_coder_provider_cooldowns
WHERE expires<=?1 AND EXISTS(SELECT 1 FROM ai_coder_cooldown_clock WHERE id=1)`;
const INSERT_RECEIPT = `INSERT INTO ai_coder_cooldown_receipts
(digest,provider,status,ttl,observed,token_expires)
SELECT ?1,?2,?3,?4,?5,?6 FROM ai_coder_cooldown_clock WHERE id=1 AND watermark=?5
ON CONFLICT(digest) DO NOTHING`;
const READ_RECEIPT = `SELECT provider,status,ttl,observed,token_expires FROM ai_coder_cooldown_receipts WHERE digest=?1`;
const READ_COOLDOWN = `SELECT provider,status,observed,expires FROM ai_coder_provider_cooldowns WHERE provider=?1`;
const READ_CLOCK = `SELECT watermark FROM ai_coder_cooldown_clock WHERE id=1`;

export function createD1CooldownOperation({db, allowedProviders, nowSeconds = () => Math.floor(Date.now()/1000)} = {}) {
  require(db && typeof db.prepare==='function' && typeof db.batch==='function' &&
    Array.isArray(allowedProviders) && allowedProviders.length>0 &&
    allowedProviders.length===new Set(allowedProviders).size &&
    allowedProviders.every(p=>CATALOG.includes(p)) && typeof nowSeconds==='function');
  const allowed = new Set(allowedProviders);
  let terminal=false;
  async function apply({identity, provider, status, retryAfter} = {}) {
    require(!terminal && allowed.has(provider));
    if (status==='refused') {
      terminal=true;
      throw new CooldownRejected(); // policy denial must never permit fallback
    }
    try {
      const now=nowSeconds();
      require(safeTime(now) && identity?.ok===true && typeof identity.receiptDigest==='string' &&
        SHA256.test(identity.receiptDigest) && Number.isSafeInteger(identity.tokenExpires) &&
        identity.tokenExpires>now && identity.tokenExpires-now<=600 &&
        ['ready','rate_limited','temporary'].includes(status) &&
        (retryAfter===undefined || Number.isSafeInteger(retryAfter)) &&
        (status!=='ready' || retryAfter===undefined));
      const minimum=status==='rate_limited'?300:60;
      const ttl=status==='ready'?0:Math.min(3600,Math.max(minimum,retryAfter??minimum));
      // Require fresh primary where the Sessions API is available. The write
      // batch is executed on the primary; the read results are part of it.
      const source=typeof db.withSession==='function'?db.withSession('first-primary'):db;
      require(typeof source.prepare==='function' && typeof source.batch==='function');
      const bind=(sql,...args)=>source.prepare(sql).bind(...args);
      const results=await source.batch([
        bind(CLOCK,now),bind(PRUNE_RECEIPTS,now),bind(PRUNE_COOLDOWNS,now),
        bind(INSERT_RECEIPT,identity.receiptDigest,provider,status,ttl,now,identity.tokenExpires),
        bind(READ_RECEIPT,identity.receiptDigest),bind(READ_COOLDOWN,provider),bind(READ_CLOCK),
      ]);
      require(Array.isArray(results) && results.length===7 && results.every(r=>r?.success===true));
      const [,, ,insert,receipt,availability,clock]=results;
      require(clock.results?.length===1 && clock.results[0].watermark===now &&
        receipt.results?.length===1 && availability.results?.length<=1 &&
        Number.isSafeInteger(insert.meta?.changes) && insert.meta.changes>=0);
      const old=receipt.results[0];
      require(old.provider===provider && old.status===status && old.ttl===ttl &&
        old.token_expires===identity.tokenExpires && safeTime(old.observed) && old.observed<=now);
      let eligible=true;
      for(const row of availability.results) {
        const min=row.status==='rate_limited'?300:row.status==='temporary'?60:0;
        require(min>0 && row.provider===provider && safeTime(row.observed) &&
          row.observed<=now && Number.isSafeInteger(row.expires) &&
          row.expires>now && row.expires-row.observed>=min && row.expires-row.observed<=3600);
        eligible=false;
      }
      // A replay NEVER authorizes another operation; return no admission on it.
      const replay=insert.meta.changes===0;
      return {eligible:!replay && eligible,replay};
    } catch (_) {
      terminal=true;
      throw new CooldownRejected();
    }
  }
  return Object.freeze({apply});
}
