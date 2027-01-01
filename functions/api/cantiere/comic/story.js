import { authorizedComicTester, comicTesterGlobalLimit, reserveComicAttempt, markComicStoryReady } from '../../../../scripts/web/web_tester_comic_access.mjs';
import { validStudioImageRequestId } from '../../../../scripts/web/web_tester_studio_access.mjs';
import { createCloudflareAccessPrincipalResolver } from
  '../../../../scripts/web/cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from '../../../../scripts/web/web_owner_role.mjs';

const MODEL = '@cf/google/gemma-4-26b-a4b-it';
const MAX_BYTES = 5000;
const STYLES = new Set(['chibi', 'storybook_doll', 'manga', 'cartoon', 'watercolor',
  'photo_color', 'photo_bw']);
const MODE = new Set(['photo', 'described', 'automatic']);
const LANGUAGES = Object.freeze({ it: 'Italian', fr: 'French', en: 'English', es: 'Spanish' });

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
  const language = raw.language ?? 'it';
  if (typeof language !== 'string' || !Object.hasOwn(LANGUAGES, language)) return null;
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
  return { where, event, characters, panelCount, language,
    recoveryReview: raw.continuityRecoveryReview === 1 };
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

function readContinuity(raw, panels, castSize) {
  const invalid = (continuityReason, panel) => ({continuityReason,
    ...(panel == null ? {} : {panel})});
  // Legacy version-2 responses are still readable, but carry no assurance of
  // shared location, props or wardrobe. The client asks the owner to review.
  if (raw == null) {
    const unexpected = panels.findIndex(panel => panel.state != null);
    return unexpected < 0 ? {} : invalid('continuity_missing', unexpected + 1);
  }
  if (typeof raw !== 'object' || Array.isArray(raw)) return invalid('continuity_shape');
  const descriptors = (rows, prefix, max, length, wardrobe = false) => {
    if (!Array.isArray(rows) || rows.length > max) return null;
    const result = [];
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i], description = clean(row?.description, length);
      if (row?.id !== prefix + (i + 1) || !description ||
          /\bC[0-9]+\b/i.test(description) ||
          (wardrobe && (!Number.isInteger(row.castIndex) ||
            row.castIndex < 0 || row.castIndex >= castSize))) return null;
      result.push({ id: row.id, description,
        ...(wardrobe ? {castIndex: row.castIndex} : {}) });
    }
    return result;
  };
  const locations = descriptors(raw.locations, 'L', 4, 80);
  const props = descriptors(raw.props, 'P', 6, 50);
  const wardrobe = descriptors(raw.wardrobe, 'W', 8, 50, true);
  if (!locations?.length) return invalid('locations_invalid');
  if (!props) return invalid('props_invalid');
  if (!wardrobe) return invalid('wardrobe_invalid');
  const includes = (rows, ids) => Array.isArray(ids) &&
    ids.length <= rows.length && new Set(ids).size === ids.length &&
    ids.every(id => typeof id === 'string' && rows.some(row => row.id === id));
  const lastClothes = new Map();
  let prior = null;
  for (const [index, panel] of panels.entries()) {
    const panelNumber = index + 1;
    const state = panel.state;
    if (!state || typeof state !== 'object' || Array.isArray(state)) {
      return invalid('panel_state_missing', panelNumber);
    }
    // A provider can omit syntactic empties. Only restore an empty list when
    // its explicitly declared dictionary contains no possible entry.
    // Never infer a location, prop identity, outfit, or reason for a change.
    const propIds = !Object.hasOwn(state, 'propIds') && props.length === 0
      ? [] : state.propIds;
    const wardrobeIds = !Object.hasOwn(state, 'wardrobeIds') && wardrobe.length === 0
      ? [] : state.wardrobeIds;
    const transition = !Object.hasOwn(state, 'transition') ? '' :
      typeof state.transition === 'string' ? state.transition.trim() : null;
    if (!locations.some(row => row.id === state.locationId)) return invalid('unknown_location', panelNumber);
    if (!includes(props, propIds)) return invalid('prop_refs_invalid', panelNumber);
    if (!includes(wardrobe, wardrobeIds)) return invalid('wardrobe_refs_invalid', panelNumber);
    if (transition === null || transition.length > 100 ||
        /\bC[0-9]+\b/i.test(transition)) return invalid('transition_invalid', panelNumber);
    const outfits = new Map();
    for (const id of wardrobeIds) {
      const row = wardrobe.find(item => item.id === id);
      if (!panel.castIndices.includes(row.castIndex) ||
          outfits.has(row.castIndex)) return invalid('wardrobe_actor_invalid', panelNumber);
      outfits.set(row.castIndex, id);
    }
    let change = prior !== null && (prior.locationId !== state.locationId ||
      prior.propIds.length !== propIds.length ||
      prior.propIds.some(id => !propIds.includes(id)));
    for (const index of panel.castIndices) {
      const current = outfits.get(index) ?? null;
      if (lastClothes.has(index) && lastClothes.get(index) !== current) change = true;
      lastClothes.set(index, current);
    }
    // A changed visible set can be a framing change, not necessarily a change
    // of prop identity. The owner sees the reason before any illustration.
    if (!prior && transition) return invalid('initial_transition_invalid', panelNumber);
    if (change && !transition) return invalid('transition_missing_for_change', panelNumber);
    panel.state = {locationId:state.locationId,propIds,
      wardrobeIds,transition};
    prior = panel.state;
  }
  return { continuity: {locations, props, wardrobe} };
}

