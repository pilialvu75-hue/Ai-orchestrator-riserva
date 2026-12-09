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

// The product slug is derived from the exact normalized model number, not
// chosen by a language model or copied from the user's free-text request.
function productSource(model) {
  return `https://www.samsungmobilepress.com/media-assets/galaxy-z-fold${model}?tab=specs`;
}

function parseMobilePressTriple(value) {
  const match = /^(\d{2,3}(?:[.,]\d+)?)\s*[x×]\s*(\d{2,3}(?:[.,]\d+)?)\s*[x×]\s*(\d{1,2}(?:[.,]\d+)?)\s*mm$/i.exec(value);
  if (!match) return null;
  // Samsung Mobile Press specifies width × height × depth for these models.
  const [width, height, depth] = match.slice(1).map(part => Number(part.replace(',', '.')));
  return height >= 110 && height <= 190 && width >= 55 && width <= 175 &&
    depth >= 3 && depth <= 25 ? [height, width, depth] : null;
}

export function parseSamsungMobilePressModel(html, model) {
  if (typeof html !== 'string' || html.length > MAX_SOURCE_BYTES || !/^[1-9]\d?$/.test(model)) return null;
  const headings = [...html.matchAll(/<h1(?:\s[^>]*)?>([\s\S]*?)<\/h1\s*>/gi)].map(([, heading]) => plainCell(heading));
  const title = 'Galaxy Z Fold' + model;
  if (headings.length !== 1 || headings[0] !== title) return null;
  const candidates = new Map();
  function inspectTables(fragment) {
    for (const [table] of fragment.matchAll(/<table(?:\s[^>]*)?>[\s\S]*?<\/table\s*>/gi)) {
      const byMode = new Map();
      for (const [, row] of table.matchAll(/<tr(?:\s[^>]*)?>([\s\S]*?)<\/tr\s*>/gi)) {
        const cells = [...row.matchAll(/<t[hd](?:\s[^>]*)?>([\s\S]*?)<\/t[hd]\s*>/gi)].map(([, cell]) => plainCell(cell));
        const cell = cells.findIndex(value => /^(Folded|Unfolded)$/.test(value));
        if (cell < 0 || cell + 2 !== cells.length) continue;
        const mode = cells[cell];
        if (byMode.has(mode)) { byMode.set(mode, null); continue; }
        byMode.set(mode, parseMobilePressTriple(cells[cell + 1]));
      }
      const folded = byMode.get('Folded'), unfolded = byMode.get('Unfolded');
      if (!folded || !unfolded || Math.abs(folded[0] - unfolded[0]) > 2 ||
          folded[1] >= unfolded[1] || folded[2] <= unfolded[2]) continue;
      const profile = [folded, unfolded];
      candidates.set(JSON.stringify(profile), profile);
    }
  }
  inspectTables(html);
  // Some pages put their table in a JSON string for the client. Decode only
  // literal data, never evaluate scripts or run the page.
  for (const [, literal] of html.matchAll(/<script(?:\s[^>]*)?>\s*self\.__next_f\.push\((\[1,"(?:[^"\\]|\\[\s\S])*"\])\)\s*;?\s*<\/script\s*>/gi)) {
    try { inspectTables(JSON.parse(literal)[1]); } catch { /* malformed, keep looking */ }
  }
  return candidates.size === 1 ? candidates.values().next().value : null;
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

function resolveMeasuredFit(initial, answers) {
  // Only the width and thickness where the stand grips matter. Do not
  // fabricate a phone height or report a measurement as a Samsung spec.
  const { cover } = initial;
  const widthField = cover ? 'coverWidth' : 'deviceWidth';
  const thicknessField = cover ? 'coverThickness' : 'deviceThickness';
  const width = answers[widthField], thickness = answers[thicknessField];
  const fields = [];
  if (!Number.isFinite(width) || width < 50 || width > 185) fields.push(widthField);
  if (!Number.isFinite(thickness) || thickness < 3 || thickness > 30) fields.push(thicknessField);
  if (fields.length) return {
    state: 'clarify', fields, reason: 'specs_unavailable', model: initial.model,
  };
  return {
    state: 'draft', model: initial.model, title: 'Galaxy Z Fold' + initial.model,
    mode: initial.mode, cover, source: null,
    phoneMm: cover ? null : { width, thickness },
    parameters: { width, thickness }, provenance: { kind: 'user_measured' },
  };
}

export function createPhoneStandBriefResolver({ fetchImpl = globalThis.fetch, now = Date.now } = {}) {
  const cached = new Map(), pending = new Map();
  async function getHtml(url, signal) {
    try {
      // Only code-created manufacturer URLs are used. No brief, answer,
      // customer data, cookies, or caller-selected destination leaves AIVEXUS.
      const resp = await fetchImpl(url, {
        redirect: 'error', signal, headers: { accept: 'text/html' },
      });
      if (resp.url && resp.url !== url) { await resp.body?.cancel(); return null; }
      return await boundedHtml(resp);
    } catch { return null; }
  }
  async function load(model) {
    const entry = cached.get(model);
    if (entry && now() < entry.expires) return { ...entry, kind: 'verified_cache' };
    if (pending.has(model)) return pending.get(model);
    const task = (async () => {
      const url = productSource(model);
      let source = url;
      let profile = parseSamsungMobilePressModel(await getHtml(url, AbortSignal.timeout(TIMEOUT_MS)), model);
      if (!profile && (model === '6' || model === '7')) {
        source = samsungSpecs;
        profile = parseSamsungFoldComparison(await getHtml(source, AbortSignal.timeout(TIMEOUT_MS)))?.[model];
      }
      if (!profile) return null;
      const result = { profile, source, checkedAt: new Date(now()).toISOString(), expires: now() + MAX_TTL_MS };
      cached.set(model, result);
      if (cached.size > 24) cached.delete(cached.keys().next().value);
      return { ...result, kind: 'live' };
    })();
    pending.set(model, task);
    try { return await task; }
    finally { pending.delete(model); }
  }
  return async (description, answers = {}) => {
    const initial = qualifyPhoneStandBrief(description, answers, undefined, { allowDiscovery: true });
    if (initial.state !== 'draft' && initial.state !== 'lookup_required') return initial;
    const lookup = await load(initial.model);
    if (!lookup && initial.state === 'lookup_required') return resolveMeasuredFit(initial, answers);
    const draft = lookup ? qualifyPhoneStandBrief(description, answers, { [initial.model]: lookup.profile }) : initial;
    return draft.state === 'draft' ? {
      ...draft, source: lookup?.source ?? draft.source,
      provenance: lookup ? { kind: lookup.kind, checkedAt: lookup.checkedAt } : { kind: 'reference_catalog' },
    } : draft;
  };
}

export const resolvePhoneStandBrief = createPhoneStandBriefResolver();
