import { createAuthenticatedWebProjectOperation } from
  '../../../../scripts/web/authenticated_web_project_operation.mjs';

export function onRequest({ request, env }) {
  return createAuthenticatedWebProjectOperation({
    operation: 'preview_app',
    expectedOrigin: env.AIVEXUS_WEB_ORIGIN,
    accessIssuer: env.AIVEXUS_WEB_ACCESS_ISSUER,
    accessAudience: env.AIVEXUS_WEB_ACCESS_AUDIENCE,
    db: env.AIVEXUS_WEB_D1,
    // Preview can only delegate to explicitly enrolled members of a verified app.
    adminSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    ownerEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
    appMemberInvitesEnabled: env.AIVEXUS_WEB_APP_MEMBERS_ENABLED === 'true',
    ownerOnly: env.AIVEXUS_WEB_APP_MEMBERS_ENABLED !== 'true' &&
      env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED !== 'true',
    menuProfilesEnabled: env.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED === 'true',
    clientAccessEnabled: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED === 'true',
  })(request);
}
