const ORIGIN = 'https://owner-preview.aivexus.pages.dev';
const HOST = new URL(ORIGIN).hostname;
const flags = [
  'AIVEXUS_WEB_CLIENT_ACCESS_ENABLED',
  'AIVEXUS_WEB_TESTER_STUDIO_ENABLED',
];
const fail = (message) => { throw new Error(message); };
const value = (config, name) => config?.env_vars?.[name]?.value;
const validUuid = (id) => /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i.test(id ?? '');

// Read-only operational preflight. Pass sanitized Cloudflare API response
// objects in memory; no token, environment value or account identity is logged.
export function assertOwnerPreviewReady({ project, accessApp, accessPolicies, ownerEmail }) {
  if (project?.name !== 'aivexus' || project.production_branch !== 'main') fail('Unexpected Pages project or production branch.');
  const { production, preview } = project.deployment_configs ?? {};
  if (!production || !preview) fail('Production and preview configurations are required.');
  if (value(preview, 'AIVEXUS_WEB_ORIGIN') !== ORIGIN) fail('Configure the exact owner preview origin.');
  if (flags.some((name) => {
    const v = value(preview, name);
    return v !== undefined && v !== 'false';
  })) fail('Preview customer and tester generation must be disabled.');
  if (!ownerEmail || value(preview, 'AIVEXUS_WEB_OWNER_EMAIL')?.toLowerCase() !== ownerEmail.toLowerCase()) {
    fail('Preview owner does not match the operator-approved owner.');
  }
  const prodDb = production.d1_databases?.AIVEXUS_WEB_D1?.id;
  const previewDb = preview.d1_databases?.AIVEXUS_WEB_D1?.id;
  if (!validUuid(prodDb) || !validUuid(previewDb)) fail('Preview needs a separate D1 binding.');
  const configuredProdIds = new Set(Object.values(production.d1_databases ?? {}).map(({id}) => String(id).toLowerCase()));
  for (const { id } of Object.values(preview.d1_databases ?? {})) {
    if (!validUuid(id) || configuredProdIds.has(id.toLowerCase())) fail('Preview cannot use any production D1 database.');
  }
  const bucketName = (item) => item?.name ?? item?.bucket_name;
  const productionBuckets = new Set(Object.values(production.r2_buckets ?? {}).map(bucketName));
  for (const bucket of Object.values(preview.r2_buckets ?? {})) {
    const name = bucketName(bucket);
    if (!name || productionBuckets.has(name)) fail('Preview cannot use a production R2 bucket.');
  }
  for (const bindings of ['kv_namespaces', 'services', 'durable_object_namespaces']) {
    if (Object.keys(preview[bindings] ?? {}).length) fail('Additional preview bindings require a separate isolation review.');
  }
  // Also reject production runner/provider configuration. Preview must not
  // launch production jobs merely because a real owner signed in.
  if (Object.keys(preview.env_vars ?? {}).some((name) => /(?:TOKEN|API_KEY|RUNNER|BROKER|GH_PAT)/i.test(name))) {
    fail('Preview credentials or runner settings need their own reviewed configuration.');
  }
  const endpoint = (uri) => uri === HOST || uri === ORIGIN || uri === ORIGIN + '/';
  const destinations = Array.isArray(accessApp?.destinations) && accessApp.destinations.length
    ? accessApp.destinations.map((x) => x.type === 'public' ? x.uri : null)
    : (accessApp?.self_hosted_domains ?? [accessApp?.domain]);
  if (accessApp?.type !== 'self_hosted' || destinations.length !== 1 || !endpoint(destinations[0]) ||
      (accessApp.domain && !endpoint(accessApp.domain))) {
    fail('An exact-host Cloudflare Access application is required.');
  }
  const aud = value(preview, 'AIVEXUS_WEB_ACCESS_AUDIENCE');
  if (!aud || aud !== accessApp.aud || aud === value(production, 'AIVEXUS_WEB_ACCESS_AUDIENCE')) {
    fail('Preview requires a distinct Cloudflare Access audience.');
  }
  const issuer = value(preview, 'AIVEXUS_WEB_ACCESS_ISSUER');
  if (!/^https:\/\/[a-z\d-]+\.cloudflareaccess\.com\/?$/i.test(issuer ?? '')) {
    fail('Preview requires a valid Cloudflare Access issuer.');
  }
  if (!Array.isArray(accessPolicies) || accessPolicies.length !== 1) fail('Use a single owner-only Access policy.');
  const policy = accessPolicies[0];
  const include = policy.include ?? [];
  if (policy.decision !== 'allow' || include.length !== 1 ||
      include[0]?.email?.email?.toLowerCase() !== ownerEmail.toLowerCase()) {
    fail('Access must allow only the approved owner email.');
  }
  return { origin: ORIGIN, configurationReady: true };
}
