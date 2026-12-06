import { createCloudflareAccessPrincipalResolver } from
  '../../../../scripts/web/cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from '../../../../scripts/web/web_owner_role.mjs';

const MODEL = '@cf/google/gemma-4-26b-a4b-it';
const MAX_BYTES = 5000;
const STYLES = new Set(['chibi', 'storybook_doll', 'manga', 'cartoon', 'watercolor']);
const MODE = new Set(['photo', 'described', 'automatic']);

function json(data, status = 200) {
  return Response.json(data, { status, headers: {
    'cache-control': 'no-store', 'x-content-type-options': 'nosniff',
  } });
}

function clean(value, maxLength) {
  if (typeof value !== 'string') return null;
  const text = value.trim();
  return text && text.length <= maxLength ? text : null;
}

function safeInput(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const where = clean(raw.where, 180);
  const event = clean(raw.event, 600);
  if (!where || !event || !Array.isArray(raw.characters) ||
      raw.characters.length < 1 || raw.characters.length > 4) return null;
  const characters = [];
  for (const rawCharacter of raw.characters) {
    if (!rawCharacter || typeof rawCharacter !== 'object' ||
        !STYLES.has(rawCharacter.style) || !MODE.has(rawCharacter.mode)) return null;
    const name = clean(rawCharacter.name, 50);
    if (!name) return null;
    characters.push({ name, style: rawCharacter.style, mode: rawCharacter.mode });
  }
  return { where, event, characters };
}

function extractStory(raw) {
  if (typeof raw !== 'string' || raw.length > 12000) return null;
  const cleaned = raw.trim()
    .replace(/^\x60{3}(?:json)?\s*/i, '').replace(/\s*\x60{3}$/, '');
  let parsed;
  try { parsed = JSON.parse(cleaned); } catch { return null; }
  if (!parsed || typeof parsed !== 'object' || !Array.isArray(parsed.panels) ||
      parsed.panels.length !== 3) return null;
  const panels = [];
  for (const rawPanel of parsed.panels) {
    const scene = clean(rawPanel?.scene, 320);
    const caption = clean(rawPanel?.caption, 180);
    const dialogue = typeof rawPanel?.dialogue === 'string' &&
      rawPanel.dialogue.length <= 160 ? rawPanel.dialogue.trim() : null;
    if (!scene || !caption || dialogue === null) return null;
    panels.push({ scene, caption, dialogue });
  }
  return panels;
}

// This function never stores people, private prompt details, photos or output.
// Exported for deterministic synthetic tests without hitting Workers AI.
export async function planComicStory(ai, input) {
  const valid = safeInput(input);
  if (!valid) return json({ error: 'invalid_comic_request' }, 400);
  const cast = valid.characters.map(c => c.name).join(', ');
  const system = [
    'Write an original, family-friendly comic with exactly 3 consecutive panels.',
    'Use ONLY the named cast. Make a complete beginning, middle and ending.',
    'Invent expressive actions, framing and concise Italian speech balloons.',
    'Return ONLY a JSON object with panels array each including scene, caption and dialogue strings.',
    'scene is a visual prompt describing environment, character actions and framing.',
    'caption is a brief caption. dialogue can be an empty string.',
    'Do not copy copyrighted existing characters or stories.',
  ].join(' ');
  let reply;
  try {
    reply = await ai.run(MODEL, {
      messages: [
        { role: 'system', content: system },
        { role: 'user', content: JSON.stringify({
          cast, location: valid.where, event: valid.event,
          styles: valid.characters.map(c => c.style),
        }) },
      ],
      max_tokens: 1100, temperature: 0.6, top_p: 0.9,
      stream: false, store: false,
    });
  } catch {
    return json({ error: 'comic_model_unavailable' }, 503);
  }
  if (reply?.choices?.[0]?.finish_reason !== 'stop') {
    return json({ error: 'comic_model_incomplete' }, 502);
  }
  const panels = extractStory(reply?.choices?.[0]?.message?.content);
  return panels ? json({ version: 1, panels, model: MODEL }) :
    json({ error: 'comic_story_invalid' }, 502);
}

export async function onRequest({ request, env }) {
  if (request.method !== 'POST') return json({ error: 'method_not_allowed' }, 405);
  const origin = env.AIVEXUS_WEB_ORIGIN;
  if (!origin || new URL(request.url).origin !== origin ||
      request.headers.get('origin') !== origin ||
      request.headers.get('sec-fetch-site') === 'cross-site') {
    return json({ error: 'origin_forbidden' }, 403);
  }
  if (!request.headers.get('content-type')?.startsWith('application/json')) {
    return json({ error: 'invalid_comic_request' }, 415);
  }
  const resolver = createCloudflareAccessPrincipalResolver({
    expectedIssuer: env.AIVEXUS_WEB_ACCESS_ISSUER,
    expectedAudience: env.AIVEXUS_WEB_ACCESS_AUDIENCE,
  });
  const verified = await resolver.resolve(request).catch(() => null);
  if (!verified?.ok) return json({ error: 'access_denied' }, 401);
  if (!existingWebOwnerSubject({
    principal: verified.principal,
    configuredSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    configuredEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
  })) return json({ error: 'owner_required' }, 403);
  const ai = env.AIVEXUS_WEB_BUILDER_AI;
  if (env.AIVEXUS_WEB_BUILDER_FREE_ENABLED !== 'true' ||
      typeof ai?.run !== 'function') {
    return json({ error: 'comic_free_model_unavailable' }, 503);
  }
  const length = Number(request.headers.get('content-length'));
  if (Number.isFinite(length) && length > MAX_BYTES) {
    return json({ error: 'invalid_comic_request' }, 413);
  }
  let raw;
  try {
    const text = await request.text();
    if (text.length > MAX_BYTES) throw new RangeError();
    raw = JSON.parse(text);
  } catch {
    return json({ error: 'invalid_comic_request' }, 400);
  }
  return planComicStory(ai, raw);
}
