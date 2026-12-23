// Offline-only development contract. Adapted from the isolation policy in
// draft PR #1498; the Windows adapter is deliberately not changed.
// Official SDK v2.0.16 types: https://github.com/microsoft/copilot-sdk/blob/v2.0.16/nodejs/src/types.ts
import { randomUUID } from 'node:crypto';

const PACKAGE = '@microsoft/copilot-sdk';
const VERSION = '2.0.16';
const MAX_DEADLINE = 60000;

export const isExactCopilotModel = value =>
  typeof value === 'string' && /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/.test(value) &&
  !['auto', 'fusion'].includes(value.toLowerCase());

const validCap = value => Number.isSafeInteger(value) && value > 0 && value <= 32768;
const validCredits = value => typeof value === 'number' && Number.isFinite(value) && value > 0;
const result = status => ({status});
class Deadline extends Error {}
class IsolationUnavailable extends Error {}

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
  } finally { clearTimeout(timer); }
}

function eligibleModels(catalog) {
  if (!Array.isArray(catalog)) return [];
  return catalog.flatMap(row => {
    if (!isExactCopilotModel(row?.id) || row.provider?.kind !== 'copilot' ||
        row.utility === true || catalog.filter(x => x?.id === row.id).length !== 1)
      return [];
    const cap = row.capabilities?.limits?.max_output_tokens;
    return Number.isSafeInteger(cap) && cap > 0 && cap <= 1000000
      ? [{id: row.id, maxOutputTokens: Math.min(cap, 32768)}] : [];
  });
}

/**
 * The SDK loader and owned directory allocator MUST be supplied by a trusted
 * host. There is intentionally no built-in provider credential, package
 * install/import, HTTP listener, user-directory lookup or ambient fallback.
 * A production loader must independently verify package name, integrity and
 * version before returning {name, version, sdk}. Tests inject synthetic SDKs.
 */
