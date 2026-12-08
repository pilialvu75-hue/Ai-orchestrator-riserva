import { activeWebCustomerGrant } from './web_client_invitations.mjs';

// One explicitly authorized Access subject; never trust a name or browser flag.
export function studioTesterSubject(env) {
  return env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED === 'true' &&
    env.AIVEXUS_WEB_TESTER_STUDIO_ENABLED === 'true' &&
    typeof env.AIVEXUS_WEB_TESTER_STUDIO_SUBJECT === 'string' &&
    env.AIVEXUS_WEB_TESTER_STUDIO_SUBJECT.trim() !== ''
    ? env.AIVEXUS_WEB_TESTER_STUDIO_SUBJECT : null;
}
export async function authorizedStudioTester({ db, principal, configuredSubject }) {
  return Boolean(configuredSubject && principal?.subject === configuredSubject &&
    await activeWebCustomerGrant({ db, principal }));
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
