// Verification only: the model call stays on this computer and never uses paid services.
import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { planStudio3dBrief, studio3dReplySchema } from './studio_3d_brief_plan.mjs';
import { runStudio3dGeometryJob } from './run_studio_3d_geometry_job.mjs';

import { createStudio3dPhoneEvidence } from './studio_3d_phone_evidence.mjs';

const output = process.argv[2];
if (!output) throw new Error('Specify a new output directory');
const description = process.argv[3];
const followUp = process.argv[4] || undefined;
const locale = process.argv[5] || 'it';
const rawPort = process.env.STUDIO_3D_TEST_PORT ?? '8761';
if (!/^[0-9]{1,5}$/.test(rawPort) || Number(rawPort) < 1024 || Number(rawPort) > 65535) {
  throw new Error('Invalid loopback model port');
}
const result = await planStudio3dBrief({ description, followUp, locale, retryConstraint: true, applyCenteredBore: true, resolvePhoneEvidence: createStudio3dPhoneEvidence(), async complete(messages) {
  const response = await fetch('http://127.0.0.1:' + rawPort + '/v1/chat/completions', {
    method: 'POST', headers: { 'content-type': 'application/json' }, redirect: 'error',
    signal: AbortSignal.timeout(90_000),
    body: JSON.stringify({
      model: 'local', messages, response_format: { type: 'json_schema', json_schema: { name: 'studio3d', strict: true, schema: studio3dReplySchema } },
      chat_template_kwargs: { enable_thinking: false }, max_tokens: 450, temperature: 0, seed: 481,
    }),
  });
  if (!response.ok) throw new Error('Local model unavailable');
  return (await response.json()).choices?.[0]?.message?.content;
} });
await mkdir(output);
await writeFile(join(output, 'plan.json'), JSON.stringify(result, null, 2) + '\n', { flag: 'wx' });
if (result.state === 'draft') {
  const { stl, manifest } = await runStudio3dGeometryJob(result.geometry);
  await writeFile(join(output, 'model.stl'), stl, { flag: 'wx' });
  await writeFile(join(output, 'preview.json'), JSON.stringify(manifest, null, 2) + '\n', { flag: 'wx' });
}
console.log(JSON.stringify(result));
