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
export async function reserveStudioImage({ db, subject, now = new Date() }) {
  const day = studioQuotaDay(now);
  const row = await db.prepare(`INSERT INTO web_tester_image_usage (quota_day, used)
    VALUES (?1, 1)
    ON CONFLICT(quota_day) DO UPDATE SET used = used + 1 WHERE used < 10
    RETURNING used`).bind(day).first();
  return Number.isInteger(row?.used) && row.used >= 1 && row.used <= 10;
}
