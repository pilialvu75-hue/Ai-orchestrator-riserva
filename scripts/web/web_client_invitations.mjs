// AIVEXUS Web-only client onboarding, exclusively behind Cloudflare Access.
// An owner invite is not an Access policy: both verified identity AND an
// accepted unexpired invitation are required to use client workspaces.
// This code never sends email, generates a paid provider request, or grants
// admin privileges.
import { createCloudflareAccessPrincipalResolver } from './cloudflare_access_principal_resolver.mjs';
import { existingWebOwnerSubject } from './web_owner_role.mjs';

import { readStudioPilot, setStudioPilot } from './web_tester_studio_access.mjs';
import { readLegacyComicGrants, setLegacyComicGrant } from './web_tester_comic_access.mjs';

const ID = /^[a-f0-9]{8}-[a-f0-9]{4}-[1-8][a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i;
const EMAIL = /^[^\s@<>]{1,64}@[a-z0-9.-]+\.[a-z]{2,}$/i;
const MAX_BODY = 2048;
import { DEFAULT_TESTER_MENUS, testerMenuMask, testerMenus } from './web_tester_menu_registry.mjs';
const OPERATIONS = new Set(['create', 'list', 'claim', 'revoke', 'status', 'presence', 'pilot_read', 'pilot_write']);

function normalizedEmail(value) {
  if (typeof value !== 'string' || value.length > 254) return null;
  const email = value.trim().toLowerCase();
  return EMAIL.test(email) && !email.includes('..') ? email : null;
}
function result(status, data) {
  return new Response(JSON.stringify({ version: 1, ...data }), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
    },
  });
}
const deny = (status, error) => result(status, { ok: false, error });
function changes(value) {
  return Number(value?.meta?.changes ?? value?.changes ?? 0);
}

async function profileSchemaPresent(db) {
  const row=await db.prepare("SELECT COUNT(*) AS profileSchema FROM sqlite_master WHERE type='table' AND name='web_tester_profile_invitations'").bind().first();
  if (row?.profileSchema !== 0 && row?.profileSchema !== 1) throw new Error('D1 schema unavailable');
  return row.profileSchema===1;
}

export async function activeWebCustomerGrant({ db, principal }) {
  const email = normalizedEmail(principal?.email);
  if (!email || principal?.verifiedBy !== 'cloudflare-access-jwt' ||
      typeof principal.subject !== 'string' || !principal.subject) return false;
  const row = await db.prepare(`SELECT 1 AS permitted FROM web_client_invitations
    WHERE customer_subject=?1 AND recipient_email=?2 AND status='accepted'
      AND expires_at>unixepoch() LIMIT 1`).bind(principal.subject,email).first();
  return row?.permitted===1;
}

// Modern testers do not participate in the ordinary customer role. This is
// the only explicit lookup for the separate accepted tester membership.
export async function activeWebTesterProfile({ db, principal }) {
  const email=normalizedEmail(principal?.email);
  if (!email || principal?.verifiedBy !== 'cloudflare-access-jwt' ||
      typeof principal.subject !== 'string' || !principal.subject) return null;
  return await db.prepare(`SELECT tester_menu_mask AS menuMask FROM web_tester_profile_invitations
    WHERE customer_subject=?1 AND recipient_email=?2 AND status='accepted' LIMIT 1`)
    .bind(principal.subject,email).first() ?? null;
}

