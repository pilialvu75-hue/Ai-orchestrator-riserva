import { mkdir, mkdtemp, readFile, realpath, rm, stat } from 'node:fs/promises';
import { join, dirname, resolve, isAbsolute, relative, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomUUID } from 'node:crypto';

const packageName = '@microsoft/copilot-sdk';
const version = '2.0.16';
const packageRoot = fileURLToPath(new URL('./node_modules/@microsoft/copilot-sdk/', import.meta.url));
const lockLocation = new URL('./package-lock.json', import.meta.url);

/** Read-only verification; does not instantiate the SDK or launch a CLI. */
export async function inspectInstalledSdk() {
  const lock = JSON.parse(await readFile(lockLocation, 'utf8'));
  const entry = lock.packages?.['node_modules/' + packageName];
  if (lock.packages?.['']?.dependencies?.[packageName] !== version ||
      entry?.version !== version ||
      !/^sha512-[A-Za-z0-9+/=]+$/.test(entry.integrity ?? '') ||
      entry.resolved !== 'https://registry.npmjs.org/@microsoft/copilot-sdk/-/copilot-sdk-2.0.16.tgz')
    throw new Error('SDK dependency not locked');
  const root = await realpath(packageRoot);
  if (resolve(root) !== resolve(packageRoot))
    throw new Error('SDK dependency must be installed locally without symlinks');
  const actual = JSON.parse(await readFile(join(root, 'package.json'), 'utf8'));
  if (actual.name !== packageName || actual.version !== version) throw new Error('SDK pin mismatch');
  const target = await realpath(fileURLToPath(import.meta.resolve(packageName)));
  const rel = relative(root, target);
  if (!rel || rel.startsWith('..' + sep) || rel === '..' || isAbsolute(rel))
    throw new Error('SDK entry outside pinned package');
  const sdk = await import(packageName);
  if (typeof sdk.CopilotClient !== 'function' ||
      typeof sdk.RuntimeConnection?.forSpawnedStdio !== 'function' ||
      ['start','stop','forceStop','getAuthStatus','listModels','createSession','deleteSession']
        .some(method => typeof sdk.CopilotClient.prototype[method] !== 'function'))
    throw new Error('SDK exported API mismatch');
  return {name: packageName, version, sdk};
}

function cleanEnvironment(env) {
  return !Object.keys(env).some(key => {
    const name = key.toUpperCase();
    return Boolean(env[key]) && (
      /^(?:GH|GITHUB|COPILOT|AIVEXUS_COPILOT)_(?:.*_)?(?:TOKEN|PAT|API_KEY)$/.test(name) ||
      name.startsWith('COPILOT_') || name === 'GH_HOST' ||
      name === 'GITHUB_COPILOT_PROMPT_MODE_EXTENSIONS' ||
      name === 'NODE_OPTIONS' || name === 'NODE_PATH' ||
      name === 'LD_PRELOAD' || name.startsWith('DYLD_')
    );
  });
}

/** Developer-only adapter. Explicit isolated owner host and clean process are
 * prerequisites. This is not a network handler or consent/authorization gate.
 * The upstream owner/budget contract must enforce both before completion.
 * Windows ACLs are not verified here; do not activate on Windows by default.
 */
export async function createLocalSdkDependencies({
  enabled = false, isolationRoot, env = process.env,
  platform = process.platform, getUid = process.getuid,
  loadSdk = inspectInstalledSdk,
} = {}) {
  if (enabled !== true) throw new Error('SDK host disabled');
  if (!['linux','darwin'].includes(platform) || typeof getUid !== 'function' ||
      !cleanEnvironment(env) || !cleanEnvironment(process.env))
    throw new Error('Dedicated clean POSIX host required');
  if (typeof isolationRoot !== 'string' || !isAbsolute(isolationRoot) ||
      resolve(isolationRoot) === sep) throw new Error('Dedicated isolation root required');
  const root = await realpath(isolationRoot);
  if (resolve(isolationRoot) !== root) throw new Error('Isolation root must not be a symlink');
  const attrs = await stat(root);
  if (!attrs.isDirectory() || attrs.uid !== getUid() || (attrs.mode & 0o777) !== 0o700)
    throw new Error('Isolation root must be owner-only mode 0700');
  const allocated = new Map();
  async function createIsolatedDirectory() {
    const own = await mkdtemp(join(root, 'aivexus-copilot-'));
    const id = randomUUID();
    try {
      const work = join(own, 'work');
      const state = join(own, 'state');
      await mkdir(work, {mode:0o700});
      await mkdir(state, {mode:0o700});
      const result = Object.freeze({id,work,state});
      allocated.set(id,{own,result});
      return result;
    } catch (error) {
      await rm(own,{force:true,recursive:true});
      throw error;
    }
  }
  async function removeIsolatedDirectory(paths) {
    const record = allocated.get(paths?.id);
    if (!record || record.result !== paths || dirname(record.own) !== root)
      throw new Error('Refusing to remove unowned directory');
    await rm(record.own,{force:true,recursive:true});
    allocated.delete(paths.id);
  }
  return {
    loadSdk: async () => {
      if (!cleanEnvironment(env) || !cleanEnvironment(process.env))
        throw new Error('Dedicated clean POSIX host required');
      return loadSdk();
    },
    createIsolatedDirectory, removeIsolatedDirectory,
  };
}
