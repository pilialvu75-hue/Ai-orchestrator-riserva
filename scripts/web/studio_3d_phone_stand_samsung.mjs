import { qualifyPhoneStandBrief, samsungSpecs } from './studio_3d_phone_stand_brief.mjs';

const MAX_SOURCE_BYTES = 768 * 1024;
const MAX_TTL_MS = 15 * 60 * 1000;
const TIMEOUT_MS = 4000;

function plainCell(html) {
  return html.replace(/<[^>]*>/g, ' ')
    .replace(/&nbsp;|&#160;/g, ' ').replace(/&times;|&#215;/g, '×')
    .trim().replace(/\s+/g, ' ');
}

function parseDimensionCell(value) {
  const match = /^(\d{2,3}(?:[.,]\d+)?)\s*mm\s*[x×]\s*(\d{2,3}(?:[.,]\d+)?)\s*mm\s*[x×]\s*(\d{1,2}(?:[.,]\d+)?)\s*mm$/i.exec(value);
  if (!match) return null;
  const [height, width, depth] = match.slice(1).map(part => Number(part.replace(',', '.')));
  return height >= 130 && height <= 190 && width >= 55 && width <= 175 &&
    depth >= 3 && depth <= 25 ? [height, width, depth] : null;
}

export function parseSamsungFoldComparison(html) {
  if (typeof html !== 'string' || html.length > MAX_SOURCE_BYTES) return null;
  const out = [];
  for (const [table] of html.matchAll(/<table(?:\s[^>]*)?>[\s\S]*?<\/table\s*>/gi)) {
    const rows = [...table.matchAll(/<tr(?:\s[^>]*)?>([\s\S]*?)<\/tr\s*>/gi)].map(([, row]) =>
      [...row.matchAll(/<t[hd](?:\s[^>]*)?>([\s\S]*?)<\/t[hd]\s*>/gi)].map(([, cell]) => plainCell(cell)));
    const headers = rows.filter(row => row.length === 3 && /^Specifications$/i.test(row[0]) &&
      row.slice(1).every(v => /^Galaxy Z Fold[67]$/i.test(v)) && row[1] !== row[2]);
    const folded = rows.filter(row => /^Dimensions when folded\s*\(H\s*[x×]\s*W\s*[x×]\s*D\)$/i.test(row[0] ?? ''));
    const unfolded = rows.filter(row => /^Dimensions when unfolded\s*\(H\s*[x×]\s*W\s*[x×]\s*D\)$/i.test(row[0] ?? ''));
    if (headers.length !== 1 || folded.length !== 1 || unfolded.length !== 1 ||
        folded[0].length !== 3 || unfolded[0].length !== 3) continue;
    const profiles = {};
    for (const i of [1, 2]) {
      const closed = parseDimensionCell(folded[0][i]), open = parseDimensionCell(unfolded[0][i]);
      if (!closed || !open || Math.abs(closed[0] - open[0]) > 2 || closed[1] >= open[1] || closed[2] <= open[2]) break;
      profiles[headers[0][i].slice(-1)] = [closed, open];
    }
    if (Object.keys(profiles).length === 2) out.push(profiles);
  }
  return out.length === 1 ? out[0] : null;
}

async function boundedHtml(response) {
  const length = Number(response.headers.get('content-length'));
  if (!response.ok || response.redirected || length > MAX_SOURCE_BYTES ||
      !/^text\/html\b/i.test(response.headers.get('content-type') ?? '') ||
      !response.body?.getReader) {
    await response.body?.cancel();
    return null;
  }
  const reader = response.body.getReader(), decoder = new TextDecoder();
  let lengthRead = 0, html = '';
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) return html + decoder.decode();
      lengthRead += value.byteLength;
      if (lengthRead > MAX_SOURCE_BYTES) { await reader.cancel(); return null; }
      html += decoder.decode(value, { stream: true });
    }
  } finally { reader.releaseLock(); }
}

export function createPhoneStandBriefResolver({ fetchImpl = globalThis.fetch, now = Date.now } = {}) {
  let cached, expires = 0, inflight;
  async function load() {
    if (cached && now() < expires) return { ...cached, kind: 'verified_cache' };
    if (inflight) return inflight;
    inflight = (async () => {
      try {
        // Only this known manufacturer URL is ever requested. No brief, answer,
        // customer data, cookies, or caller-selected destination leaves AIVEXUS.
        const resp = await fetchImpl(samsungSpecs, {
          redirect: 'error', signal: AbortSignal.timeout(TIMEOUT_MS),
          headers: { accept: 'text/html' },
        });
        if (resp.url && resp.url !== samsungSpecs) { await resp.body?.cancel(); return null; }
        const profiles = parseSamsungFoldComparison(await boundedHtml(resp));
        if (!profiles) return null;
        cached = { profiles, checkedAt: new Date(now()).toISOString() };
        expires = now() + MAX_TTL_MS;
        return { ...cached, kind: 'live' };
      } catch { return null; }
    })();
    try { return await inflight; }
    finally { inflight = undefined; }
  }
  return async (description, answers = {}) => {
    const initial = qualifyPhoneStandBrief(description, answers);
    if (initial.state !== 'draft' &&
        !(initial.state === 'clarify' && initial.fields.every(field => field.startsWith('cover') && field !== 'cover'))) return initial;
    const lookup = await load();
    const draft = lookup ? qualifyPhoneStandBrief(description, answers, lookup.profiles) : initial;
    return draft.state === 'draft' ? {
      ...draft, provenance: lookup ? { kind: lookup.kind, checkedAt: lookup.checkedAt } :
        { kind: 'reference_catalog' },
    } : draft;
  };
}

export const resolvePhoneStandBrief = createPhoneStandBriefResolver();
