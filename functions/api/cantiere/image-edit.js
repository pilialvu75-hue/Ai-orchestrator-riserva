import { createAuthenticatedWebProjectOperation } from '../../../scripts/web/authenticated_web_project_operation.mjs';

export function onRequest({ request, env }) {
  const enabled = env.AIVEXUS_WEB_IMAGE_EDIT_FREE_ENABLED === 'true' &&
    env.AIVEXUS_WEB_BUILDER_FREE_ENABLED === 'true';
  return createAuthenticatedWebProjectOperation({
    operation: 'image_edit',
    expectedOrigin: env.AIVEXUS_WEB_ORIGIN,
    accessIssuer: env.AIVEXUS_WEB_ACCESS_ISSUER,
    accessAudience: env.AIVEXUS_WEB_ACCESS_AUDIENCE,
    db: env.AIVEXUS_WEB_D1,
    adminSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    ownerEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
    imageAi: enabled ? env.AIVEXUS_WEB_BUILDER_AI : null,
  })(request);
}
