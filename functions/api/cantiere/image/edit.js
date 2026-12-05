import { createCloudflareAccessPrincipalResolver } from
  '../../../../scripts/web/cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from '../../../../scripts/web/web_owner_role.mjs';

const MODEL = '@cf/black-forest-labs/flux-2-klein-4b';
const MAX_INPUT_BYTES = 1_500_000;
const MAX_OUTPUT_BASE64 = 4_000_000;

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

export async function editReferenceImage(ai, input) {
  const prompt = typeof input?.prompt === 'string' ? input.prompt.trim() : '';
  if (!prompt || prompt.length > 500 || typeof input?.reference !== 'string' ||
      input.reference.length > MAX_INPUT_BYTES) return json({ error: 'invalid_image_request' }, 400);
  let png;
  try {
    png = Uint8Array.from(atob(input.reference), ch => ch.charCodeAt(0));
  } catch {
    return json({ error: 'invalid_reference' }, 400);
  }
  const header = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82];
  if (png.length < 33 || !header.every((byte, index) => byte === png[index])) {
    return json({ error: 'invalid_reference' }, 400);
  }
  const dimensions = new DataView(png.buffer);
  const width = dimensions.getUint32(16);
  const height = dimensions.getUint32(20);
  if (width < 1 || height < 1 || width > 511 || height > 511) {
    return json({ error: 'invalid_reference_dimensions' }, 400);
  }
  const scale = Math.max(1, 256 / Math.min(width, height));
  const outputSide = side => Math.ceil(side * scale / 8) * 8;
  const outputWidth = outputSide(width);
  const outputHeight = outputSide(height);
  if (Math.max(outputWidth, outputHeight) > 1920) {
    return json({ error: 'unsupported_image_frame' }, 400);
  }
  const form = new FormData();
  form.set('prompt', [
    'Edit reference image 0 in place. Apply only the changes requested below.',
    'Keep the original framing, camera angle, perspective, and subject positions.',
    'For a portrait retouch, keep the same person, head pose, gaze, expression, facial proportions and unedited features.',
    'For changes to hair or facial hair, retain the original eyes, nose, ears and facial structure.',
    'Match the original lighting and preserve the background and other details unless an edit explicitly changes them.',
    `Requested edit: ${prompt}`,
  ].join('\n'));
  form.set('width', String(outputWidth));
  form.set('height', String(outputHeight));
  form.set('input_image_0', new Blob([png], { type: 'image/png' }), 'reference.png');
  const serialized = new Response(form);
  let image;
  try {
    const result = await ai.run(MODEL, {
      multipart: { body: serialized.body, contentType: serialized.headers.get('content-type') },
    });
    image = result?.image;
  } catch {
    return json({ error: 'image_provider_unavailable' }, 503);
  }
  if (typeof image !== 'string' || !image.length ||
      image.length > MAX_OUTPUT_BASE64 || !/^[A-Za-z0-9+/]+={0,2}$/.test(image)) {
    return json({ error: 'invalid_image_result' }, 502);
  }
  return json({ image, model: MODEL });
}

export async function onRequest({ request, env }) {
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
  if (!existingWebOwnerSubject({
    principal: verified.principal,
    configuredSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    configuredEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
  })) return json({ error: 'owner_required' }, 403);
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
  return editReferenceImage(ai, input);
}
