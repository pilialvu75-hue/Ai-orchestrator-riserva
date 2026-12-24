import { mkdir, mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';

// Developer-only opt-in. No production transport, installs or remote endpoint.
// Official pinned contract: https://github.com/microsoft/copilot-sdk/blob/v2.0.16/nodejs/README.md
const PACKAGE = '@microsoft/copilot-sdk';
const VERSION = '2.0.16';
const REQUEST_LIMIT = 60000;
const CLEANUP_LIMIT = 2500;

class Deadline extends Error {}

async function within(task, milliseconds) {
  if (milliseconds <= 0) throw new Deadline();
  let timer;
  try {
    return await Promise.race([
      Promise.resolve().then(task),
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Deadline()), milliseconds);
      }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

async function loadPinnedSdk() {
  const entry = import.meta.resolve(PACKAGE);
  const pkg = JSON.parse(await readFile(new URL('../package.json', entry), 'utf8'));
  if (pkg.name !== PACKAGE || pkg.version !== VERSION) throw new Error('SDK pin mismatch');
  return import(entry);
}

function childEnvironment(env) {
  // Retain ordinary Windows system/profile paths only. Authentication uses
  // the explicit OAuth result with fallback disabled, not cached CLI login.
  const allowed = {};
  for (const key of ['PATH','Path','SYSTEMROOT','SystemRoot','WINDIR','TEMP','TMP',
    'USERPROFILE','APPDATA','LOCALAPPDATA','HOMEDRIVE','HOMEPATH']) {
    if (typeof env[key] === 'string') allowed[key] = env[key];
  }
  return {...allowed, COPILOT_TELEMETRY_DISABLED:'true', COPILOT_AUTO_UPDATE:'false'};
}

function hasHostOverrides(env) {
  // Some runtime selection and authentication happens in the SDK host itself,
  // before the child environment applies. Reject ambient credentials/overrides.
  return Object.keys(env).some(key => {
    const name = key.toUpperCase();
    return Boolean(env[key]) && (
      /^(?:GH|GITHUB|COPILOT|AIVEXUS_COPILOT)_(?:.*_)?(?:TOKEN|PAT|API_KEY)$/.test(name) ||
      name.startsWith('COPILOT_') || name === 'GH_HOST' ||
      name === 'GITHUB_COPILOT_PROMPT_MODE_EXTENSIONS'
    );
  });
}

function validModel(model) {
  return typeof model === 'string' &&
    /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(model) &&
    !['auto','fusion'].includes(model.toLowerCase());
}

function result(status) { return {status}; }

async function makeIsolatedDirectories() {
  const root = await mkdtemp(join(tmpdir(), 'aivexus-copilot-text-'));
  const work = join(root, 'work');
  const base = join(root, 'state');
  try {
    await mkdir(work);
    await mkdir(base);
    return {root,work,base};
  } catch (error) {
    await rm(root,{recursive:true,force:true});
    throw error;
  }
}

function authorizedOAuth(value) {
  // The trusted UI/auth host must obtain this via official GitHub OAuth,
  // bind it to the signed-in user and check expiry. Token shape rejects
  // PATs but is not itself proof of consent or identity.
  return value?.source === 'official-github-user-oauth' &&
    typeof value.accessToken === 'string' &&
    /^gh[ou]_[A-Za-z0-9_]{12,4096}$/.test(value.accessToken);
}

/**
 * Explicit developer opt-in to a SINGLE actual Copilot text request.
 * The caller must independently obtain account/cost consent. Never called by CI.
 * The injectable boundaries exist for offline contract tests; the default uses
 * the installed pinned Microsoft SDK and its owned stdio runtime.
 */
export async function completeOfficialWindowsCopilot({
  windowsSignin = false, allowInference = false, getAuthorizedGitHubOAuth, model, text,
  timeoutMs = 30000,
  platform = process.platform,
  env = process.env,
  loadSdk = loadPinnedSdk,
  makeDirectory = makeIsolatedDirectories,
  removeDirectory = directory => rm(directory, {recursive:true, force:true}),
} = {}) {
  if (platform !== 'win32') return result('windows_only');
  if (windowsSignin !== true || allowInference !== true) return result('explicit_opt_in_required');
  if (typeof getAuthorizedGitHubOAuth !== 'function') return result('official_signin_required');
  if (!validModel(model)) return result('exact_model_required');
  if (typeof text !== 'string' || !text.trim() || text.length > 64000)
    return result('text_required');
  if (!Number.isInteger(timeoutMs) || timeoutMs < 10 || timeoutMs > REQUEST_LIMIT)
    return result('invalid_deadline');
  if (!env || typeof env.USERPROFILE !== 'string' || !env.USERPROFILE.trim())
    return result('windows_profile_unavailable');
  if (hasHostOverrides(env)) return result('clean_host_required');

  const deadline = performance.now() + timeoutMs;
  const remaining = () => Math.max(0, Math.ceil(deadline - performance.now()));
  const step = task => within(task, remaining());
  let directory, client, session, ownedSessionId, phase = 'signin';
  let outcome = result('sdk_failed');
  let cleanupFailed = false;
  const cleanup = async (task, limit = CLEANUP_LIMIT) => {
    try { await within(task, limit); }
    catch { cleanupFailed = true; }
  };
  try {
    const authorization = await step(getAuthorizedGitHubOAuth);
    if (!authorizedOAuth(authorization)) return result('official_signin_required');
    phase = 'sdk';
    const sdk = await step(loadSdk);
    phase = 'runtime';
    // Directory creation itself is not a provider call; if its promise settles
    // after timeout, remove that exact owned directory rather than leaking it.
    const pendingDirectory = Promise.resolve().then(makeDirectory);
    try { directory = await step(() => pendingDirectory); }
    catch (error) {
      pendingDirectory.then(paths => cleanup(() => removeDirectory(paths.root)), () => {});
      throw error;
    }
    client = new sdk.CopilotClient({
      mode:'empty',
      runtime:sdk.RuntimeConnection.forSpawnedStdio({
        workingDirectory:directory.work,
        baseDirectory:directory.base,
        env:childEnvironment(env),
      }),
      github:{token:authorization.accessToken,useLoggedInUser:false},
      observability:{logLevel:'none'},
    });
    await step(() => client.start());
    phase = 'authentication';
    const auth = await step(() => client.getAuthStatus());
    if (auth?.isAuthenticated !== true) {
      outcome = result('not_authenticated');
    } else {
      phase = 'catalog';
      const catalog = await step(() => client.listModels());
      const matches = Array.isArray(catalog) ? catalog.filter(row => row?.id === model) : [];
      if (matches.length !== 1) {
        outcome = result('model_unavailable');
      } else if (matches[0].provider?.kind !== 'copilot' || matches[0].utility === true) {
        // Unattributed/alternate provider rows cannot establish the official
        // text route. Do not silently use a BYOK, utility or fallback provider.
        outcome = result('model_provider_unverified');
      } else {
        phase = 'session';
        ownedSessionId = randomUUID();
        session = await step(() => client.createSession({
          sessionId:ownedSessionId, model, workingDirectory:directory.work,
          tools:{availableTools:[], definitions:[],manageScheduleEnabled:false},
          permissions:{mode:'manual', onRequest:() => ({kind:'reject'})},
          skills:{enabled:false,includedBuiltinSkills:[]},
          instructions:{skipCustomInstructions:true,onDemandDiscovery:false},
          hooks:{enableRepositoryHooks:false},
          git:{enableHostGitOperations:false,coauthorEnabled:false},
          mcp:{servers:{},oauthTokenStorage:'in-memory',enableApps:false},
          state:{enableCrossSessionStore:false,skipEmbeddingRetrieval:true,embeddingCacheStorage:'in-memory',
            infiniteSessions:{enabled:false}, memory:{enabled:false}},
          github:{telemetryEnabled:false},
          execution:{autopilot:{continuationEnabled:false, maxContinues:0}},
        }));
        if (session?.sessionId !== ownedSessionId ||
            session.permissionModeResult?.success !== true ||
            session.permissionModeResult.mode !== 'manual') {
          outcome = result('session_policy_unverified');
        } else {
          phase = 'completion';
          const sendBudget = remaining();
          if (sendBudget <= 0) throw new Deadline();
          const reply = await within(() => session.sendAndWait({prompt:text}, sendBudget), sendBudget);
          const answer = reply?.data?.content;
          const requests = reply?.data?.toolRequests;
          outcome = reply?.type === 'assistant.message' &&
              (requests === undefined || (Array.isArray(requests) && requests.length === 0)) &&
              typeof answer === 'string' && answer.trim() &&
              answer.length <= 256000
            ? {status:'completed', text:answer} : result('invalid_text_reply');
        }
      }
    }
  } catch (error) {
    outcome = result(error instanceof Deadline ? 'timeout' : phase + '_failed');
  } finally {
    // A timed-out wait is not a cancelled provider turn. Abort own session
    // first, then disconnect/delete by the generated ID only. No resume.
    if (session && ownedSessionId && session.sessionId === ownedSessionId) {
      if (outcome.status !== 'completed') await cleanup(() => session.abort());
      await cleanup(() => session.disconnect());
    }
    if (client && ownedSessionId) await cleanup(() => client.deleteSession(ownedSessionId));
    if (client) {
      try {
        const errors = await within(() => client.stop(), 6000);
        if (!Array.isArray(errors) || errors.length) throw new Error('stop failed');
      } catch {
        cleanupFailed = true;
        await cleanup(() => client.forceStop());
      }
    }
    if (directory) await cleanup(() => removeDirectory(directory.root));
  }
  // Suppress raw failures, auth details, data from cleanup or a partial reply.
  return cleanupFailed ? result('cleanup_failed') : outcome;
}
