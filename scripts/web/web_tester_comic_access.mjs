import { TESTER_MENUS } from './web_tester_menu_registry.mjs';
import { studioTesterEmail, studioQuotaDay, validStudioGlobalLimit,
  validStudioImageRequestId, STUDIO_TESTER_DAILY_LIMIT } from './web_tester_studio_access.mjs';

export function comicTesterGlobalLimit(env, kind) {
  if (!['story','visual'].includes(kind) ||
      env.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED !== 'true' ||
      env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED !== 'true' ||
      env.AIVEXUS_WEB_TESTER_STUDIO_ENABLED !== 'true' ||
      env.AIVEXUS_WEB_TESTER_ZERO_COST_VERIFIED !== 'true' ||
      env.AIVEXUS_WEB_TESTER_COMIC_ZERO_COST_VERIFIED !== 'true' ||
      env.AIVEXUS_WEB_BUILDER_FREE_ENABLED !== 'true' ||
      env.AIVEXUS_WEB_IMAGE_FREE_ENABLED !== 'true') return 0;
  const raw = env[kind === 'story' ? 'AIVEXUS_WEB_TESTER_COMIC_STORY_DAILY_GLOBAL_CAP' :
    'AIVEXUS_WEB_TESTER_COMIC_VISUAL_DAILY_GLOBAL_CAP'];
  return typeof raw === 'string' && /^[1-9][0-9]?$/.test(raw) &&
    validStudioGlobalLimit(Number(raw)) ? Number(raw) : 0;
}

const eligible = (subject, email) => `EXISTS (
  SELECT 1 FROM web_client_invitations i WHERE i.customer_subject = ${subject}
    AND i.recipient_email = ${email} AND i.status = 'accepted' AND i.expires_at > unixepoch()
    AND ( (i.tester_menu_mask IS NOT NULL AND (i.tester_menu_mask & ${TESTER_MENUS.comic}) != 0)
      OR (i.tester_menu_mask IS NULL AND EXISTS (SELECT 1 FROM web_tester_legacy_comic_grants g
         WHERE g.invitation_id = i.invitation_id)) ))`;

export async function authorizedComicTester({ db, principal, enabled }) {
  const subject = principal?.subject, email = studioTesterEmail(principal);
  if (!enabled || typeof subject !== 'string' || !subject || !email) return false;
  const row = await db.prepare(`SELECT ${eligible('?1', '?2')} AS permitted`).bind(subject, email).first();
  return row?.permitted === 1;
}

// Exact owner and legacy invitation only; never amend a modern menu mask.
export async function setLegacyComicGrant({db, ownerSubject, invitationId, granted, enabled}) {
  if (typeof invitationId !== 'string' || !/^[a-f0-9-]{36}$/.test(invitationId) ||
      typeof granted !== 'boolean') return {ok:false, error:'invalid_request', httpStatus:400};
  if (!granted) {
    await db.prepare(`DELETE FROM web_tester_legacy_comic_grants WHERE invitation_id = ?1 AND invitation_id IN
      (SELECT invitation_id FROM web_client_invitations WHERE owner_subject=?2 AND tester_menu_mask IS NULL)`)
      .bind(invitationId,ownerSubject).run();
    return {ok:true, invitationId, granted};
  }
  if (!enabled) return {ok:false,error:'studio_pilot_disabled',httpStatus:503};
  const row = await db.prepare(`INSERT INTO web_tester_legacy_comic_grants(invitation_id)
    SELECT invitation_id FROM web_client_invitations WHERE invitation_id=?1 AND owner_subject=?2
      AND tester_menu_mask IS NULL AND status='accepted' AND customer_subject IS NOT NULL AND expires_at>unixepoch()
    ON CONFLICT(invitation_id) DO UPDATE SET invitation_id=excluded.invitation_id
    RETURNING invitation_id AS invitationId`).bind(invitationId,ownerSubject).first();
  return row?.invitationId === invitationId ? {ok:true,invitationId,granted} :
    {ok:false,error:'invitation_not_found',httpStatus:404};
}
export async function readLegacyComicGrants({db,ownerSubject}) {
  const rows = await db.prepare(`SELECT g.invitation_id AS invitationId FROM web_tester_legacy_comic_grants g
    JOIN web_client_invitations i ON i.invitation_id=g.invitation_id
    WHERE i.owner_subject=?1 AND i.tester_menu_mask IS NULL AND i.status='accepted'
      AND i.customer_subject IS NOT NULL AND i.expires_at>unixepoch()`).bind(ownerSubject).all();
  return rows.results.map(row => row.invitationId);
}

