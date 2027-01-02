import { test } from 'node:test';
import assert from 'node:assert/strict';
import { planStudio3dBrief, acceptStudio3dBriefReply } from '../../scripts/web/studio_3d_brief_plan.mjs';
import { runStudio3dGeometryJob } from '../../scripts/web/run_studio_3d_geometry_job.mjs';

const figures=[
  ['Crea un progetto 3D stampabile di un albero, con tronco, rami e chioma.',[[-26,-22,0],[25,22,82]]],
  ['Crea un progetto 3D stampabile di un bronzetto sardo nuragico, una statuetta tradizionale su una piccola base.',[[-18,-18,0],[18,18,68]]],
];

test('decorative requests are validated before inference and still need explicit approval',async()=>{
  for(const [description,bounds] of figures) {
    let calls=0;
    const brief=await planStudio3dBrief({description,locale:'it',complete:async()=>{calls++;return '{"state":"unsupported"}';}});
    assert.equal(calls,0);
    assert.equal(brief.state,'draft');
    assert.equal(brief.requiresConfirmation,true);
    assert.deepEqual(brief.boundsMm,bounds);
    assert.match(brief.assumptions[0],/stilizzat/);
    assert.equal(acceptStudio3dBriefReply('{"state":"unsupported"}').state,'unsupported');
  }
});

test('decorative proposals never override dimensions, extra constraints or excluded subjects',async()=>{
  for(const description of ['Albero alto 75 mm','Non voglio un albero','Albero con un foro da 3 mm','Albero motore','Bronzetto sardo replica esatta','Albero con una lama','Albero senza tronco']) {
    const b=await planStudio3dBrief({description,locale:'it',complete:async()=>'{"state":"unsupported"}'});
    assert.notEqual(b.state,'draft');
  }
});

test('both decorative requests render as a single closed solid', {skip: process.env.VERIFY_OPENSCAD!=='1'},async()=>{
  for(const [description] of figures) {
    const b=await planStudio3dBrief({description,locale:'it',complete:async()=>'{"state":"unsupported"}'});
    const {manifest}=await runStudio3dGeometryJob(b.geometry,{compact:true});
    assert.equal(manifest.verification.closed,true);
    assert.ok(manifest.verification.volumeMm3>0);
    // Same 80-byte header, facet count and records as the private runner.
    assert.ok(84+50*manifest.verification.triangles<=65536);
    assert.equal(manifest.fitAndPrintabilityVerified,false);
  }
});

const cuboid = size => ({ op: 'cuboid', size });
const cylinder = (diameter, height) => ({ op: 'cylinder', diameter, height });
const translate = (offset, child) => ({ op: 'translate', offset, child });
const difference = (solid, cut) => ({ op: 'difference', solid, cut });
const response = (shape, assumptions = []) => JSON.stringify({ state: 'plan', assumptions, shape });

