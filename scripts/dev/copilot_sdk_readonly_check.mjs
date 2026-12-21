import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const packageName = '@microsoft/copilot-sdk';
const testedVersion = '2.0.16';
const tokenEnvironment = 'AIVEXUS_COPILOT_DIAGNOSTIC_TOKEN';
const windowsSigninEnvironment = 'AIVEXUS_COPILOT_DIAGNOSTIC_WINDOWS_SIGNIN';
const modelEnvironment = 'AIVEXUS_COPILOT_DIAGNOSTIC_MODEL';
const defaultModelId = 'gpt-6.2-sol';

async function loadPinnedSdk() {
  const entry = import.meta.resolve(packageName);
  const pkg = JSON.parse(await readFile(new URL('../package.json', entry), 'utf8'));
  if (pkg.name !== packageName || pkg.version !== testedVersion) {
    throw new Error('SDK version did not match');
  }
  return import(entry);
}

function childEnvironment(env, windowsSignin) {
  const essential = {};
  // Do not inherit credentials, proxy controls, runtime overrides or local
  // development configuration. The SDK itself passes the explicit token.
  for (const key of ['PATH', 'Path', 'SYSTEMROOT', 'SystemRoot', 'WINDIR', 'TEMP', 'TMP', 'TMPDIR']) {
    if (typeof env[key] === 'string') essential[key] = env[key];
  }
  if (windowsSignin) {
    // The pinned runtime resolves the official cached sign-in itself. It is
    // allowed to locate the Windows profile, not to inherit injected tokens.
    for (const key of ['USERPROFILE', 'APPDATA', 'LOCALAPPDATA', 'HOMEDRIVE', 'HOMEPATH']) {
      if (typeof env[key] === 'string') essential[key] = env[key];
    }
  }
  return {
    ...essential,
    COPILOT_TELEMETRY_DISABLED: 'true',
    COPILOT_AUTO_UPDATE: 'false',
  };
}

export async function inspectCopilot({
  token,
  modelId,
  windowsSignin = false,
  platform = process.platform,
  loadSdk = loadPinnedSdk,
  env = process.env,
  makeDirectory = () => mkdtemp(join(tmpdir(), 'aivexus-copilot-check-')),
  removeDirectory = (directory) => rm(directory, { recursive: true, force: true }),
} = {}) {
  const credential = typeof token === 'string' ? token.trim() : '';
  if (windowsSignin) {
    if (platform !== 'win32') return { status: 'windows_signin_requires_windows' };
    if (credential) return { status: 'conflicting_auth_modes' };
    if (modelId === undefined) return { status: 'exact_model_id_required' };
    if (typeof env.USERPROFILE !== 'string' || !env.USERPROFILE.trim()) {
      return { status: 'windows_profile_unavailable' };
    }
  } else if (!/^github_pat_[A-Za-z0-9_]+$/.test(credential)) {
    return { status: 'dedicated_token_required' };
  }

  if (modelId === undefined) modelId = defaultModelId;
  if (typeof modelId !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(modelId)) {
    return { status: 'invalid_model_id' };
  }

  let sdk;
  try {
    sdk = await loadSdk();
  } catch {
    return { status: 'pinned_sdk_unavailable' };
  }

  let directory;
  let client;
  let phase = 'runtime';
  let result = { status: 'runtime_failed' };
  try {
    directory = await makeDirectory();
    client = new sdk.CopilotClient({
      mode: 'empty',
      runtime: sdk.RuntimeConnection.forSpawnedStdio({
        ...(windowsSignin ? {} : { baseDirectory: directory }),
        workingDirectory: directory,
        env: childEnvironment(env, windowsSignin),
      }),
      github: windowsSignin ? { useLoggedInUser: true } : { token: credential, useLoggedInUser: false },
      observability: { logLevel: 'none' },
    });
    phase = 'auth';
    const auth = await client.getAuthStatus();
    if (auth?.isAuthenticated !== true) {
      result = { status: 'not_authenticated' };
    } else {
      phase = 'catalog';
      const models = await client.listModels();
      if (!Array.isArray(models) || !models.length) {
        result = { status: 'catalog_empty' };
      } else {
        result = {
          status: 'catalog_received',
          requestedModelAvailable: models.some((model) => model?.id === modelId),
        };
      }
    }
  } catch {
    // Never print or return raw SDK errors, account IDs, model catalog,
    // prompts, subprocess diagnostics or credentials.
    result = { status: phase + '_failed' };
  } finally {
    if (client) {
      try {
        const errors = await client.stop();
        if (errors?.length) throw new Error('stop failed');
      } catch {
        result = { status: 'cleanup_failed' };
        try {
          await client.forceStop();
        } catch { /* Do not leak SDK errors. */ }
      }
    }
    if (directory) {
      try {
        await removeDirectory(directory);
      } catch {
        result = { status: 'cleanup_failed' };
      }
    }
  }
  return result;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv.length !== 2) {
    console.error('This developer check does not accept command-line arguments.');
    process.exitCode = 2;
  } else {
    const token = process.env[tokenEnvironment];
    delete process.env[tokenEnvironment];
    const modelId = process.env[modelEnvironment];
    delete process.env[modelEnvironment];
    const windowsSignin = process.env[windowsSigninEnvironment] === '1';
    delete process.env[windowsSigninEnvironment];
    const result = await inspectCopilot({ token, modelId, windowsSignin });
    console.log(JSON.stringify(result));
    if (result.status !== 'catalog_received') process.exitCode = 1;
  }
}
