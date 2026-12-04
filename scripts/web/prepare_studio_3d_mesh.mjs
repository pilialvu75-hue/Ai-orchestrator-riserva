import { execFile } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { readStudioStl } from '../../web/studio_3d_preview.mjs';

const run = promisify(execFile);
const script = fileURLToPath(new URL('./prepare_studio_3d_mesh.py', import.meta.url));

export async function prepareStudioMesh(stl, height, executable = 'blender') {
  const directory = await mkdtemp(join(tmpdir(), 'aivexus-blender-'));
  try {
    const source = join(directory, 'source.stl');
    const destination = join(directory, 'prepared.stl');
    await writeFile(source, stl);
    await run(executable, ['--background', '--factory-startup', '--disable-autoexec',
      '--threads', '2', '--python-exit-code', '1', '--python', script,
      '--', source, destination, String(height)], {
      cwd: directory, timeout: 30_000, maxBuffer: 128 * 1024,
      env: { PATH: process.env.PATH, SystemRoot: process.env.SystemRoot,
        HOME: directory, TMPDIR: directory, TEMP: directory, TMP: directory },
    });
    const output = await readFile(destination);
    const { bounds } = readStudioStl(Uint8Array.from(output).buffer);
    const [[minX, maxX], [minY, maxY], [minZ, maxZ]] = bounds;
    if ([minX + maxX, minY + maxY, minZ, maxZ - height]
      .some(delta => Math.abs(delta) > 0.001)) {
      throw new Error('Blender output differs from the requested placement or height');
    }
    return output;
  } finally {
    await rm(directory, { recursive: true, force: true });
  }
}
