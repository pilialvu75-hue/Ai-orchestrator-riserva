import { assertOwnerPreviewReady } from './owner_preview_preflight.mjs';

const env = process.env;
const host = 'owner-preview.aivexus.pages.dev';
try {
  if (!/^[\da-f]{32}$/i.test(env.CLOUDFLARE_ACCOUNT_ID ?? '') ||
      !/^[\da-f-]{36}$/i.test(env.AIVEXUS_PREVIEW_ACCESS_APP_ID ?? '') ||
      !env.CLOUDFLARE_API_TOKEN || !env.CLOUDFLARE_ACCESS_READ_TOKEN ||
      !env.AIVEXUS_PREVIEW_OWNER_EMAIL) {
    throw new Error('Missing protected preview configuration. No upload.');
  }
  const base = 'https://api.cloudflare.com/client/v4/accounts/' + env.CLOUDFLARE_ACCOUNT_ID;
  async function get(path, token, label) {
    const response = await fetch(base + path, {
      headers: { authorization: 'Bearer ' + token }, redirect: 'error',
      signal: AbortSignal.timeout(20000),
    });
    if (!response.ok) throw new Error(label + ' check failed (HTTP ' + response.status + ').');
    const data = await response.json();
    if (data.success !== true || data.result == null) throw new Error(label + ' metadata unavailable.');
    return data;
  }
  const accessPath = '/access/apps/' + env.AIVEXUS_PREVIEW_ACCESS_APP_ID;
  const [project, accessApp, accessPolicies] = await Promise.all([
    get('/pages/projects/aivexus', env.CLOUDFLARE_API_TOKEN, 'Pages configuration'),
    get(accessPath, env.CLOUDFLARE_ACCESS_READ_TOKEN, 'Access application'),
    get(accessPath + '/policies?per_page=50', env.CLOUDFLARE_ACCESS_READ_TOKEN, 'Access policy'),
  ]);
  if (accessPolicies.result_info?.total_count > 1 || accessPolicies.result_info?.total_pages > 1) {
    throw new Error('Additional Access policies detected.');
  }
  const ready = assertOwnerPreviewReady({
    project: project.result, accessApp: accessApp.result,
    accessPolicies: accessPolicies.result, ownerEmail: env.AIVEXUS_PREVIEW_OWNER_EMAIL,
  });
  const challenge = await fetch('https://' + host, { redirect: 'manual', signal: AbortSignal.timeout(20000) });
  const location = new URL(challenge.headers.get('location') ?? '/', ready.origin);
  if (![301, 302, 303, 307, 308].includes(challenge.status) ||
      !(location.hostname.endsWith('.cloudflareaccess.com') ||
        (location.hostname === host && location.pathname.startsWith('/cdn-cgi/access/')))) {
    throw new Error('The preview host does not challenge unauthenticated visitors. No upload.');
  }
  console.log('Owner-only Access and isolated Pages configuration verified.');
} catch (error) {
  // A controlled error carries no response bodies, credentials or grants.
  console.error(error instanceof Error ? error.message : 'Preview preflight failed.');
  process.exitCode = 1;
}
