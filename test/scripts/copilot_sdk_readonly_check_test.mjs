import assert from 'node:assert/strict';
import test from 'node:test';
import { inspectCopilot } from '../../scripts/dev/copilot_sdk_readonly_check.mjs';

const fixture = 'github_pat_fixtureONLY';
const prefix = '/fixture/empty-runtime';

function fakeSdk({ authenticated = true, models = [{ id: 'gpt-6.2-sol' }], rejectCatalog, stopErrors } = {}) {
  const calls = [];
  let config;
  let runtime;
  const sdk = {
    RuntimeConnection: {
      forSpawnedStdio(options) {
        calls.push('stdio');
        runtime = options;
        return { fixture: 'stdio' };
      },
    },
    CopilotClient: class {
      constructor(options) { config = options; }
      async getAuthStatus() {
        calls.push('auth');
        return { isAuthenticated: authenticated, login: 'never print' };
      }
      async listModels() {
        calls.push('catalog');
        if (rejectCatalog) throw new Error(fixture);
        return models;
      }
      async stop() { calls.push('stop'); return stopErrors ?? []; }
      async forceStop() { calls.push('forceStop'); }
    },
  };
  return {
    calls,
    config: () => config,
    runtime: () => runtime,
    dependencies: {
      token: fixture,
      loadSdk: async () => sdk,
      env: {
        PATH: '/fixture/path',
        GH_TOKEN: 'never-inherit',
        COPILOT_CLI_PATH: '/fixture/untrusted-runtime',
        HTTPS_PROXY: 'never-inherit',
      },
      makeDirectory: async () => prefix,
      removeDirectory: async (target) => {
        assert.equal(target, prefix);
        calls.push('remove');
      },
    },
  };
}

test('rejects missing/wrong credential before loading the SDK', async () => {
  for (const token of ['', 'ghp_fixture']) {
    const result = await inspectCopilot({ token, loadSdk: () => assert.fail() });
    assert.deepEqual(result, { status: 'dedicated_token_required' });
  }
});

test('reports only model availability after auth, with no inheritance or session', async () => {
  const fixtureSdk = fakeSdk();
  const result = await inspectCopilot(fixtureSdk.dependencies);
  assert.deepEqual(result, { status: 'catalog_received', requestedModelAvailable: true });
  assert.deepEqual(fixtureSdk.calls, ['stdio', 'auth', 'catalog', 'stop', 'remove']);
  assert.deepEqual(fixtureSdk.config(), {
    mode: 'empty',
    runtime: { fixture: 'stdio' },
    github: { token: fixture, useLoggedInUser: false },
    observability: { logLevel: 'none' },
  });
  assert.deepEqual(fixtureSdk.runtime(), {
    baseDirectory: prefix, workingDirectory: prefix,
    env: { PATH: '/fixture/path', COPILOT_TELEMETRY_DISABLED: 'true', COPILOT_AUTO_UPDATE: 'false' },
  });
});

test('does not request catalog when auth fails', async () => {
  const fixtureSdk = fakeSdk({ authenticated: false });
  assert.deepEqual(await inspectCopilot(fixtureSdk.dependencies), { status: 'not_authenticated' });
  assert.deepEqual(fixtureSdk.calls, ['stdio', 'auth', 'stop', 'remove']);
});

test('redacts failures and force-stops after graceful stop errors', async () => {
  const badCatalog = fakeSdk({ rejectCatalog: true });
  assert.deepEqual(await inspectCopilot(badCatalog.dependencies), { status: 'catalog_failed' });
  const badStop = fakeSdk({ stopErrors: [new Error(fixture)] });
  assert.deepEqual(await inspectCopilot(badStop.dependencies), { status: 'cleanup_failed' });
  assert.deepEqual(badStop.calls, ['stdio', 'auth', 'catalog', 'stop', 'forceStop', 'remove']);
});

test('distinguishes no catalog from an unavailable requested model', async () => {
  const empty = fakeSdk({ models: [] });
  assert.deepEqual(await inspectCopilot(empty.dependencies), { status: 'catalog_empty' });
  const other = fakeSdk({ models: [{ id: 'another-model' }] });
  assert.deepEqual(await inspectCopilot(other.dependencies),
    { status: 'catalog_received', requestedModelAvailable: false });
});

test('checks the exact requested catalog model without returning its name', async () => {
  const cases = [['gpt-5.3-codex', true], ['gpt-5.3', false]];
  for (const [modelId, requestedModelAvailable] of cases) {
    const fake = fakeSdk({ models: [{ id: 'gpt-5.3-codex' }] });
    const result = await inspectCopilot({ ...fake.dependencies, modelId });
    assert.deepEqual(result, { status: 'catalog_received', requestedModelAvailable });
    assert.deepEqual(fake.calls, ['stdio', 'auth', 'catalog', 'stop', 'remove']);
  }
});
test('rejects unsafe model identifiers before any runtime or SDK access', async () => {
  for (const modelId of ['', 'space here', '../model', 'a'.repeat(129), null]) {
    const result = await inspectCopilot({ token: fixture, modelId, loadSdk: () => assert.fail() });
    assert.deepEqual(result, { status: 'invalid_model_id' });
  }
});
