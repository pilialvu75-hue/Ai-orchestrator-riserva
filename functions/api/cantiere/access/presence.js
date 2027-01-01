import { createWebCustomerAccessHandler } from '../../../../scripts/web/web_client_invitations.mjs';

export function onRequest({ request, env }) {
  return createWebCustomerAccessHandler({
    operation: 'presence',
    expectedOrigin: env.AIVEXUS_WEB_ORIGIN,
    accessIssuer: env.AIVEXUS_WEB_ACCESS_ISSUER,
    accessAudience: env.AIVEXUS_WEB_ACCESS_AUDIENCE,
    configuredOwnerSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    configuredOwnerEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
    clientAccessEnabled: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED === 'true',
    enrollmentPaused: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED !== 'true',
    menuProfilesEnabled: env.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED === 'true',
    db: env.AIVEXUS_WEB_D1,
  })(request);
}
