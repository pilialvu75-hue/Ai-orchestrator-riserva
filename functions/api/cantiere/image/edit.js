import { authorizedComicTester, comicTesterGlobalLimit, reserveComicAttempt } from '../../../../scripts/web/web_tester_comic_access.mjs';
import { createCloudflareAccessPrincipalResolver } from
  '../../../../scripts/web/cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from '../../../../scripts/web/web_owner_role.mjs';

import { authorizedStudioTester, recordStudioImageFailure, reserveStudioImage, studioTesterGlobalLimit, validStudioImageRequestId } from
  '../../../../scripts/web/web_tester_studio_access.mjs';

const MODEL = '@cf/black-forest-labs/flux-2-klein-4b';
const MAX_INPUT_BYTES = 5_500_000;
const MAX_OUTPUT_BASE64 = 4_000_000;
const MAX_PROVIDER_ERROR_BYTES = 16_384;
const MAX_PROVIDER_RESULT_BYTES = MAX_OUTPUT_BASE64 + 16_384;

function json(data, status = 200) {
  return Response.json(data, {
    status,
    headers: { 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' },
  });
}

async function boundedJson(message, maxBytes = MAX_INPUT_BYTES) {
  const reader = message.body.getReader();
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let length = 0;
  let text = '';
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) return JSON.parse(text + decoder.decode());
      length += value.length;
      if (length > maxBytes) throw new RangeError('Image JSON exceeds byte limit');
      text += decoder.decode(value, { stream: true });
    }
  } finally {
    await reader.cancel().catch(() => {});
    reader.releaseLock();
  }
}

// Workers AI reuses 3030 for validation and safety refusals. Inspect known
// provider wording only to derive a fixed label; never forward or log the text.
function ambiguousInputReason(values) {
  for (const value of values) {
    for (const field of [value?.description, value?.message]) {
      if (typeof field !== 'string') continue;
      const description = field.slice(0, 240).trim().replace(
        /^(?:(?:AiError|InferenceUpstreamError|Error|3030):\s*)+/i, '',
      );
      if (/^(?:Input prompt contains NSFW content|Your output has been flagged)(?:[.!:;]|$)/i.test(description)) {
        return 'image_provider_content_refused';
      }
      if (/^(?:Model input is not valid|Prompt is required)(?:[.!:;]|$)/i.test(description)) {
        return 'image_provider_input_rejected';
      }
    }
  }
  return 'image_provider_request_rejected';
}

// Only carry numeric metadata and fixed labels across the diagnostic boundary.
function providerFailureMetadata(error, upstreamStatus) {
  const values = [error, error?.cause, error?.errors?.[0], error?.cause?.errors?.[0]];
  const numeric = (value, min, max) => {
    if (typeof value !== 'number' &&
        (typeof value !== 'string' || !/^\d{3,4}$/.test(value))) return null;
    const n = Number(value);
    return Number.isInteger(n) && n >= min && n <= max ? n : null;
  };
  const declared = values.flatMap(value => [value?.internalCode, value?.code])
    .map(value => numeric(value, 3000, 5999))
    .find(value => value !== null);
  const wrapped = values.map(value => {
    const message = typeof value?.message === 'string' ? value.message.slice(0, 240) : '';
    // Match only the structured prefix, not arbitrary numbers in provider prose.
    const match = /^(?:(?:Error|AiError|InferenceUpstreamError|AiGatewayError):\s*)?(?:\[([345]\d{3})\]|([345]\d{3})\s*:)/.exec(message);
    return numeric(match?.[1] ?? match?.[2], 3000, 5999);
  }).find(value => value !== null);
  const status = numeric(upstreamStatus, 400, 599) ?? values
    .flatMap(value => [value?.httpCode, value?.status, value?.statusCode])
    .map(value => numeric(value, 400, 599)).find(value => value !== null);
  const code = declared ?? wrapped ?? null;
  const reason = (code === 3030 ? ambiguousInputReason(values) : undefined) ?? ({
    3003: 'image_provider_input_rejected',
    3006: 'image_provider_input_rejected',
    3007: 'image_provider_timeout',
    3008: 'image_provider_timeout',
    3021: 'image_provider_busy',
    3036: 'image_provider_free_quota_exhausted',
    3040: 'image_provider_busy',
    5004: 'image_provider_input_rejected',
  })[code] ?? ({
    400: 'image_provider_input_rejected',
    408: 'image_provider_timeout',
    413: 'image_provider_input_rejected',
    415: 'image_provider_input_rejected',
    422: 'image_provider_input_rejected',
    429: 'image_provider_busy',
    504: 'image_provider_timeout',
  })[status] ?? 'image_provider_unavailable';
  return { reason, code, providerStatus: status ?? null };
}

