import { test } from 'node:test';
import assert from 'node:assert/strict';
import { planStudio3dBrief, acceptStudio3dBriefReply } from '../../scripts/web/studio_3d_brief_plan.mjs';
import { runStudio3dGeometryJob } from '../../scripts/web/run_studio_3d_geometry_job.mjs';

const cuboid = size => ({ op: 'cuboid', size });
const cylinder = (diameter, height) => ({ op: 'cylinder', diameter, height });
const translate = (offset, child) => ({ op: 'translate', offset, child });
const difference = (solid, cut) => ({ op: 'difference', solid, cut });
const response = (shape, assumptions = []) => JSON.stringify({ state: 'plan', assumptions, shape });

test('minimal clarification in the requested language, preserving the original brief', async () => {
  const d = await planStudio3dBrief({
    description: 'Fabrique un support pour mon vase.', locale: 'fr',
    async complete(messages) {
      assert.match(messages[0].content, /in French/);
      assert.equal(JSON.parse(messages[1].content).description, 'Fabrique un support pour mon vase.');
      return '{"state":"clarify","question":"Quel est le diamètre de la base du vase, en mm ?"}';
    },
  });
  assert.equal(d.state, 'clarify');
  assert.match(d.question, /diamètre/);
  assert.equal(Object.hasOwn(d, 'geometry'), false);
});

test('different designs use the same schema; finished plans are still drafts', async () => {
  for (const shape of [cuboid([46, 28, 8]), cylinder(50, 7)]) {
    const d = await planStudio3dBrief({
      description: 'Crea la mia base.', followUp: 'Alta 7 mm',
      async complete(messages) {
        assert.equal(JSON.parse(messages[1].content).followUp, 'Alta 7 mm');
        return response(shape, ['Bordi dritti']);
      },
    });
    assert.equal(d.state, 'draft');
    assert.equal(d.requiresConfirmation, true);
    assert.deepEqual(d.assumptions, ['Bordi dritti']);
    assert.deepEqual(JSON.parse(d.geometry).shape, shape);
  }
});

test('rejects unsolicited fields, shortcuts, raw CAD, and stale provider output', async () => {
  for (const raw of [
    'cube(80);', '{"state":"unsupported","tool":"fetch"}',
    response({ op: 'include', path: 'example.scad' }),
    response(cuboid([48, 28, 8]), ['<a>source</a>']),
    '{"state":"clarify","question":"<script>bad</script>"}',
    '{"state":"clarify","question":"Serve il diametro?","guessed":80}',
    '{"state":"plan","assumptions":[],"shape":{"op":"cuboid","size":[3,4,8]},"exportConfirmed":true}',
  ]) assert.equal(acceptStudio3dBriefReply(raw).state, 'invalid_plan');
  let calls = 0;
  assert.equal((await planStudio3dBrief({ description: 'x'.repeat(701), complete() { calls++; } })).state, 'invalid_request');
  assert.equal(calls, 0);
  assert.equal((await planStudio3dBrief({ description: 'Tappo', complete() { throw new Error('private upstream error'); } })).state, 'model_unavailable');
});

test('export validates a closed connected through-hole, not merely a plausible JSON plan', {
  skip: process.env.VERIFY_OPENSCAD !== '1',
}, async () => {
  const draft = acceptStudio3dBriefReply(response(difference(cuboid([46, 28, 8]), translate([23, 14, -1], cylinder(10, 10)))));
  const { manifest } = await runStudio3dGeometryJob(draft.geometry);
  assert.deepEqual(manifest.boundsMm, [[0, 0, 0], [46, 28, 8]]);
  assert.ok(Math.abs(manifest.verification.volumeMm3 - (46 * 28 * 8 - Math.PI * 25 * 8)) < 2);
  assert.equal(manifest.fitAndPrintabilityVerified, false);
  assert.match(manifest.sha256, /^[0-9a-f]{64}$/);
  const disjoint = acceptStudio3dBriefReply(response({ op: 'union', children: [cuboid([8, 8, 8]), translate([40, 0, 0], cuboid([8, 8, 8]))] }));
  await assert.rejects(runStudio3dGeometryJob(disjoint.geometry), /not a single connected surface/);
});

test('valid JSON cannot silently omit, undersize, misplace or stop a requested through-hole', async () => {
  const request = 'Base rettangolare 46 x 28 x 8 mm con foro passante circolare di diametro 10 mm al centro.';
  const base = cuboid([46, 28, 8]);
  for (const shape of [
    base,
    difference(base, translate([23, 14, -1], cylinder(8, 10))),
    difference(base, translate([18, 14, -1], cylinder(10, 10))),
    difference(base, translate([23, 14, 1], cylinder(10, 8))),
  ]) {
    const d = await planStudio3dBrief({ description: request, complete: () => response(shape) });
    assert.deepEqual(d, { state: 'constraint_mismatch', constraint: 'bore' });
  }
  const pass = await planStudio3dBrief({ description: request,
    complete: () => response(difference(base, translate([23, 14, -1], cylinder(10, 10)))) });
  assert.equal(pass.state, 'draft');
});
