export const MAX_IMAGE_EDIT_JSON_BYTES = 1_500_000;
export const IMAGE_EDIT_MODEL = '@cf/black-forest-labs/flux-2-klein-4b';

export async function editWebImage({ request, db, imageAi }) {
  const { prompt, image } = request;
  const instruction = typeof prompt === 'string' ? prompt.trim() : '';
  if (Object.keys(request).length !== 2 || !instruction || instruction.length > 2000 ||
      typeof image !== 'string' || image.length > 1_450_000 || !/^[A-Za-z0-9+/]+={0,2}$/.test(image)) {
    return { ok: false, reason: 'invalid_request' };
  }
  let bytes;
  try { bytes = Uint8Array.from(atob(image), char => char.charCodeAt(0)); }
  catch { return { ok: false, reason: 'invalid_request' }; }
  if (bytes.length < 33 || [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]
    .some((value, i) => value !== bytes[i])) return { ok: false, reason: 'invalid_request' };
  const header = new DataView(bytes.buffer);
  const width = header.getUint32(16), height = header.getUint32(20);
  if ([width, height].some(size => size < 1 || size > 512)) {
    return { ok: false, reason: 'invalid_request' };
  }
  if (typeof imageAi?.run !== 'function') return { ok: false, reason: 'image_edit_unavailable' };
  const reservation = await db.prepare(`
    INSERT INTO web_image_edit_quota (day, uses) VALUES (date('now'), 1)
    ON CONFLICT(day) DO UPDATE SET uses = uses + 1 WHERE uses < 5
    RETURNING uses
  `).first();
  if (!reservation) return { ok: false, reason: 'generation_quota_exceeded' };

  const form = new FormData();
  form.set('prompt', 'Edit the input photo as requested. Preserve unrelated regions, identity, lighting and perspective. Make the result look like a coherent photograph.\n\n' + instruction);
  form.set('input_image_0', new Blob([bytes], { type: 'image/png' }), 'photo.png');
  const outputSize = size => String(Math.max(256, Math.round(size / 16) * 16));
  form.set('width', outputSize(width));
  form.set('height', outputSize(height));
  const body = new Response(form);
  const result = await imageAi.run(IMAGE_EDIT_MODEL, {
    multipart: { body: body.body, contentType: body.headers.get('content-type') },
  });
  const edited = result?.image;
  if (typeof edited !== 'string' || edited.length > 5_000_000 ||
      !/^[A-Za-z0-9+/]+={0,2}$/.test(edited)) {
    return { ok: false, reason: 'image_edit_unavailable' };
  }
  const type = edited.startsWith('iVBORw0KGgo') ? 'image/png'
    : edited.startsWith('/9j/') ? 'image/jpeg' : null;
  return type && edited !== image
    ? { ok: true, image: edited, type }
    : { ok: false, reason: 'image_edit_unavailable' };
}
