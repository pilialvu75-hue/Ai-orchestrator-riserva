import { TESTER_MENUS, PERSISTENT_TESTER_EXPIRY } from './web_tester_menu_registry.mjs';

// Operator controls are server-only. Capacity must be verified independently
// for both services; a positive cap is not itself a billing limit.
export const STUDIO_TESTER_DAILY_LIMIT = 10;
const MAX_STUDIO_GLOBAL_DAILY_LIMIT = 20;
export const validStudioGlobalLimit = value =>
  Number.isInteger(value) && value >= 1 && value <= MAX_STUDIO_GLOBAL_DAILY_LIMIT;

export function studioTesterGlobalLimit(env, studio) {
  if (env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED !== 'true' ||
      env.AIVEXUS_WEB_TESTER_STUDIO_ENABLED !== 'true' ||
      env.AIVEXUS_WEB_TESTER_ZERO_COST_VERIFIED !== 'true') return 0;
  let raw;
  if (studio === 'image' && env.AIVEXUS_WEB_IMAGE_FREE_ENABLED === 'true') {
    raw = env.AIVEXUS_WEB_TESTER_IMAGE_DAILY_GLOBAL_CAP;
  } else if (studio === 'cad' && env.AIVEXUS_WEB_CAD_RUNNER_ENABLED === 'true') {
    raw = env.AIVEXUS_WEB_TESTER_CAD_DAILY_GLOBAL_CAP;
  }
  return typeof raw === 'string' && /^[1-9][0-9]?$/.test(raw) &&
    validStudioGlobalLimit(Number(raw)) ? Number(raw) : 0;
}

const eligibleGrant = (subject, email, studio, menuProfilesEnabled) => {
  const identity = `i.customer_subject = ${subject} AND i.recipient_email = ${email}
    AND i.status = 'accepted' AND i.expires_at > unixepoch()`;
  const legacy = 'EXISTS (SELECT 1 FROM web_tester_studio_grants g WHERE g.invitation_id = i.invitation_id)';
  if (!menuProfilesEnabled) return `SELECT 1 FROM web_client_invitations i WHERE ${identity}
    AND i.expires_at != ${PERSISTENT_TESTER_EXPIRY} AND ${legacy}`;
  if (!['image', 'cad'].includes(studio)) throw new Error('Unsupported tester studio');
  return `SELECT 1 FROM web_client_invitations i WHERE ${identity} AND
    ((i.tester_menu_mask IS NULL AND ${legacy}) OR
      (i.tester_menu_mask IS NOT NULL AND (i.tester_menu_mask & ${TESTER_MENUS[studio]}) != 0))`;
};
export const studioTesterGrantExists = (subject, email, studio = 'image', menuProfilesEnabled = false) =>
  `EXISTS (${eligibleGrant(subject, email, studio, menuProfilesEnabled)})`;
export const studioTesterEmail = principal => principal?.verifiedBy === 'cloudflare-access-jwt' &&
  typeof principal.email === 'string' ? principal.email.trim().toLowerCase() : '';

export async function authorizedStudioTester({ db, principal, enabled, studio = 'image', menuProfilesEnabled = false }) {
  const email = studioTesterEmail(principal);
  if (enabled !== true || typeof principal?.subject !== 'string' || !principal.subject || !email) return false;
  const row = await db.prepare(`SELECT ${studioTesterGrantExists('?1', '?2', studio, menuProfilesEnabled)} AS permitted`)
    .bind(principal.subject, email).first();
  return row?.permitted === 1;
}