export async function createWebClientInvitation({ db, ownerSubject, email, expiresDays, menuProfilesEnabled = false, menus }) {
  const recipient=normalizedEmail(email);
  if (!ownerSubject || !recipient || !Number.isInteger(expiresDays) || expiresDays<1 || expiresDays>30) {
    return {ok:false,error:'invalid_request',httpStatus:400};
  }
  if (!menuProfilesEnabled && await profileSchemaPresent(db)) return {ok:false,error:'tester_profiles_disabled',httpStatus:503};
  const mask=menuProfilesEnabled ? testerMenuMask(menus===undefined ? DEFAULT_TESTER_MENUS : menus) : null;
  if ((menuProfilesEnabled && mask===null) || (!menuProfilesEnabled && menus!==undefined)) {
    return {ok:false,error:'invalid_request',httpStatus:400};
  }
  const id=crypto.randomUUID();
  const expiresAt=Math.floor(Date.now()/1000)+expiresDays*86400;
  const legacyActive="status != 'revoked' AND expires_at > unixepoch()";
  const profileActive="(status='accepted' OR (status='pending' AND expires_at>unixepoch()))";
  const saved=await db.prepare(menuProfilesEnabled ? `
    INSERT INTO web_tester_profile_invitations
      (invitation_id,owner_subject,recipient_email,status,expires_at,tester_menu_mask)
    SELECT ?1,?2,?3,'pending',unixepoch()+?4,?5
    WHERE (SELECT COUNT(*) FROM web_client_invitations WHERE owner_subject=?2 AND ${legacyActive})
      +(SELECT COUNT(*) FROM web_tester_profile_invitations WHERE owner_subject=?2 AND ${profileActive}) < 100
    AND NOT EXISTS (SELECT 1 FROM web_client_invitations WHERE owner_subject=?2 AND recipient_email=?3 AND ${legacyActive})
    AND NOT EXISTS (SELECT 1 FROM web_tester_profile_invitations WHERE owner_subject=?2 AND recipient_email=?3 AND ${profileActive})
  ` : `
    INSERT INTO web_client_invitations
      (invitation_id,owner_subject,recipient_email,status,expires_at)
    SELECT ?1,?2,?3,'pending',unixepoch()+?4
    WHERE (SELECT COUNT(*) FROM web_client_invitations WHERE owner_subject=?2 AND ${legacyActive})<100
      AND NOT EXISTS (SELECT 1 FROM web_client_invitations WHERE owner_subject=?2 AND recipient_email=?3 AND ${legacyActive})
  `).bind(id,ownerSubject,recipient,expiresDays*86400,...(menuProfilesEnabled?[mask]:[])).run();
  if (changes(saved)!==1) return {ok:false,error:'invitation_conflict_or_limit',httpStatus:409};
  return {ok:true,invitationId:id,recipientEmail:recipient,status:'pending',expiresAt:new Date(expiresAt*1000).toISOString(),
    ...(menuProfilesEnabled?{menus:testerMenus(mask),persistsAfterAcceptance:true}:{})};
}

export async function listWebClientInvitations({ db, ownerSubject, menuProfilesEnabled = false }) {
  const legacy=`SELECT invitation_id AS invitationId, recipient_email AS recipientEmail,
    CASE WHEN status!='revoked' AND expires_at<=unixepoch() THEN 'expired' ELSE status END AS status,
    created_at AS createdAt,expires_at AS expiresAt,last_seen_at AS lastSeenAt,
    CASE WHEN status='accepted' AND expires_at>unixepoch() AND last_seen_at>=unixepoch()-150 THEN 1 ELSE 0 END AS online,
    CASE WHEN customer_subject IS NULL THEN 0 ELSE 1 END AS linked,NULL AS menuMask,
    CASE WHEN status!='revoked' AND expires_at>unixepoch() THEN 1 ELSE 0 END AS active
    FROM web_client_invitations WHERE owner_subject=?1`;
  const profiled=`SELECT invitation_id AS invitationId,recipient_email AS recipientEmail,
    CASE WHEN status='pending' AND expires_at<=unixepoch() THEN 'expired' ELSE status END AS status,
    created_at AS createdAt,expires_at AS expiresAt,last_seen_at AS lastSeenAt,
    CASE WHEN status='accepted' AND last_seen_at>=unixepoch()-150 THEN 1 ELSE 0 END AS online,
    CASE WHEN customer_subject IS NULL THEN 0 ELSE 1 END AS linked,tester_menu_mask AS menuMask,
    CASE WHEN status='accepted' OR (status='pending' AND expires_at>unixepoch()) THEN 1 ELSE 0 END AS active
    FROM web_tester_profile_invitations WHERE owner_subject=?1`;
  const profileSchema = menuProfilesEnabled || await profileSchemaPresent(db);
  const rows=await db.prepare(`SELECT * FROM (${legacy}${profileSchema?' UNION ALL '+profiled:''})
    ORDER BY active DESC,createdAt DESC,invitationId DESC LIMIT 100`).bind(ownerSubject).all();
  const data=Array.isArray(rows)?rows:rows?.results;
  if (!Array.isArray(data)) throw new Error('D1 query failed');
  return {ok:true,...(profileSchema?{menuProfilesEnabled,menuProfileSchema:true}:{}),invitations:data.map(x=>({
    invitationId:x.invitationId,recipientEmail:x.recipientEmail,status:x.status,linked:x.linked===1,online:x.online===1,
    lastSeenAt:x.lastSeenAt==null?null:new Date(x.lastSeenAt*1000).toISOString(),
    createdAt:new Date(x.createdAt*1000).toISOString(),expiresAt:new Date(x.expiresAt*1000).toISOString(),
    ...(profileSchema&&x.menuMask!=null?{menus:testerMenus(x.menuMask),persistsAfterAcceptance:true}:{})
  }))};
}

