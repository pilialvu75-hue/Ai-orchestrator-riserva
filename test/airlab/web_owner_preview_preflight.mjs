import test from 'node:test';
import assert from 'node:assert/strict';
import { assertOwnerPreviewReady } from '../../scripts/web/owner_preview_preflight.mjs';

const host = 'owner-preview.aivexus.pages.dev';
const email = 'owner@example.test';
function fixture() {
  const variable = (value) => ({ type: 'plain_text', value });
  return {
    project: { name: 'aivexus', production_branch: 'main', deployment_configs: {
      production: {
        d1_databases: { AIVEXUS_WEB_D1: { id: '00000000-0000-4000-8000-000000000001' } },
        r2_buckets: { PROJECTS: { name: 'private-prod' } },
        env_vars: { AIVEXUS_WEB_ACCESS_AUDIENCE: variable('prod-aud') },
      },
      preview: {
        d1_databases: { AIVEXUS_WEB_D1: { id: '00000000-0000-4000-8000-000000000002' } },
        r2_buckets: { PROJECTS: { name: 'private-preview' } },
        env_vars: {
          AIVEXUS_WEB_ORIGIN: variable('https://' + host),
          AIVEXUS_WEB_OWNER_EMAIL: variable(email),
          AIVEXUS_WEB_ACCESS_ISSUER: variable('https://unit-test.cloudflareaccess.com'),
          AIVEXUS_WEB_ACCESS_AUDIENCE: variable('preview-aud'),
          AIVEXUS_WEB_CLIENT_ACCESS_ENABLED: variable('false'),
        },
      },
    }},
    accessApp: { type: 'self_hosted', domain: host, self_hosted_domains: [host], aud: 'preview-aud' },
    accessPolicies: [{ decision: 'allow', include: [{ email: { email } }] }],
    ownerEmail: email,
  };
}

test('exact owner host and isolated storage pass without modifying inputs', () => {
  const cfg = fixture();
  const before = structuredClone(cfg);
  assert.deepEqual(assertOwnerPreviewReady(cfg), { origin: 'https://' + host, configurationReady: true });
  assert.deepEqual(cfg, before);
});

for (const [label, mutate, reason] of [
  ['preview points at the production branch', (x) => x.project.production_branch = 'owner-preview', /production branch/],
  ['wildcard access', (x) => x.accessApp.self_hosted_domains.push('*.aivexus.pages.dev'), /exact-host/],
  ['wildcard destination overriding legacy fields', (x) => x.accessApp.destinations = [{type: 'public', uri: '*.aivexus.pages.dev'}], /exact-host/],
  ['second Access user', (x) => x.accessPolicies[0].include.push({email: {email: 'tester@example.test'}}), /approved owner/],
  ['bypass policy', (x) => x.accessPolicies[0].decision = 'bypass', /approved owner/],
  ['production database', (x) => x.project.deployment_configs.preview.d1_databases = x.project.deployment_configs.production.d1_databases, /production D1/],
  ['production bucket', (x) => x.project.deployment_configs.preview.r2_buckets = x.project.deployment_configs.production.r2_buckets, /production R2/],
  ['tester enabled', (x) => x.project.deployment_configs.preview.env_vars.AIVEXUS_WEB_TESTER_STUDIO_ENABLED = {value: 'true'}, /generation must be disabled/],
  ['production runner key', (x) => x.project.deployment_configs.preview.env_vars.RUNNER_API_TOKEN = {type: 'secret_text'}, /runner settings/],
  ['production audience', (x) => x.project.deployment_configs.production.env_vars.AIVEXUS_WEB_ACCESS_AUDIENCE = {value: 'preview-aud'}, /distinct Cloudflare/],
]) {
  test('rejects ' + label, () => {
    const cfg = fixture();
    mutate(cfg);
    assert.throws(() => assertOwnerPreviewReady(cfg), reason);
  });
}

test('preview build serves only the exact owner alias, not immutable build URLs', async () => {
  const { onRequest } = await import('../../scripts/web/owner_preview_middleware.mjs');
  let calls = 0;
  const next = () => { calls++; return new Response('ok'); };
  for (const host of ['abc123.aivexus.pages.dev', 'aivexus.pages.dev', 'owner-preview.aivexus.pages.dev.invalid']) {
    assert.equal((await onRequest({ request: new Request('https://' + host), next })).status, 404);
  }
  assert.equal(calls, 0);
  assert.equal((await onRequest({ request: new Request('https://owner-preview.aivexus.pages.dev'), next })).status, 200);
  assert.equal(calls, 1);
});
