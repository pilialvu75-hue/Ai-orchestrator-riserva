import { createAuthenticatedWebProjectOperation } from
  '../../../../scripts/web/authenticated_web_project_operation.mjs';
import { createWebBuilderInference } from '../inference.js';

export function onRequest({ request, env }) {
  return createAuthenticatedWebProjectOperation({
    operation: request.method === 'GET' ? 'app_revision_history' : 'create_app_revision',
    expectedOrigin: env.AIVEXUS_WEB_ORIGIN,
    accessIssuer: env.AIVEXUS_WEB_ACCESS_ISSUER,
    accessAudience: env.AIVEXUS_WEB_ACCESS_AUDIENCE,
    db: env.AIVEXUS_WEB_D1,
    ownerOnly: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED !== 'true',
    menuProfilesEnabled: env.AIVEXUS_WEB_TESTER_MENU_PROFILES_ENABLED === 'true',
    clientAccessEnabled: env.AIVEXUS_WEB_CLIENT_ACCESS_ENABLED === 'true',
    adminSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    ownerEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
    infer: request.method === 'POST' ? createWebBuilderInference(env) : null,
  })(request);
}