export async function editReferenceImage(ai, input, { reserve, recordFailure, requestId, allowComicCanvas = false } = {}) {
  const prompt = typeof input?.prompt === 'string' ? input.prompt.trim() : '';
  const comicCanvas = input?.comicCanvas;
  const validSide = side => Number.isInteger(side) && side >= 256 &&
    side <= 480 && side % 16 === 0;
  if (comicCanvas !== undefined &&
      ((reserve && !allowComicCanvas) || !comicCanvas || !validSide(comicCanvas.width) ||
       !validSide(comicCanvas.height))) {
    return json({ error: 'invalid_image_request' }, 400);
  }
  const references = input?.references === undefined
    ? [input?.reference] : input.references;
  if (!prompt || prompt.length > 500 ||
      !Array.isArray(references) ||
      references.length < 1 || references.length > 4 ||
      references.some(value => typeof value !== 'string' ||
        value.length < 1 || value.length > MAX_INPUT_BYTES)) {
    return json({ error: 'invalid_image_request' }, 400);
  }
  const header = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82];
  const images = [];
  for (const reference of references) {
    let png;
    try {
      png = Uint8Array.from(atob(reference), ch => ch.charCodeAt(0));
    } catch {
      return json({ error: 'invalid_reference' }, 400);
    }
    if (png.length < 33 || !header.every((byte, index) => byte === png[index])) {
      return json({ error: 'invalid_reference' }, 400);
    }
    const dimensions = new DataView(png.buffer);
    const width = dimensions.getUint32(16);
    const height = dimensions.getUint32(20);
    if (width < 1 || height < 1 || width > 511 || height > 511) {
      return json({ error: 'invalid_reference_dimensions' }, 400);
    }
    images.push({ png, width, height });
  }
  const outputSide = side => Math.max(256, Math.ceil(side / 16) * 16);
  const form = new FormData();
  form.set('prompt', prompt);
  form.set('width', String(comicCanvas?.width ?? outputSide(images[0].width)));
  form.set('height', String(comicCanvas?.height ?? outputSide(images[0].height)));
  images.forEach(({ png }, i) => {
    form.set('input_image_' + i,
      new Blob([png], { type: 'image/png' }), 'reference-' + i + '.png');
  });
  const serialized = new Response(form);
  if (reserve) {
    try {
      const reservation = await reserve();
      if (reservation === 'duplicate') return json({ error: 'studio_request_already_submitted' }, 409);
      if (reservation === 'disabled') return json({ error: 'free_image_route_disabled' }, 503);
      if (reservation === 'invalid') return json({ error: 'invalid_image_request' }, 400);
      if (reservation === 'denied') return json({ error: 'owner_required' }, 403);
      if (reservation !== 'reserved') return json({ error: 'studio_daily_quota_exceeded' }, 429);
    } catch { return json({ error: 'storage_unavailable' }, 503); }
  }
  const failed = async (reason, status, { code = null, providerStatus = null } = {}) => {
    // Don't log provider error strings: they may contain request data.
    console.warn(JSON.stringify({ event: 'web_image_failure', reason, code, providerStatus, requestId,
      inputDimensions: images.map(({width, height}) => [width, height]),
      width: Number(form.get('width')), height: Number(form.get('height')) }));
    if (recordFailure) {
      try { await recordFailure(); }
      catch { console.warn(JSON.stringify({ event: 'web_image_credit_restore_failed', requestId })); }
    }
    return json({ error: reason }, status);
  };
  let result;
  try {
    // Capture the status of this exact invocation, not mutable binding-wide
    // lastRequest* fields that can be stale or belong to a concurrent call.
    result = await ai.run(MODEL, {
      multipart: { body: serialized.body, contentType: serialized.headers.get('content-type') },
    }, { returnRawResponse: true });
  } catch (error) {
    const metadata = providerFailureMetadata(error);
    return failed(metadata.reason, metadata.code === 3030 ? 422 : 503, metadata);
  }
  if (result instanceof Response) {
    const upstreamStatus = result.status;
    if (!result.ok) {
      // Upstream proxies sometimes return HTML or truncated JSON. Keep the
      // authoritative status even when a bounded numeric code is unavailable.
      let error;
      try { error = await boundedJson(result, MAX_PROVIDER_ERROR_BYTES); } catch { /* status only */ }
      const metadata = providerFailureMetadata(error, upstreamStatus);
      return failed(metadata.reason, metadata.code === 3030 ? 422 : 503, metadata);
    }
    try { result = await boundedJson(result, MAX_PROVIDER_RESULT_BYTES); }
    catch { return failed('invalid_image_result', 502); }
  }
  const image = result?.image;
  if (typeof image !== 'string' || !image.length ||
      image.length > MAX_OUTPUT_BASE64 || !/^[A-Za-z0-9+/]+={0,2}$/.test(image)) {
    return failed('invalid_image_result', 502);
  }
  return json({ image, model: MODEL, ...(comicCanvas ? { comicCanvas } : {}) });
}