test('minimal clarification in the requested language, preserving the original brief', async () => {
  const d = await planStudio3dBrief({
    description: 'Le socle doit recevoir mon objet et avoir des bords nets.', locale: 'fr',
    async complete(messages) {
      assert.match(messages[0].content, /in French/);
      assert.equal(JSON.parse(messages[1].content).description, 'Le socle doit recevoir mon objet et avoir des bords nets.');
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

test('asks for the fitting dimension before a model can invent one, not only for a vase', async () => {
  for (const description of ['Fai un supporto per un vaso.', 'Fai un supporto per il mio sensore.', 'Make a holder for a brush.']) {
    const d = await planStudio3dBrief({ description, complete() { assert.fail('not needed'); } });
    assert.equal(d.state, 'clarify');
    assert.match(d.question, /diametro/);
    assert.equal(Object.hasOwn(d, 'geometry'), false);
  }
});

test('an explicitly measured seat adds diametral clearance and keeps a floor', async () => {
  const request = 'Fai un supporto per un vaso.';
  const followUp = 'Base tonda con diametro 80 mm, con 2 mm di gioco sul diametro. Fondo pieno.';
  const base = cylinder(90, 8);
  const fitting = (diameter, z) => difference(base, translate([0, 0, z], cylinder(diameter, 10)));
  const make = shape => planStudio3dBrief({ description: request, followUp, complete: () => response(shape) });
  assert.equal((await make(fitting(8, 3))).state, 'constraint_mismatch');
  assert.equal((await make(fitting(80, 3))).state, 'constraint_mismatch');
  assert.equal((await make(fitting(82, -1))).state, 'constraint_mismatch');
  assert.equal((await make(fitting(82, 3))).state, 'draft');
});

test('optional reconciliation applies the same explicit bore to two different model solids', async () => {
  for (const solid of [cuboid([46, 28, 8]), cylinder(50, 7)]) {
    const d = await planStudio3dBrief({
      description: 'Crea la base con un foro passante di diametro 10 mm al centro.',
      complete: () => response(solid), applyCenteredBore: true,
    });
    assert.equal(d.state, 'draft');
    const shape = JSON.parse(d.geometry).shape;
    assert.deepEqual(shape.solid, solid);
    assert.equal(shape.cut.child.diameter, 10);
  }
  const rejected = await planStudio3dBrief({
    description: 'Crea la base con due fori e un foro passante di diametro 10 mm al centro.',
    complete: () => response(cuboid([46, 28, 8])), applyCenteredBore: true,
  });
  assert.equal(rejected.state, 'constraint_mismatch');
});

test('unrelated object heights and diameters cannot stand in for the contact dimensions', async () => {
  for (const [locale, description, followUp, question] of [
    ['it', 'Fai un supporto per un vaso alto 120 mm.', undefined, /base.*diametro/],
    ['fr', 'Fais un support pour un pot de 120 mm de haut.', undefined, /base.*diamètre/],
    ['it', 'Fai un supporto per un sensore.', 'Alto 30 mm, foro passante di diametro 5 mm.', /base/],
    ['en', 'Make a holder for a cup.', 'It is 80 mm tall.', /base/],
    ['es', 'Haz un soporte para una maceta de 120 mm de altura.', undefined, /base/],
    ['it', 'Fai un supporto per un vaso con diametro superiore 100 mm.', undefined, /base/],
  ]) {
    let calls = 0;
    const d = await planStudio3dBrief({ description, followUp, locale,
      complete() { calls++; return response(cuboid([70, 50, 8])); },
    });
    assert.equal(d.state, 'clarify', description);
    assert.match(d.question, question);
    assert.equal(calls, 0);
    assert.equal(Object.hasOwn(d, 'geometry'), false);
  }
});

test('accepts a measured contact footprint or a clear diameter answer to the fit question', async () => {
  for (const [description, followUp] of [
    ['Fai un supporto per il mio sensore.', 'Ingombro di appoggio 40 × 22 mm.'],
    ['Fai un supporto per il mio sensore.', 'Diametro 25 mm'],
    ['Fais un support pour un pot avec une base de diamètre 8 cm.'],
    ['Fai un supporto per un vaso. La base ha diametro 80 mm.'],
  ]) {
    let calls = 0;
    const d = await planStudio3dBrief({ description, followUp,
      complete() { calls++; return response(cuboid([90, 90, 8])); },
    });
    assert.equal(d.state, 'draft', description);
    assert.equal(calls, 1);
  }
});

test('adds an explicitly measured shallow seat only to a compatible plain body', {
  skip: process.env.VERIFY_OPENSCAD !== '1',
}, async () => {
  const request = 'Fai un supporto per un vaso.';
  const followUp = 'Base tonda con diametro 80 mm. Voglio 2 mm di gioco sul diametro e una sede poco profonda, con fondo pieno.';
  const make = shape => planStudio3dBrief({ description: request, followUp, complete: () => response(shape) });
  const result = await make(cylinder(92, 8));
  assert.equal(result.state, 'draft');
  assert.match(result.assumptions[0], /3 mm/);
  assert.equal(result.requiresConfirmation, true);
  assert.deepEqual(JSON.parse(result.geometry).shape.cut, translate([0, 0, 5], cylinder(82, 4)));
  const { manifest } = await runStudio3dGeometryJob(result.geometry);
  assert.ok(Math.abs(manifest.verification.volumeMm3 - Math.PI * (46 ** 2 * 8 - 41 ** 2 * 3)) < 100);
  assert.equal(manifest.fitAndPrintabilityVerified, false);
  assert.equal((await make(cylinder(83, 8))).state, 'constraint_mismatch');
  assert.equal((await make(cylinder(92, 4))).state, 'constraint_mismatch');
  assert.equal((await make(difference(cylinder(92, 8), translate([0, 0, 2], cylinder(70, 8))))).state, 'constraint_mismatch');
});

test('optional retry lets the model choose a simple uncut carrier and independently cuts the verified seat', async () => {
  const followUp = 'Base tonda con diametro 80 mm. Voglio 2 mm di gioco sul diametro e una sede poco profonda, con fondo pieno.';
  let calls = 0;
  const d = await planStudio3dBrief({
    description: 'Fai un supporto per un vaso.', followUp, retryConstraint: true,
    complete(messages) {
      if (++calls === 1) return response(cylinder(50, 8));
      assert.match(messages[0].content, /ONLY the uncut carrier.*at least 86 mm/s);
      return response(cylinder(90, 8));
    },
  });
  assert.equal(calls, 2);
  assert.equal(d.state, 'draft');
  assert.equal(JSON.parse(d.geometry).shape.cut.child.diameter, 82);
});

test('closed sphere and tapered vessel from the same natural-language planner and export', {
  skip: process.env.VERIFY_OPENSCAD !== '1',
}, async () => {
  const shape = { op: 'sphere', diameter: 40 };
  const frustum = (baseDiameter, topDiameter, height) => ({ op: 'frustum', baseDiameter, topDiameter, height });
  const fixtures = [
    ['Crea un pallone pieno.', 'Diametro 40 mm', translate([0, 0, 20], shape), [[-20, -20, 0], [20, 20, 40]]],
    ['Crea un vaso aperto e svasato, alto 80 mm, diametro 40 mm alla base, bocca 60 mm, fondo 4 mm.', undefined,
      difference(frustum(40, 60, 80), translate([0, 0, 4], frustum(36, 56, 80))), [[-30, -30, 0], [30, 30, 80]]],
  ];
  for (const [description, followUp, fixture, bounds] of fixtures) {
    const draft = await planStudio3dBrief({ description, followUp, complete(messages) {
      assert.deepEqual(JSON.parse(messages[1].content), (followUp === undefined ? { description } : { description, followUp }));
      return response(fixture);
    } });
    assert.equal(draft.state, 'draft');
    const { manifest } = await runStudio3dGeometryJob(draft.geometry);
    assert.deepEqual(manifest.boundsMm, bounds);
    assert.equal(manifest.verification.closed, true);
    assert.equal(manifest.fitAndPrintabilityVerified, false);
  }
});
