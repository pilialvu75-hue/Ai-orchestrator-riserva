import { createCloudflareAccessPrincipalResolver } from
  '../../../../scripts/web/cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from '../../../../scripts/web/web_owner_role.mjs';

import { authorizedStudioTester, reserveStudioImage, studioTesterGlobalLimit, validStudioImageRequestId } from
  '../../../../scripts/web/web_tester_studio_access.mjs';

const MODEL = '@cf/black-forest-labs/flux-2-klein-4b';
const MAX_INPUT_BYTES = 5_500_000;
const MAX_OUTPUT_BASE64 = 4_000_000;
// Allowlisted compositions stay within the existing 512px per-side budget.
const STUDIO_SIZES = Object.freeze({
  '1:1': [512, 512], '4:3': [512, 384], '3:4': [384, 512],
  '16:9': [512, 288], '9:16': [288, 512],
});

function json(data, status = 200) {
  return Response.json(data, {
    status,
    headers: { 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' },
  });
}

async function boundedJson(request) {
  const reader = request.body.getReader();
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let length = 0;
  let text = '';
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) return JSON.parse(text + decoder.decode());
      length += value.length;
      if (length > MAX_INPUT_BYTES) throw new RangeError('Image request too large');
      text += decoder.decode(value, { stream: true });
    }
  } finally {
    await reader.cancel().catch(() => {});
    reader.releaseLock();
  }
}

export async function editReferenceImage(ai, input, { reserve, allowAspectRatio = false } = {}) {
  const aspectRatio = input?.aspectRatio;
  if (aspectRatio !== undefined && (!allowAspectRatio || typeof aspectRatio !== 'string' ||
      !Object.hasOwn(STUDIO_SIZES, aspectRatio))) {
    return json({ error: 'invalid_image_aspect_ratio' }, 400);
  }
  const prompt = typeof input?.prompt === 'string' ? input.prompt.trim() : '';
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
  const outputSide = side => Math.max(256, Math.ceil(side / 8) * 8);
  const form = new FormData();
  form.set('prompt', prompt);
  const [outputWidth, outputHeight] = aspectRatio === undefined
    ? [outputSide(images[0].width), outputSide(images[0].height)]
    : STUDIO_SIZES[aspectRatio];
  form.set('width', String(outputWidth));
  form.set('height', String(outputHeight));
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
      if (reservation === 'denied') return json({ error: 'owner_required' }, 403);
      if (reservation !== 'reserved') return json({ error: 'studio_daily_quota_exceeded' }, 429);
    } catch { return json({ error: 'storage_unavailable' }, 503); }
  }
  // Only provider-declared, structured BFL statuses are diagnostic. Do not
  // infer moderation from HTTP status, free-text errors or the user's prompt.
  const explicitlyModerated = status =>
    status === 'Request Moderated' || status === 'Content Moderated';
  let image;
  try {
    const result = await ai.run(MODEL, {
      multipart: { body: serialized.body, contentType: serialized.headers.get('content-type') },
    });
    if (explicitlyModerated(result?.status)) {
      return json({ error: 'image_moderated' }, 422);
    }
    image = result?.image;
  } catch (error) {
    if (explicitlyModerated(error?.status)) {
      return json({ error: 'image_moderated' }, 422);
    }
    return json({ error: 'image_provider_unavailable' }, 503);
  }
  if (typeof image !== 'string' || !image.length ||
      image.length > MAX_OUTPUT_BASE64 || !/^[A-Za-z0-9+/]+={0,2}$/.test(image)) {
    return json({ error: 'invalid_image_result' }, 502);
  }
  return json({ image, model: MODEL });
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
  let reserve;
  if (!owner) {
    if (!studioOnly) return json({ error: 'owner_required' }, 403);
    const globalLimit = studioTesterGlobalLimit(env, 'image');
    try {
      if (!await authorizedStudioTester({
        db: env.AIVEXUS_WEB_D1, principal: verified.principal,
        enabled: globalLimit > 0,
      })) return json({ error: 'owner_required' }, 403);
    } catch { return json({ error: 'storage_unavailable' }, 503); }
    const requestId = request.headers.get('x-aivexus-image-request-id');
    if (!validStudioImageRequestId(requestId)) return json({ error: 'invalid_image_request' }, 400);
    reserve = () => reserveStudioImage({ db: env.AIVEXUS_WEB_D1, principal: verified.principal, requestId, globalLimit });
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
  if (reserve && input?.references !== undefined) return json({ error: 'invalid_image_request' }, 400);
  return editReferenceImage(ai, input, { reserve, allowAspectRatio: studioOnly });
}
