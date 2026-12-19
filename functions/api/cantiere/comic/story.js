import { createCloudflareAccessPrincipalResolver } from
  '../../../../scripts/web/cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from '../../../../scripts/web/web_owner_role.mjs';

const MODEL = '@cf/google/gemma-4-26b-a4b-it';
const MAX_BYTES = 5000;
const STYLES = new Set(['chibi', 'storybook_doll', 'manga', 'cartoon', 'watercolor']);
const LANGUAGES = Object.freeze({ it: 'Italian', fr: 'French', en: 'English', es: 'Spanish' });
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
  const panelCount = raw.panelCount ?? 3;
  const version = raw.version ?? 1;
  const storyStyle = raw.storyStyle;
  const language = raw.language ?? 'it';
  if ((version !== 1 && version !== 2) ||
      (version === 2 && (!STYLES.has(storyStyle) || typeof language !== 'string' ||
        !Object.hasOwn(LANGUAGES, language)))) return null;
  if (!Number.isInteger(panelCount) || panelCount < 3 || panelCount > (version === 2 ? 12 : 6) ||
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
  return { where, event, characters, panelCount, version, storyStyle, language };
}

function extractStory(raw, { panelCount: expectedCount, version, characters }) {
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
    if (version === 2) {
      const cast = rawPanel?.cast;
      if (!Array.isArray(cast) || cast.length < 1 || cast.length > characters.length ||
          cast.some(id => !Number.isInteger(id) || id < 1 || id > characters.length) ||
          new Set(cast).size !== cast.length) return null;
      panels.push({ scene, caption, dialogue: dialogue.replace(/\s+/gu, ' '), cast });
    } else {
      panels.push({ scene, caption, dialogue });
    }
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
  const cast = valid.characters.map(c => c.name).join(', ');
  const system = [
    'Write an original, family-friendly comic with exactly ' + valid.panelCount + ' consecutive panels.',
    'Use ONLY the named cast; keep the same character names and appearances.',
    'Make a complete beginning, middle and ending.',
    'Invent expressive actions, framing and concise ' +
      (valid.version === 2 ? LANGUAGES[valid.language] : 'Italian') + ' speech balloons.',
    'Return ONLY a JSON object with exactly ' + valid.panelCount +
      ' panels and each panel containing scene, caption and dialogue strings.',
    ...(valid.version === 2 ? [
      'Each panel must also contain cast: an array of the numeric cast IDs actually visible, without duplicates.',
      'Include at least one approved character in every panel. No invented people, crowds, substitutions or cameos, even in the final panel.',
      'Use the same art style, outfits and recurring props throughout; never describe age, gender, clothing or appearance changes.',
      'Tie each action to the original cast names and show the result of the previous action in the next panel.',
      'Keep each scene to one concise sentence (at most 150 characters); use one short spoken line per panel.',
    ] : []),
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
          panelCount: valid.panelCount,
          styles: valid.characters.map(c => c.style),
          ...(valid.version === 2 ? {
            cast: valid.characters.map((c, i) => ({ id: i + 1, name: c.name })),
            storyStyle: valid.storyStyle,
          } : {}),
        }) },
      ],
      max_completion_tokens: Math.min(valid.version === 2 ? 4600 : 2900,
        1000 + valid.panelCount * 300),
      temperature: valid.version === 2 ? 0.25 : 0.5, top_p: 0.9,
      chat_template_kwargs: { enable_thinking: false },
      response_format: { type: 'json_object' },
      stream: false, store: false,
    });
  } catch {
    return json({ error: 'comic_model_unavailable' }, 503);
  }
  const completion = readCompletion(reply);
  if (completion.error) return json({ error: completion.error }, 502);
  const panels = extractStory(completion.text, valid);
  return panels ? json({ version: valid.version, panels, model: MODEL }) :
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
