// The operator's independent free-capacity gate is separate from the owner's
// selection of one already accepted invitation. Neither trusts a browser role.
export function studioTesterEnabled(env) {
  return env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED === 'true' &&
    env.AIVEXUS_WEB_TESTER_STUDIO_ENABLED === 'true';
}
export async function authorizedStudioTester({ db, principal, enabled }) {
  if (enabled !== true || principal?.verifiedBy !== 'cloudflare-access-jwt' ||
      typeof principal.subject !== 'string' || !principal.subject ||
      typeof principal.email !== 'string' || !principal.email.trim()) return false;
  const row = await db.prepare(`SELECT 1 AS permitted
    FROM web_tester_studio_pilot p JOIN web_client_invitations i ON i.invitation_id = p.invitation_id
    WHERE p.singleton = 1 AND i.customer_subject = ?1 AND i.recipient_email = ?2
      AND i.status = 'accepted' AND i.expires_at > unixepoch()
    LIMIT 1`).bind(principal.subject, principal.email.trim().toLowerCase()).first();
  return row?.permitted === 1;
}

// Owner-only callers must pass the subject derived from the verified JWT.
const INVITE_ID = /^[a-f0-9]{8}-[a-f0-9]{4}-[1-8][a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
export async function readStudioPilot({ db, ownerSubject }) {
  const row = await db.prepare(`SELECT p.invitation_id AS invitationId
    FROM web_tester_studio_pilot p JOIN web_client_invitations i ON i.invitation_id = p.invitation_id
    WHERE p.singleton = 1 AND i.owner_subject = ?1 AND i.status = 'accepted'
      AND i.expires_at > unixepoch() AND i.customer_subject IS NOT NULL`).bind(ownerSubject).first();
  return { ok: true, invitationId: row?.invitationId ?? null };
}
export async function setStudioPilot({ db, ownerSubject, invitationId, enabled }) {
  if (invitationId === null) {
    await db.prepare(`DELETE FROM web_tester_studio_pilot WHERE singleton = 1 AND invitation_id IN
      (SELECT invitation_id FROM web_client_invitations WHERE owner_subject = ?1)`).bind(ownerSubject).run();
    return { ok: true, invitationId: null };
  }
  if (typeof invitationId !== 'string' || !INVITE_ID.test(invitationId))
    return { ok: false, error: 'invalid_request', httpStatus: 400 };
  if (enabled !== true) return { ok: false, error: 'studio_pilot_disabled', httpStatus: 503 };
  const row = await db.prepare(`INSERT INTO web_tester_studio_pilot (singleton, invitation_id)
    SELECT 1, invitation_id FROM web_client_invitations WHERE invitation_id = ?1
      AND owner_subject = ?2 AND status = 'accepted' AND customer_subject IS NOT NULL
      AND expires_at > unixepoch()
    ON CONFLICT(singleton) DO UPDATE SET invitation_id = excluded.invitation_id
    WHERE web_tester_studio_pilot.invitation_id IN
      (SELECT invitation_id FROM web_client_invitations WHERE owner_subject = ?2)
    RETURNING invitation_id AS invitationId`).bind(invitationId, ownerSubject).first();
  return row?.invitationId === invitationId ? { ok: true, invitationId } :
    { ok: false, error: 'invitation_not_found', httpStatus: 404 };
}
const paris = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit',
});
export function studioQuotaDay(now = new Date()) {
  const parts = Object.fromEntries(paris.formatToParts(now).map(p => [p.type, p.value]));
  return parts.year + '-' + parts.month + '-' + parts.day;
}
// Atomic D1 statement; only a validated request may consume a slot.
// Count all pilot subjects together to prevent a configuration change bypassing the daily cap.
export const validStudioImageRequestId = id => typeof id === 'string' && /^[A-Za-z0-9_-]{20,64}$/.test(id);

export async function reserveStudioImage({ db, subject, requestId, now = new Date() }) {
  if (!subject || !validStudioImageRequestId(requestId)) return 'invalid';
  const day = studioQuotaDay(now);
  const row = await db.prepare(`INSERT INTO web_tester_image_usage (quota_day, subject, request_id)
    SELECT ?1, ?2, ?3
    WHERE (SELECT COUNT(*) FROM web_tester_image_usage WHERE quota_day = ?1) < 10
    ON CONFLICT(subject, request_id) DO NOTHING RETURNING request_id`).bind(day, subject, requestId).first();
  if (row?.request_id === requestId) return 'reserved';
  const existing = await db.prepare('SELECT 1 AS seen FROM web_tester_image_usage WHERE subject = ?1 AND request_id = ?2')
    .bind(subject, requestId).first();
  return existing?.seen === 1 ? 'duplicate' : 'quota';
}