export function createPinnedCopilotSdkHost({
  loadSdk, createIsolatedDirectory, removeIsolatedDirectory,
  deadlineMs = 30000,
} = {}) {
  const validHost = typeof loadSdk === 'function' &&
    typeof createIsolatedDirectory === 'function' &&
    typeof removeIsolatedDirectory === 'function' &&
    Number.isInteger(deadlineMs) && deadlineMs >= 10 && deadlineMs <= MAX_DEADLINE;
  async function run({oauth, model, text, maxOutputTokens, maxAiCredits, requestId, catalogOnly}) {
    if (!validHost) return result('host_unavailable');
    if (oauth?.source !== 'official-github-user-oauth' ||
        typeof oauth.accessToken !== 'string' ||
        !/^gh[ou]_[A-Za-z0-9_]{12,4096}$/.test(oauth.accessToken))
      return result('authorization_required');
    if (!catalogOnly && (!isExactCopilotModel(model) ||
        typeof text !== 'string' || !text.trim() || text.length > 12000 ||
        !validCap(maxOutputTokens) || !validCredits(maxAiCredits) ||
        typeof requestId !== 'string' || !requestId))
      return result('invalid_request');

    const deadline = performance.now() + deadlineMs;
    const remaining = () => Math.max(0, Math.ceil(deadline - performance.now()));
    const step = task => within(task, remaining());
    let owned, client, session, sessionId, failedCleanup = false, allocated = false;
    let outcome = result('sdk_failed');
    const cleanup = async task => {
      try { await within(task, 2500); } catch { failedCleanup = true; }
    };
    try {
      const loaded = await step(loadSdk);
      if (loaded?.name !== PACKAGE || loaded.version !== VERSION ||
          !loaded.sdk?.CopilotClient || !loaded.sdk?.RuntimeConnection)
        return result('sdk_pin_mismatch');
      const pendingDirectory = Promise.resolve().then(createIsolatedDirectory);
      try { owned = await step(() => pendingDirectory); allocated = true; }
      catch (error) {
        pendingDirectory.then(value => cleanup(() => removeIsolatedDirectory(value)), () => {});
        throw error;
      }
      if (!owned?.work || !owned?.state || !owned?.id ||
          owned.work === owned.state || typeof owned.id !== 'string')
        throw new IsolationUnavailable();
      const sdk = loaded.sdk;
      // The allocator must provision an empty owner-only directory; its
      // returned env is an explicit allowlist, never copied from process.env.
      client = new sdk.CopilotClient({
        mode: 'empty',
        runtime: sdk.RuntimeConnection.forSpawnedStdio({
          workingDirectory: owned.work,
          baseDirectory: owned.state,
          env: {COPILOT_TELEMETRY_DISABLED:'true', COPILOT_AUTO_UPDATE:'false'},
        }),
        github: {token: oauth.accessToken, useLoggedInUser: false},
        observability: {logLevel:'none'},
      });
      await step(() => client.start());
      const status = await step(() => client.getAuthStatus());
      if (status?.isAuthenticated !== true) outcome = result('not_authenticated');
      else {
        const models = eligibleModels(await step(() => client.listModels()));
        if (catalogOnly) outcome = {status:'catalog', models};
        else {
          const selected = models.find(row => row.id === model);
          if (!selected) outcome = result('model_unavailable');
          else {
            const cap = Math.min(maxOutputTokens, selected.maxOutputTokens);
            // max_output_tokens and execution limits are documented SDK
            // settings, not proof of the upstream hard-cap or no-overage.
            sessionId = randomUUID();
            session = await step(() => client.createSession({
              sessionId, model, workingDirectory: owned.work,
              inference:{capabilities:{limits:{max_output_tokens:cap}}},
              tools:{availableTools:[], definitions:[],manageScheduleEnabled:false},
              permissions:{mode:'manual',onRequest:() => ({kind:'reject'})},
              skills:{enabled:false,includedBuiltinSkills:[]},
              instructions:{skipCustomInstructions:true,onDemandDiscovery:false},
              hooks:{enableRepositoryHooks:false},
              git:{enableHostGitOperations:false,coauthorEnabled:false},
              mcp:{servers:{},oauthTokenStorage:'in-memory',enableApps:false},
              state:{enableCrossSessionStore:false,skipEmbeddingRetrieval:true,
                embeddingCacheStorage:'in-memory',infiniteSessions:{enabled:false},
                memory:{enabled:false}},
              github:{telemetryEnabled:false},
              execution:{maxToolTurns:1,limits:{maxAiCredits},
                autopilot:{continuationEnabled:false,maxContinues:0}},
            }));
            if (session?.sessionId !== sessionId ||
                session.permissionModeResult?.success !== true ||
                session.permissionModeResult.mode !== 'manual') {
              outcome = result('session_policy_unverified');
            } else {
              const sendBudget = remaining();
              const reply = await within(() => session.sendAndWait({
                prompt:text, maxToolTurns:1,
              }, sendBudget), sendBudget);
              const answer = reply?.data?.content;
              const tools = reply?.data?.toolRequests;
              outcome = reply?.type === 'assistant.message' &&
                (tools === undefined || Array.isArray(tools) && tools.length === 0) &&
                typeof answer === 'string' && answer.trim() && answer.length <= 96000
                ? {status:'completed',text:answer,requestedOutputCap:cap}
                : result('invalid_text_reply');
            }
          }
        }
      }
    } catch (error) {
      outcome = result(error instanceof Deadline ? 'timeout' :
        error instanceof IsolationUnavailable ? 'session_isolation_unavailable' : 'sdk_failed');
    } finally {
      if (session && sessionId && session.sessionId === sessionId) {
        if (outcome.status !== 'completed') await cleanup(() => session.abort());
        await cleanup(() => session.disconnect());
      }
      if (client && sessionId) await cleanup(() => client.deleteSession(sessionId));
      if (client) {
        try {
          const errors = await within(() => client.stop(), 6000);
          if (!Array.isArray(errors) || errors.length) throw new Error('stop');
        } catch { failedCleanup = true; await cleanup(() => client.forceStop()); }
      }
      if (allocated) await cleanup(() => removeIsolatedDirectory(owned));
    }
    return failedCleanup ? result('cleanup_failed') : outcome;
  }
  return {
    listModels(oauth) { return run({oauth,catalogOnly:true}); },
    completeText(request) { return run({...request,catalogOnly:false}); },
  };
}