async function updateClientPresence({ db, principal, menuProfilesEnabled = false }) {
  const email=normalizedEmail(principal.email);
  const legacy=await activeWebCustomerGrant({ db, principal });
  const modern=menuProfilesEnabled ? await activeWebTesterProfile({db,principal}) : null;
  if (!email || (!legacy && !modern)) return {ok:false,error:'client_access_required',httpStatus:403};
  if (modern) {
    await db.prepare(`UPDATE web_tester_profile_invitations SET last_seen_at=unixepoch()
      WHERE customer_subject=?1 AND recipient_email=?2 AND status='accepted'
        AND (last_seen_at IS NULL OR last_seen_at<=unixepoch()-45)`).bind(principal.subject,email).run();
  } else {
    await db.prepare(`UPDATE web_client_invitations SET last_seen_at=unixepoch()
      WHERE customer_subject=?1 AND recipient_email=?2 AND status='accepted' AND expires_at>unixepoch()
        AND (last_seen_at IS NULL OR last_seen_at<=unixepoch()-45)`).bind(principal.subject,email).run();
  }
  return {ok:true};
}
export async function revokeWebClientInvitation({db,ownerSubject,invitationId,menuProfilesEnabled=false}) {
  if (!ID.test(invitationId??'')) return {ok:false,error:'invalid_request',httpStatus:400};
  if (menuProfilesEnabled || await profileSchemaPresent(db)) {
    const modern=await db.prepare(`UPDATE web_tester_profile_invitations SET status='revoked'
      WHERE owner_subject=?1 AND invitation_id=?2 AND status!='revoked'`).bind(ownerSubject,invitationId).run();
    if (changes(modern)===1) return {ok:true,status:'revoked'};
  }
  const saved=await db.prepare(`UPDATE web_client_invitations SET status='revoked'
    WHERE owner_subject=?1 AND invitation_id=?2 AND status!='revoked'`).bind(ownerSubject,invitationId).run();
  return changes(saved)===1?{ok:true,status:'revoked'}:{ok:false,error:'invitation_not_found',httpStatus:404};
}

