import { comicTesterGlobalLimit } from '../../../../scripts/web/web_tester_comic_access.mjs';
import { createWebCustomerAccessHandler } from '../../../../scripts/web/web_client_invitations.mjs';
import { studioTesterGlobalLimit } from '../../../../scripts/web/web_tester_studio_access.mjs';

export function onRequest({ request, env }) {
  return createWebCustomerAccessHandler({
    operation: request.method === 'GET' ? 'pilot_read' : 'pilot_write',
    expectedOrigin: env.AIVEXUS_WEB_ORIGIN,
    accessIssuer: env.AIVEXUS_WEB_ACCESS_ISSUER,
    accessAudience: env.AIVEXUS_WEB_ACCESS_AUDIENCE,
    configuredOwnerSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    configuredOwnerEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
    clientAccessEnabled: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED === 'true',
    enrollmentPaused: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED !== 'true',
    allowPausedAdministration: true,
    studioPilotEnabled: studioTesterGlobalLimit(env, 'image') > 0 &&
      studioTesterGlobalLimit(env, 'cad') > 0,
    menuProfilesEnabled: env.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED === 'true',
    comicPilotEnabled: comicTesterGlobalLimit(env, 'story') > 0 && comicTesterGlobalLimit(env, 'visual') > 0,
    db: env.AIVEXUS_WEB_D1,
  })(request);
}