// Optional speaker suggestions are only data for an owner's visual review.
// They cannot grant placement or bypass the legacy raw dialogue.
function readSpeeches(raw, castIndices, dialogue) {
  if (raw == null) return [];
  if (!Array.isArray(raw) || raw.length > 2) return null;
  if (raw.length === 0) return dialogue === '' ? [] : null;
  const speeches = [];
  for (const speech of raw) {
    if (!speech || typeof speech !== 'object' ||
        !Number.isInteger(speech.speakerIndex) ||
        !castIndices.includes(speech.speakerIndex) ||
        typeof speech.text !== 'string' || speech.text !== speech.text.trim() ||
        !speech.text || speech.text.length > 160) return null;
    speeches.push({ speakerIndex: speech.speakerIndex, text: speech.text });
  }
  return speeches.map(speech => speech.text).join('\n') === dialogue
    ? speeches : null;
}

function extractStory(raw, expectedCount, castSize, recoveryReview) {
  const invalid = (validationStage, panel) => ({
    validationStage, ...(panel == null ? {} : { panel }),
  });
  if (typeof raw !== 'string' || raw.length > 18000) return invalid('json');
  let cleaned = raw.trim()
    .replace(/^\x60{3}(?:json)?\s*/i, '').replace(/\s*\x60{3}$/, '');
  // Some non-streaming model responses enclose JSON in explanatory text.
  // Extract only the JSON object, then enforce the full schema below.
  const first = cleaned.indexOf('{');
  const last = cleaned.lastIndexOf('}');
  if (first < 0 || last <= first) return invalid('json');
  cleaned = cleaned.slice(first, last + 1);
  let parsed;
  try { parsed = JSON.parse(cleaned); } catch { return invalid('json'); }
  if (!parsed || typeof parsed !== 'object' ||
      !Array.isArray(parsed.panels) ||
      parsed.panels.length !== expectedCount) return invalid('panel_count');
  const panels = [];
  for (const [index, rawPanel] of parsed.panels.entries()) {
    const scene = clean(rawPanel?.scene, 320);
    const caption = rawPanel?.caption == null ? '' :
      (typeof rawPanel.caption === 'string' && rawPanel.caption.length <= 180 ?
        rawPanel.caption.trim() : null);
    const dialogue = rawPanel?.dialogue == null ? '' :
      (typeof rawPanel.dialogue === 'string' && rawPanel.dialogue.length <= 160 ?
        rawPanel.dialogue.trim() : null);
    if (!scene || caption === null || dialogue === null) return invalid('panel_fields', index + 1);
    const castIndices = rawPanel.castIndices;
    if (!Array.isArray(castIndices) || castIndices.length < 1 ||
        castIndices.length > castSize ||
        castIndices.some(i => !Number.isInteger(i) || i < 0 || i >= castSize) ||
        new Set(castIndices).size !== castIndices.length ||
        !sceneMatchesCast(scene, castIndices)) return invalid('cast', index + 1);
    const speeches = readSpeeches(rawPanel.speeches, castIndices, dialogue);
    if (speeches === null) return invalid('speech', index + 1);
    panels.push({ scene, caption, dialogue, castIndices,
      ...(speeches.length ? { speeches } : {}),
      ...(rawPanel.state == null ? {} : {state: rawPanel.state}) });
  }
  const continuity = readContinuity(parsed.continuity, panels, castSize);
  // Base scenes and cast/speech have already passed every original check.
  // Discard all untrustworthy optional state, including any earlier normalized
  // panels, and return a draft that the client MUST review as structured state.
  // Never send unchecked continuity or synthesize replacement descriptors.
  if (continuity.continuityReason) {
    // Older cached clients cannot enforce mandatory recovery review. Keep their
    // existing 502 behavior unless the request opts into the exact protocol.
    if (!recoveryReview) return {validationStage:'continuity',...continuity};
    return {story: {panels: panels.map(({state, ...base}) => base),
      recoveryNeedsReview: true, ...continuity}};
  }
  return {story: {panels, ...continuity}};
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
    'Invent expressive actions and framing. Write captions, dialogue and speech balloons in ' + LANGUAGES[valid.language] + '. Keep canonical C/L/P/W labels, field names and JSON types unchanged.',
    'Return ONLY a JSON object with exactly ' + valid.panelCount +
      ' panels and each panel containing scene, caption and dialogue strings and a castIndices array.',
    'castIndices must list only the distinct zero-based indices of the actual visible characters in that panel; include at least one. Do not invent indices.',
    'scene is a visual prompt of at most 320 characters describing actions and framing (include persistent setting only when no continuity is returned). Refer to each visible person by their distinct canonical uppercase C labels from cast, not name alone. The set of C labels in scene must exactly equal castIndices (C1 maps to index 0); never mention off-panel labels in scene. Keep normal names in captions and dialogue.',
    'caption is a brief caption. dialogue can be an empty string. Optionally add speeches, at most two objects containing speakerIndex (an actual visible castIndices value) and text (spoken words only, no name prefix). For speeches the dialogue string must exactly equal their text joined by a newline, at most 160 characters total. If no reliable speaker, omit speeches and keep plain dialogue. Do not invent visual placement.',
    'Add continuity: locations (1–4, L1,L2..., description max 80), props (0–6, P1,P2..., description max 50), wardrobe (0–8, W1,W2..., castIndex and description max 50). Define every stable descriptor once. Never infer wardrobe from unseen photos; leave wardrobe empty if the owner did not describe it. Each panel has state with locationId, propIds (only visible props), wardrobeIds (only visible cast, max one per actor), transition (empty at first; required reason, max 100, when location, visible props or a returning actor outfit changes). Use the same ID for the same object; describe actual shape/material and card vs paper consistently. Do not silently relocate or replace an object. Keep action scene concise to fit shared state and visual prompt; scene describes action/framing only, never redefines a stable descriptor. No C labels in descriptors or transition. If unsure, omit continuity and state entirely for owner review.',
    'For a single event at one location, prefer exactly one L1, keep its ID in every state, and reuse each described object ID across panels. Do not silently interpret a brief or unusual location label as a different named location. If the owner location is underspecified, preserve the label for owner review rather than inventing a named place. Every structured panel must explicitly include locationId, propIds, wardrobeIds and transition; always use [] for a declared empty dictionary and an empty string for no change. Never describe a transition merely because the camera angle changed unless the visible prop set changes. Use transition only for a real state change or explicitly justified framing change. Before returning, check all panel IDs and transitions against the declared dictionaries.',
    'Schema-only examples, not story content: one panel object is {"scene":"C1 [action and framing]","caption":"","dialogue":"","castIndices":[0]}; the top-level panels array MUST contain every required panel. For structured continuity, one valid shape is {"locations":[{"id":"L1","description":"[location]"}],"props":[],"wardrobe":[]} with panel state {"locationId":"L1","propIds":[],"wardrobeIds":[],"transition":""}. Replace all example values with actual story data. For plain non-empty dialogue, omit speeches entirely (not an empty array). Optional structured state must be complete and consistent for every panel or omit both continuity and all panel state fields.',
    'Do not copy copyrighted existing characters or stories.',
  ].join(' ');
  let reply;
  try {
    reply = await ai.run(MODEL, {
      messages: [
        { role: 'system', content: system },
        { role: 'user', content: JSON.stringify({
          cast, location: valid.where, event: valid.event,
          panelCount: valid.panelCount, language: valid.language,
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
  const result = extractStory(completion.text, valid.panelCount, cast.length, valid.recoveryReview);
  return result.story ? json({ version: 2, ...result.story, model: MODEL }) :
    json({ error: 'comic_story_invalid', validationStage: result.validationStage,
      ...(result.continuityReason == null ? {} : {continuityReason: result.continuityReason}),
      ...(result.panel == null ? {} : {panel: result.panel}) }, 502);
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
  const owner = existingWebOwnerSubject({
    principal: verified.principal,
    configuredSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    configuredEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
  });
  const requestId = request.headers.get('x-aivexus-comic-request-id');
  const cap = comicTesterGlobalLimit(env, 'story');
  if (!owner) {
    try {
      if (!await authorizedComicTester({ db: env.AIVEXUS_WEB_D1, principal: verified.principal,
        enabled: cap > 0 && comicTesterGlobalLimit(env, 'visual') > 0 })) return json({ error: 'owner_required' }, 403);
    } catch { return json({ error: 'storage_unavailable' }, 503); }
    if (!validStudioImageRequestId(requestId)) return json({ error: 'invalid_comic_request' }, 400);
  }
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
  if (owner) return planComicStory(ai, raw);
  const valid = safeInput(raw);
  if (!valid) return json({ error: 'invalid_comic_request' }, 400);
  const attempt = { db: env.AIVEXUS_WEB_D1, principal: verified.principal, requestId };
  try {
    const reservation = await reserveComicAttempt({ ...attempt, kind: 'story', panelCount: valid.panelCount, globalLimit: cap });
    if (reservation !== 'reserved') return json({ error: reservation === 'denied' ? 'owner_required' :
      reservation === 'duplicate' ? 'studio_request_already_submitted' : 'studio_daily_quota_exceeded' },
      reservation === 'denied' ? 403 : reservation === 'duplicate' ? 409 : 429);
  } catch { return json({error:'storage_unavailable'}, 503); }
  const response = await planComicStory(ai, raw);
  if (response.ok) {
    try {
      if (!await markComicStoryReady(attempt)) return json({ error:'access_denied' }, 403);
    } catch { return json({error:'storage_unavailable'}, 503); }
  }
  return response;
}