// Owner-only callers must pass the subject derived from the verified JWT.
const INVITE_ID = /^[a-f0-9]{8}-[a-f0-9]{4}-[1-8][a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
export async function readStudioPilot({ db, ownerSubject }) {
  const { results } = await db.prepare(`SELECT g.invitation_id AS invitationId
    FROM web_tester_studio_grants g JOIN web_client_invitations i ON i.invitation_id = g.invitation_id
    WHERE i.owner_subject = ?1 AND i.status = 'accepted'
      AND i.expires_at > unixepoch() AND i.customer_subject IS NOT NULL
    ORDER BY g.invitation_id`).bind(ownerSubject).all();
  return { ok: true, invitationIds: results.map(row => row.invitationId) };
}
export async function setStudioPilot({ db, ownerSubject, invitationId, granted, enabled, menuProfilesEnabled = false }) {
  if (typeof invitationId !== 'string' || !INVITE_ID.test(invitationId) ||
      typeof granted !== 'boolean') return { ok: false, error: 'invalid_request', httpStatus: 400 };
  if (!granted) {
    await db.prepare(`DELETE FROM web_tester_studio_grants WHERE invitation_id = ?1 AND invitation_id IN
      (SELECT invitation_id FROM web_client_invitations WHERE owner_subject = ?2)`).bind(invitationId, ownerSubject).run();
    return { ok: true, invitationId, granted };
  }
  if (enabled !== true) return { ok: false, error: 'studio_pilot_disabled', httpStatus: 503 };
  const row = await db.prepare(`INSERT INTO web_tester_studio_grants (invitation_id)
    SELECT invitation_id FROM web_client_invitations WHERE invitation_id = ?1
      AND owner_subject = ?2 AND status = 'accepted' AND customer_subject IS NOT NULL
      AND expires_at > unixepoch()
      AND expires_at != ${PERSISTENT_TESTER_EXPIRY}
      ${menuProfilesEnabled ? 'AND tester_menu_mask IS NULL' : ''}
    ON CONFLICT(invitation_id) DO UPDATE SET invitation_id = excluded.invitation_id
    RETURNING invitation_id AS invitationId`).bind(invitationId, ownerSubject).first();
  return row?.invitationId === invitationId ? { ok: true, invitationId, granted } :
    { ok: false, error: 'invitation_not_found', httpStatus: 404 };
}
const paris = new Intl.DateTimeFormat('en-CA', {
  timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit',
});
export function studioQuotaDay(now = new Date()) {
  const parts = Object.fromEntries(paris.formatToParts(now).map(p => [p.type, p.value]));
  return parts.year + '-' + parts.month + '-' + parts.day;
}
export const validStudioImageRequestId = id => typeof id === 'string' && /^[A-Za-z0-9_-]{20,64}$/.test(id);

// Single atomic write enforces the active grant, personal cap, global cap and
// idempotency before any provider dispatch, even under concurrent requests.
export async function reserveStudioImage({ db, principal, requestId, globalLimit, now = new Date(), menuProfilesEnabled = false }) {
  const subject = principal?.subject;
  const email = studioTesterEmail(principal);
  if (!subject || !email || !validStudioImageRequestId(requestId)) return 'invalid';
  if (!validStudioGlobalLimit(globalLimit)) return 'disabled';
  const day = studioQuotaDay(now);
  const row = await db.prepare(`INSERT INTO web_tester_image_usage (quota_day, subject, request_id)
    SELECT ?1, ?2, ?3
    WHERE ${studioTesterGrantExists('?2', '?4', 'image', menuProfilesEnabled)}
      AND (SELECT COUNT(*) FROM web_tester_image_usage AS u
        WHERE u.subject = ?2 AND u.quota_day = ?1
        AND NOT EXISTS (SELECT 1 FROM web_tester_image_failures AS f
          WHERE f.subject = u.subject AND f.request_id = u.request_id)) < ?5
      AND (SELECT COUNT(*) FROM web_tester_image_usage WHERE quota_day = ?1) < ?6
    ON CONFLICT(subject, request_id) DO NOTHING RETURNING request_id`)
    .bind(day, subject, requestId, email, STUDIO_TESTER_DAILY_LIMIT, globalLimit).first();
  if (row?.request_id === requestId) return 'reserved';
  if (!await authorizedStudioTester({ db, principal, enabled: true, studio: 'image', menuProfilesEnabled })) return 'denied';
  const existing = await db.prepare('SELECT 1 AS seen FROM web_tester_image_usage WHERE subject = ?1 AND request_id = ?2')
    .bind(subject, requestId).first();
  return existing?.seen === 1 ? 'duplicate' : 'quota';
}

// Keep failed provider attempts in the global spend cap and in idempotency
// history, but exclude them from the customer's personal generation quota.
export async function recordStudioImageFailure({ db, principal, requestId }) {
  const subject = principal?.subject;
  if (!subject || !studioTesterEmail(principal) || !validStudioImageRequestId(requestId)) return;
  await db.prepare(`INSERT INTO web_tester_image_failures (subject, request_id)
    SELECT subject, request_id FROM web_tester_image_usage
    WHERE subject = ?1 AND request_id = ?2
    ON CONFLICT(subject, request_id) DO NOTHING RETURNING request_id`)
    .bind(subject, requestId).first();
}
