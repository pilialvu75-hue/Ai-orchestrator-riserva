import { createCloudflareAccessPrincipalResolver } from
  '../../../../scripts/web/cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from '../../../../scripts/web/web_owner_role.mjs';

const MODEL = '@cf/google/gemma-4-26b-a4b-it';
const MAX_BYTES = 5000;
const STYLES = new Set(['chibi', 'storybook_doll', 'manga', 'cartoon', 'watercolor',
  'photo_color', 'photo_bw']);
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
  if (!raw || typeof raw !== 'object' || Array.isArray(raw) || raw.version !== 2) return null;
  const where = clean(raw.where, 180);
  const event = clean(raw.event, 600);
  const panelCount = raw.panelCount ?? 3;
  if (!Number.isInteger(panelCount) || panelCount < 3 || panelCount > 8 ||
      !where || !event || !Array.isArray(raw.characters) ||
      raw.characters.length < 1 || raw.characters.length > 4) return null;
  const characters = [];
  for (const rawCharacter of raw.characters) {
    if (!rawCharacter || typeof rawCharacter !== 'object' ||
        !STYLES.has(rawCharacter.style) || !MODE.has(rawCharacter.mode)) return null;
    const name = clean(rawCharacter.name, 50);
    if (!name) return null;
    characters.push({ name, style: rawCharacter.style, mode: rawCharacter.mode });
  }
  return { where, event, characters, panelCount };
}

// The text model's cast declaration must agree with the exact identities
// mentioned in the visual prompt. Captions/dialogue can name off-panel people.
function sceneMatchesCast(scene, castIndices) {
  const labels = new Set();
  for (const match of scene.matchAll(/\bC([0-9]+)\b/gi)) {
    const index = Number(match[1]) - 1;
    if (match[0] !== 'C' + (index + 1) || !castIndices.includes(index)) return false;
    labels.add(index);
  }
  return labels.size === castIndices.length;
}

function extractStory(raw, expectedCount, castSize) {
  if (typeof raw !== 'string' || raw.length > 18000) return null;
  let cleaned = raw.trim()
    .replace(/^\x60{3}(?:json)?\s*/i, '').replace(/\s*\x60{3}$/, '');
  // Some non-streaming model responses enclose JSON in explanatory text.
  // Extract only the JSON object, then enforce the full schema below.
  const first = cleaned.indexOf('{');
  const last = cleaned.lastIndexOf('}');
  if (first < 0 || last <= first) return null;
  cleaned = cleaned.slice(first, last + 1);
  let parsed;
  try { parsed = JSON.parse(cleaned); } catch { return null; }
  if (!parsed || typeof parsed !== 'object' ||
      !Array.isArray(parsed.panels) ||
      parsed.panels.length !== expectedCount) return null;
  const panels = [];
  for (const rawPanel of parsed.panels) {
    const scene = clean(rawPanel?.scene, 320);
    const caption = rawPanel?.caption == null ? '' :
      (typeof rawPanel.caption === 'string' && rawPanel.caption.length <= 180 ?
        rawPanel.caption.trim() : null);
    const dialogue = rawPanel?.dialogue == null ? '' :
      (typeof rawPanel.dialogue === 'string' && rawPanel.dialogue.length <= 160 ?
        rawPanel.dialogue.trim() : null);
    if (!scene || caption === null || dialogue === null) return null;
    const castIndices = rawPanel.castIndices;
    if (!Array.isArray(castIndices) || castIndices.length < 1 ||
        castIndices.length > castSize ||
        castIndices.some(i => !Number.isInteger(i) || i < 0 || i >= castSize) ||
        new Set(castIndices).size !== castIndices.length ||
        !sceneMatchesCast(scene, castIndices)) return null;
    panels.push({ scene, caption, dialogue, castIndices });
  }
  return panels;
}

// Only sanitized public error codes; never return a provider response or
// private user prompt in the API failure body.
function readCompletion(result) {
  const choice = result?.choices?.[0];
  const text = choice?.message?.content;
  if (choice?.finish_reason !== 'stop') {
    return { error: 'comic_model_incomplete' };
  }
  if (typeof text !== 'string' || !text.trim()) {
    return { error: 'comic_model_empty' };
  }
  return { text };
}

// This function never stores people, private prompt details, photos or output.
// Exported for deterministic synthetic tests without hitting Workers AI.
export async function planComicStory(ai, input) {
  const valid = safeInput(input);
  if (!valid) return json({ error: 'invalid_comic_request' }, 400);
  const cast = valid.characters.map((c, i) => ({
    index: i, label: 'C' + (i + 1), name: c.name, style: c.style,
  }));
  const system = [
    'Write an original, family-friendly comic with exactly ' + valid.panelCount + ' consecutive panels.',
    'Use ONLY the named cast; preserve each face, age, hair, glasses and outfit across panels unless the event explicitly changes them. Keep the same setting and props across consecutive panels unless the story explicitly changes location.',
    'Make a complete beginning, middle and ending.',
    'Invent expressive actions, framing and concise Italian speech balloons.',
    'Return ONLY a JSON object with exactly ' + valid.panelCount +
      ' panels and each panel containing scene, caption and dialogue strings and a castIndices array.',
    'castIndices must list only the distinct zero-based indices of the actual visible characters in that panel; include at least one. Do not invent indices.',
    'scene is a visual prompt of at most 320 characters describing the persistent setting, actions and framing. Refer to each visible person by their distinct canonical uppercase C labels from cast, not name alone. The set of C labels in scene must exactly equal castIndices (C1 maps to index 0); never mention off-panel labels in scene. Keep normal names in captions and dialogue.',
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
          panelCount: valid.panelCount,
        }) },
      ],
      max_completion_tokens: Math.min(2900, 1000 + valid.panelCount * 300),
      temperature: 0.5, top_p: 0.9,
      chat_template_kwargs: { enable_thinking: false },
      response_format: { type: 'json_object' },
      stream: false, store: false,
    });
  } catch {
    return json({ error: 'comic_model_unavailable' }, 503);
  }
  const completion = readCompletion(reply);
  if (completion.error) return json({ error: completion.error }, 502);
  const panels = extractStory(completion.text, valid.panelCount, cast.length);
  return panels ? json({ version: 2, panels, model: MODEL }) :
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