// Story and visual buckets are independent. Portraits count as visuals;
// panels must reference a completed same-subject story and bounded index.
export async function reserveComicAttempt({db, principal, requestId, kind, globalLimit,
    panelCount = 0, storyId = null, panelIndex = null, now = new Date()}) {
  const subject = principal?.subject, email = studioTesterEmail(principal);
  if (!subject || !email || !validStudioImageRequestId(requestId) ||
      !['story','portrait','panel'].includes(kind)) return 'invalid';
  if (!validStudioGlobalLimit(globalLimit)) return 'disabled';
  if (kind === 'story' && (!Number.isInteger(panelCount) || panelCount < 1 || panelCount > 8)) return 'invalid';
  if (kind === 'panel' && (!validStudioImageRequestId(storyId) || !Number.isInteger(panelIndex) || panelIndex < 0 || panelIndex > 7)) return 'invalid';
  const day = studioQuotaDay(now);
  const grouping = kind === 'story' ? "kind='story'" : "kind IN ('portrait','panel')";
  const storyGate = kind === 'panel' ? `AND EXISTS (
    SELECT 1 FROM web_tester_comic_usage s WHERE s.subject=?2 AND s.request_id=?8
      AND s.kind='story' AND s.story_ready=1 AND s.quota_day=?1 AND ?9 < s.panel_count)` : '';
  const row=await db.prepare(`INSERT INTO web_tester_comic_usage(quota_day,subject,request_id,kind,panel_count)
    SELECT ?1,?2,?3,?4,?5 WHERE ${eligible('?2','?6')}
      AND (SELECT COUNT(*) FROM web_tester_comic_usage WHERE quota_day=?1 AND subject=?2 AND ${grouping}) < ${STUDIO_TESTER_DAILY_LIMIT}
      AND (SELECT COUNT(*) FROM web_tester_comic_usage WHERE quota_day=?1 AND ${grouping}) < ?7
      ${storyGate}
    ON CONFLICT(subject,request_id) DO NOTHING RETURNING request_id`)
    .bind(day,subject,requestId,kind,panelCount,email,globalLimit,
      ...(kind === 'panel' ? [storyId,panelIndex] : [])).first();
  if (row?.request_id === requestId) return 'reserved';
  if (!await authorizedComicTester({db,principal,enabled:true})) return 'denied';
  const existing=await db.prepare('SELECT 1 AS seen FROM web_tester_comic_usage WHERE subject=?1 AND request_id=?2').bind(subject,requestId).first();
  if (existing?.seen===1) return 'duplicate';
  if (kind === 'panel') {
    const story = await db.prepare("SELECT panel_count,story_ready FROM web_tester_comic_usage WHERE subject=?1 AND request_id=?2 AND kind='story' AND quota_day=?3").bind(subject,storyId,day).first();
    if (!story || story.story_ready !== 1 || panelIndex >= story.panel_count) return 'invalid';
  }
  return 'quota';
}
export async function markComicStoryReady({db,principal,requestId}) {
  if (!validStudioImageRequestId(requestId) || !await authorizedComicTester({db,principal,enabled:true})) return false;
  const result=await db.prepare("UPDATE web_tester_comic_usage SET story_ready=1 WHERE subject=?1 AND request_id=?2 AND kind='story'").bind(principal.subject,requestId).run();
  return Number(result?.meta?.changes ?? result?.changes ?? 0) === 1;
}
