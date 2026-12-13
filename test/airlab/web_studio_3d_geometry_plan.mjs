import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { compileStudio3dGeometryPlan as compile } from '../../scripts/web/studio_3d_geometry_plan.mjs';

const plan = shape => JSON.stringify({ version: 1, shape });
const cylinder = (diameter, height) => ({ op: 'cylinder', diameter, height });
const sphere = diameter => ({ op: 'sphere', diameter });
const frustum = (baseDiameter, topDiameter, height) => ({ op: 'frustum', baseDiameter, topDiameter, height });
const frustumVolume = (d, D, h) => Math.PI * h * (d ** 2 + d * D + D ** 2) / 12;
const cuboid = (...size) => ({ op: 'cuboid', size });
const move = (offset, child) => ({ op: 'translate', offset, child });
const subtract = (solid, cut) => ({ op: 'difference', solid, cut });
const union = (...children) => ({ op: 'union', children });

test('arbitrary nested shapes share one compiler', () => {
  const shape = union(cuboid(18, 12, 4), move([4, 4, 2], cylinder(6, 8)));
  const out = compile(plan(shape));
  assert.deepEqual(out.boundsMm, [[0, 0, 0], [18, 12, 10]]);
  assert.match(out.scad, /union\(\).*translate/);
});

test('spheres and tapered bodies have finite bounds and typed output', () => {
  const globe = compile(plan(move([0, 0, 20], sphere(40))));
  assert.deepEqual(globe.boundsMm, [[-20, -20, 0], [20, 20, 40]]);
  assert.match(globe.scad, /sphere\(d=40\)/);
  const tapered = compile(plan(frustum(36, 60, 85)));
  assert.deepEqual(tapered.boundsMm, [[-30, -30, 0], [30, 30, 85]]);
  assert.match(tapered.scad, /cylinder\(d1=36,d2=60,h=85\)/);
});

test('rejects unknown instructions, raw source, and nonnumeric data', () => {
  for (const invalid of [
    'cube(80);', plan({ op: 'include', path: 'random.scad' }),
    plan({ ...cuboid(16, 8, 2), name: 'include' }),
    plan(cuboid('10', 10, 10)),
    plan(cylinder(0.005, 10)),
    plan(sphere('50')),
    plan(sphere(0)),
    plan(frustum(20, -10, 30)),
    plan(frustum(20, 30, 0)),
    plan(cuboid(20.001, 10, 10)),
    '{"version":1,"shape":{"op":"cylinder","diameter":1e309,"height":3}}',
  ]) assert.throws(() => compile(invalid));
});

test('rejects excess bounds, empty cuts, and complex trees', () => {
  for (const invalid of [
    move([499, 0, 0], cuboid(2, 1, 1)),
    move([260, 0, 0], move([260, 0, 0], cuboid(2, 1, 1))),
    subtract(cuboid(10, 10, 10), move([20, 0, 0], cylinder(3, 5))),
    Array.from({ length: 8 }).reduce(shape => move([0, 0, 0], shape), cuboid(1, 1, 1)),
    union(...Array.from({ length: 5 }, () => union(cuboid(1, 1, 1), cuboid(1, 1, 1),
      cuboid(1, 1, 1), cuboid(1, 1, 1), cuboid(1, 1, 1)))),
  ]) assert.throws(() => compile(plan(invalid)));
});

test('OpenSCAD produces closed positive-volume meshes for different designs', {
  skip: process.env.VERIFY_OPENSCAD !== '1',
}, () => {
  const dir = mkdtempSync(join(tmpdir(), 'aivexus-cad-'));
  try {
    const fixtures = [
      ['sphere', move([0, 0, 20], sphere(40)), 4 * Math.PI * 20 ** 3 / 3],
      ['tapered-vase', subtract(frustum(40, 60, 80), move([0, 0, 4], frustum(36, 56, 80))),
        frustumVolume(40, 60, 80) - frustumVolume(36, 55, 76)],
      ['round-holder', subtract(cylinder(84, 12), move([0, 0, 4], cylinder(80, 10))), Math.PI * (42 ** 2 * 12 - 40 ** 2 * 8)],
      ['desk-cable-base', subtract(cuboid(40, 30, 8), move([20, 15, -1], cylinder(12, 10))), 40 * 30 * 8 - Math.PI * 6 ** 2 * 8],
    ];
    for (const [name, shape, approximateVolume] of fixtures) {
      const source = join(dir, name + '.scad');
      const target = join(dir, name + '.stl');
      writeFileSync(source, compile(plan(shape)).scad);
      execFileSync('openscad', ['-o', target, source], { timeout: 30_000, stdio: 'pipe' });
      const mesh = readFileSync(target, 'utf8');
      const points = [...mesh.matchAll(/vertex\s+(\S+)\s+(\S+)\s+(\S+)/g)]
        .map(row => row.slice(1).map(Number));
      assert.ok(points.length > 30 && points.length % 3 === 0, name);
      assert.ok(points.every(row => row.every(Number.isFinite)), name);
      const edges = new Map();
      let volume = 0;
      for (let i = 0; i < points.length; i += 3) {
        const [a, b, c] = points.slice(i, i + 3);
        for (const [x, y] of [[a, b], [b, c], [c, a]]) {
          const key = [x.join(','), y.join(',')].sort().join('|');
          edges.set(key, (edges.get(key) || 0) + 1);
        }
        volume += (a[0] * (b[1] * c[2] - b[2] * c[1]) -
          a[1] * (b[0] * c[2] - b[2] * c[0]) +
          a[2] * (b[0] * c[1] - b[1] * c[0])) / 6;
      }
      assert.ok([...edges.values()].every(count => count === 2), name);
      assert.ok(Math.abs(Math.abs(volume) / approximateVolume - 1) < 0.01, name + ': ' + volume);
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