export async function claimWebClientInvitation({ db, principal, invitationId, menuProfilesEnabled = false }) {
  const email=normalizedEmail(principal?.email);
  if (!ID.test(invitationId??'') || !email || principal?.verifiedBy!=='cloudflare-access-jwt' ||
      typeof principal?.subject!=='string' || !principal.subject) return {ok:false,error:'invalid_request',httpStatus:400};
  if (menuProfilesEnabled) {
    const modern=await db.prepare(`UPDATE web_tester_profile_invitations
      SET status='accepted',customer_subject=?1,accepted_at=unixepoch()
      WHERE invitation_id=?2 AND recipient_email=?3 AND owner_subject!=?1 AND customer_subject IS NULL
        AND status='pending' AND expires_at>unixepoch()
      RETURNING invitation_id AS invitationId,expires_at AS expiresAt`).bind(principal.subject,invitationId,email).first();
    if (modern) return {ok:true,status:'accepted',expiresAt:new Date(modern.expiresAt*1000).toISOString(),persistsAfterAcceptance:true};
  }
  // Old handlers cannot accept modern invitations: no row in this table.
  const row=await db.prepare(`UPDATE web_client_invitations
    SET status='accepted',customer_subject=?1,accepted_at=unixepoch()
    WHERE invitation_id=?2 AND recipient_email=?3 AND owner_subject!=?1 AND customer_subject IS NULL
      AND status='pending' AND expires_at>unixepoch()
    RETURNING invitation_id AS invitationId,expires_at AS expiresAt`).bind(principal.subject,invitationId,email).first();
  if (!row) return {ok:false,error:'invitation_not_found',httpStatus:404};
  return {ok:true,status:'accepted',expiresAt:new Date(row.expiresAt*1000).toISOString()};
}

async function boundedBody(request) {
  if (!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(
    request.headers.get('content-type') || '')) return null;
  if (Number(request.headers.get('content-length') || 0) > MAX_BODY) return null;
  const reader = request.body?.getReader?.();
  if (!reader) return null;
  const chunks = [];
  let n = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      n += value.byteLength;
      if (n > MAX_BODY) return null;
      chunks.push(value);
    }
    if (n === 0) return null;
    const bytes = new Uint8Array(n);
    let i = 0;
    for (const part of chunks) { bytes.set(part, i); i += part.byteLength; }
    const obj = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
    return obj && typeof obj === 'object' && !Array.isArray(obj) ? obj : null;
  } catch (_) { return null; }
  finally { reader.releaseLock(); }
}

