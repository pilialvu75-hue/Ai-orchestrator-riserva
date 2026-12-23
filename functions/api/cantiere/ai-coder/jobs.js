import { createAiCoderPilotHandler } from '../../../../scripts/web/ai_coder_pilot_bridge.mjs';

// This route remains off for new submissions until the dedicated pilot
// credential, exact reviewed head and isolated D1 schema are commissioned.
// Deliberately never reuse any Cantiere runner/provider key or enable clients.
export function onRequest({request, env}) {
  return createAiCoderPilotHandler({
    expectedOrigin: env.AIVEXUS_WEB_ORIGIN,
    accessIssuer: env.AIVEXUS_WEB_ACCESS_ISSUER,
    accessAudience: env.AIVEXUS_WEB_ACCESS_AUDIENCE,
    configuredOwnerSubject: env.AIVEXUS_WEB_ADMIN_ACCESS_SUBJECT,
    configuredOwnerEmail: env.AIVEXUS_WEB_OWNER_EMAIL,
    db: env.AIVEXUS_WEB_D1,
    token: env.AI_CODER_PILOT_TOKEN,
    expectedHeadSha: env.AI_CODER_PILOT_EXPECTED_SHA,
    enabled: env.AI_CODER_PILOT_ENABLED === 'true',
    tokenVerified: env.AI_CODER_PILOT_TOKEN_VERIFIED === 'true',
  })(request);
}
