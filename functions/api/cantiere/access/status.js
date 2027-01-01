import { comicTesterGlobalLimit } from '../../../../scripts/web/web_tester_comic_access.mjs';
import { studioTesterGlobalLimit } from '../../../../scripts/web/web_tester_studio_access.mjs';
import { createWebCustomerAccessHandler } from
  '../../../../scripts/web/web_client_invitations.mjs';

// Account roles are resolved only from a cryptographically verified Access
// assertion. Never trust a request-provided owner id, email or role.
export function onRequest({ request, env }) {
  return createWebCustomerAccessHandler({
    operation: 'status',
    expectedOrigin: env.AIVEXUS_WEB_ORIGIN,
    accessIssuer: env.AIVEXUS_WEB_ACCESS_ISSUER,
    accessAudience: env.AIVEXUS_WEB_ACCESS_AUDIENCE,
    configuredOwnerSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    configuredOwnerEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
    clientAccessEnabled: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED === 'true',
    enrollmentPaused: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED !== 'true',
    menuProfilesEnabled: env.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED === 'true',
    availableTesterMenus: [
      ...['image', 'cad'].filter(menu => studioTesterGlobalLimit(env, menu) > 0),
      ...(comicTesterGlobalLimit(env, 'story') > 0 && comicTesterGlobalLimit(env, 'visual') > 0 ? ['comic'] : []),
    ],
    db: env.AIVEXUS_WEB_D1,
  })(request);
}