export function createWebCustomerAccessHandler({
  operation, expectedOrigin, accessIssuer, accessAudience,
  configuredOwnerSubject, configuredOwnerEmail, clientAccessEnabled = false,
  enrollmentPaused = true, allowPausedAdministration = false, studioPilotEnabled = false, menuProfilesEnabled = false, availableTesterMenus = [], comicPilotEnabled = false, db, fetchImpl,
} = {}) {
  const resolver = createCloudflareAccessPrincipalResolver({
    expectedIssuer: accessIssuer, expectedAudience: accessAudience,
    ...(fetchImpl ? { fetchImpl } : {}),
  });
  return async request => {
    if (!OPERATIONS.has(operation) || !db?.prepare ||
        typeof expectedOrigin !== 'string') return deny(503, 'access_unavailable');
    const readonly = operation === 'list' || operation === 'status' || operation === 'pilot_read';
    if (request?.method !== (readonly ? 'GET' : 'POST')) {
      return deny(405, 'method_not_allowed');
    }
    let url;
    try { url = new URL(request.url); } catch (_) {
      return deny(400, 'invalid_request');
    }
    if (url.origin !== expectedOrigin || url.searchParams.size !== 0 ||
        (request.headers.get('origin') !== null &&
          request.headers.get('origin') !== expectedOrigin) ||
        (!readonly && request.headers.get('origin') !== expectedOrigin) ||
        request.headers.get('sec-fetch-site') === 'cross-site') {
      return deny(403, 'origin_forbidden');
    }
    const auth = await resolver.resolve(request).catch(() => null);
    if (!auth?.ok || auth.principal?.verifiedBy !== 'cloudflare-access-jwt') {
      return deny(401, 'access_denied');
    }
    const principal = auth.principal;
    const owner = existingWebOwnerSubject({
      principal, configuredSubject: configuredOwnerSubject,
      configuredEmail: configuredOwnerEmail,
    });
    const administrative = ['create', 'list', 'revoke', 'pilot_read', 'pilot_write'].includes(operation);
    if (enrollmentPaused && operation !== 'status' &&
        !(allowPausedAdministration && administrative)) {
      return deny(403, 'client_service_paused');
    }
    if (enrollmentPaused && operation === 'status') {
      return result(200, {
        ok: true, role: owner ? 'owner' : 'uninvited',
        clientEnabled: false, canUseStudio: !!owner,
        customerService: 'paused',
      });
    }
    if (administrative && !owner) {
      return deny(403, 'owner_required');
    }
    const body = readonly ? null : await boundedBody(request);
    if (!readonly && !body) return deny(400, 'invalid_request');
    try {
      let output;
      if (operation === 'pilot_read') {
        output = { ...await readStudioPilot({ db, ownerSubject: owner }), enabled: studioPilotEnabled === true };
        if (menuProfilesEnabled) {
          output.comicInvitationIds = await readLegacyComicGrants({ db, ownerSubject: owner });
          output.comicEnabled = comicPilotEnabled;
        }
      } else if (operation === 'pilot_write') {
        if (menuProfilesEnabled && Object.keys(body).sort().join(',') === 'comicGranted,invitationId') {
          output = await setLegacyComicGrant({db, ownerSubject: owner, invitationId: body.invitationId,
            granted: body.comicGranted, enabled: comicPilotEnabled});
        } else {
          if (Object.keys(body).sort().join(',') !== 'granted,invitationId') return deny(400, 'invalid_request');
          output = await setStudioPilot({ db, ownerSubject: owner, invitationId: body.invitationId,
            granted: body.granted, enabled: studioPilotEnabled, menuProfilesEnabled });
        }
      } else if (operation === 'create') {
        if (!['email,expiresDays', ...(menuProfilesEnabled ? ['email,expiresDays,menus'] : [])].includes(Object.keys(body).sort().join(','))) {
          return deny(400, 'invalid_request');
        }
        output = await createWebClientInvitation({
          db, ownerSubject: owner, email: body.email, expiresDays: body.expiresDays,
          menuProfilesEnabled, menus: body.menus,
        });
      } else if (operation === 'list') {
        output = await listWebClientInvitations({ db, ownerSubject: owner, menuProfilesEnabled });
      } else if (operation === 'revoke') {
        if (Object.keys(body).join(',') !== 'invitationId') {
          return deny(400, 'invalid_request');
        }
        output = await revokeWebClientInvitation({
          db, ownerSubject: owner, invitationId: body.invitationId, menuProfilesEnabled,
        });
      } else if (operation === 'presence') {
        if (Object.keys(body).length) return deny(400, 'invalid_request');
        output = await updateClientPresence({ db, principal, menuProfilesEnabled });
      } else if (operation === 'claim') {
        if (Object.keys(body).join(',') !== 'invitationId') {
          return deny(400, 'invalid_request');
        }
        output = await claimWebClientInvitation({ db, principal,
          invitationId: body.invitationId, menuProfilesEnabled });
      } else {
        const profile = !owner && menuProfilesEnabled ? await activeWebTesterProfile({db,principal}) : null;
        const active = owner ? false : Boolean(profile) || await activeWebCustomerGrant({db,principal});
        output = { ok: true, role: owner ? 'owner' : active ? 'client' : 'uninvited',
          clientEnabled: clientAccessEnabled === true,
          canUseStudio: !!owner || (clientAccessEnabled === true && active) };
        if (output.role === 'client' && output.canUseStudio) {
          const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(principal.subject));
          output.storageScope = Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('');
          if (profile) {
            output.menus = testerMenus(profile.menuMask);
            output.availableMenus = output.menus.filter(menu => availableTesterMenus.includes(menu));
          }
        }
      }
      const { httpStatus = 200, ...safe } = output;
      return result(httpStatus, safe);
    } catch (_) {
      return deny(503, 'storage_unavailable');
    }
  };
}