export async function onRequest(context) {
  return handleImageRequest(context, false);
}

// Separate route for Image Studio only. Comic callers retain the owner-only route.
export async function onStudioImageRequest(context) {
  return handleImageRequest(context, true);
}

async function handleImageRequest({ request, env }, studioOnly) {
  if (request.method !== 'POST') return json({ error: 'method_not_allowed' }, 405);
  const origin = env.AIVEXUS_WEB_ORIGIN;
  if (!origin || new URL(request.url).origin !== origin ||
      request.headers.get('origin') !== origin ||
      request.headers.get('sec-fetch-site') === 'cross-site') {
    return json({ error: 'origin_forbidden' }, 403);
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
  const rawId = request.headers.get('x-aivexus-image-request-id');
  let requestId = validStudioImageRequestId(rawId) ? rawId : undefined;
  let comicKind = null;
  let comicTester = false;
  let reserve;
  let recordFailure;
  if (!owner) {
    if (!studioOnly) {
      // Dedicated tester comic bucket: portrait before story; panel with a
      // confirmed same-principal storyboard and bounded slot. Never reuse
      // the general Image Studio quota or its one-reference permission.
      const globalLimit = comicTesterGlobalLimit(env, 'visual');
      try {
        if (!await authorizedComicTester({ db: env.AIVEXUS_WEB_D1, principal: verified.principal,
          enabled: globalLimit > 0 && comicTesterGlobalLimit(env, 'story') > 0 })) return json({error:'owner_required'},403);
      } catch { return json({error:'storage_unavailable'},503); }
      comicKind = request.headers.get('x-aivexus-comic-kind');
      requestId = request.headers.get('x-aivexus-comic-request-id');
      const storyId = request.headers.get('x-aivexus-comic-story-id');
      const rawIndex = request.headers.get('x-aivexus-comic-panel-index');
      const panelIndex = typeof rawIndex === 'string' && /^[0-7]$/.test(rawIndex) ? Number(rawIndex) : null;
      if (!validStudioImageRequestId(requestId) || !['portrait','panel'].includes(comicKind) ||
          comicKind === 'panel' && (!validStudioImageRequestId(storyId) || panelIndex === null) ||
          comicKind === 'portrait' && (storyId !== null || rawIndex !== null)) return json({error:'invalid_image_request'},400);
      comicTester = true;
      reserve = () => reserveComicAttempt({db:env.AIVEXUS_WEB_D1, principal:verified.principal,
        requestId, kind:comicKind, globalLimit, storyId, panelIndex});
    } else {
    const globalLimit = studioTesterGlobalLimit(env, 'image');
    try {
      if (!await authorizedStudioTester({
        db: env.AIVEXUS_WEB_D1, principal: verified.principal,
        enabled: globalLimit > 0, studio: 'image',
        menuProfilesEnabled: env.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED === 'true',
      })) return json({ error: 'owner_required' }, 403);
    } catch { return json({ error: 'storage_unavailable' }, 503); }
    if (!requestId) return json({ error: 'invalid_image_request' }, 400);
    const reservation = { db: env.AIVEXUS_WEB_D1, principal: verified.principal, requestId, globalLimit,
      menuProfilesEnabled: env.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED === 'true', };
    reserve = () => reserveStudioImage(reservation);
    recordFailure = () => recordStudioImageFailure(reservation);
    }
  }
  const ai = env.AIVEXUS_WEB_BUILDER_AI;
  if (env.AIVEXUS_WEB_IMAGE_FREE_ENABLED !== 'true' || typeof ai?.run !== 'function') {
    return json({ error: 'free_image_route_disabled' }, 503);
  }
  if (!request.headers.get('content-type')?.startsWith('application/json')) {
    return json({ error: 'invalid_image_request' }, 415);
  }
  let input;
  try { input = await boundedJson(request); }
  catch { return json({ error: 'invalid_image_request' }, 400); }
  // The pilot is limited to Image Studio's single-reference operation.
  if ((studioOnly && input?.comicCanvas !== undefined) ||
      (reserve && !comicTester && input?.references !== undefined) ||
      (comicTester && comicKind === 'portrait' && (input?.comicCanvas !== undefined || input?.references !== undefined)) ||
      (comicTester && comicKind === 'panel' && input?.comicCanvas === undefined)) return json({ error: 'invalid_image_request' }, 400);
  return editReferenceImage(ai, input, { reserve, recordFailure, requestId, allowComicCanvas: comicTester && comicKind === 'panel' });
}
