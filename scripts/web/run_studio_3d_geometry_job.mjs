import { createHash } from 'node:crypto';
import { renderFixedCadSource, verifyClosedCadMesh } from './studio_3d_open_box.mjs';
import { compileStudio3dGeometryPlan } from './studio_3d_geometry_plan.mjs';

export function verifyStudio3dMesh(stl, boundsMm) {
  if (stl.length === 0 || stl.length > 6 * 1024 * 1024) throw new RangeError('Unexpected mesh file size');
  const text = new TextDecoder('utf-8', { fatal: true }).decode(stl);
  if (!text.startsWith('solid ') || !text.trimEnd().split('\n').at(-1).match(/^endsolid(?:\s|$)/)) {
    throw new TypeError('Expected an ASCII STL from the CAD renderer');
  }
  const lines = [...text.matchAll(/^\s*vertex\s+(\S+)\s+(\S+)\s+(\S+)\s*$/gm)];
  if (lines.length < 12 || lines.length % 3 || lines.length > 60_000
      || lines.length / 3 !== (text.match(/^\s*facet normal /gm) ?? []).length) {
    throw new RangeError('Unexpected STL triangles');
  }
  const vertices = lines.map(line => line.slice(1).map(Number));
  if (vertices.some(v => v.some((n, i) => !Number.isFinite(n) ||
      n < boundsMm[0][i] - 0.02 || n > boundsMm[1][i] + 0.02))) {
    throw new RangeError('STL outside compiled geometry bounds');
  }
  verifyClosedCadMesh(vertices);
  let volume6 = 0;
  const edgeOwners = new Map();
  const neighbors = Array.from({ length: vertices.length / 3 }, () => []);
  for (let i = 0; i < vertices.length; i += 3) {
    const [a, b, c] = vertices.slice(i, i + 3);
    const face = i / 3;
    volume6 += a[0] * (b[1] * c[2] - b[2] * c[1]) + a[1] * (b[2] * c[0] - b[0] * c[2])
      + a[2] * (b[0] * c[1] - b[1] * c[0]);
    for (const [left, right] of [[a, b], [b, c], [c, a]]) {
      const key = [left.join(','), right.join(',')].sort().join('|');
      const other = edgeOwners.get(key);
      if (other !== undefined) {
        neighbors[face].push(other);
        neighbors[other].push(face);
      } else edgeOwners.set(key, face);
    }
  }
  if (!(volume6 > 0) || !Number.isFinite(volume6)) throw new RangeError('Mesh has no positive volume');
  const stack = [0];
  const visited = new Set([0]);
  while (stack.length) for (const neighbor of neighbors[stack.pop()]) {
    if (!visited.has(neighbor)) { visited.add(neighbor); stack.push(neighbor); }
  }
  if (visited.size !== neighbors.length) throw new RangeError('Mesh is not a single connected surface');
  return { triangles: neighbors.length, volumeMm3: Math.round(volume6 / 6 * 100) / 100, closed: true };
}

export async function runStudio3dGeometryJob(geometry, { executable = 'openscad', compact = false } = {}) {
  const compiled = compileStudio3dGeometryPlan(geometry);
  const { boundsMm } = compiled;
  const scad = compact ? compiled.scad.replace('$fn=64;', '$fn=24;') : compiled.scad;
  const stl = await renderFixedCadSource(scad, { executable, forceAscii: true });
  const verification = verifyStudio3dMesh(stl, boundsMm);
  return {
    stl, scad,
    manifest: {
      version: 1, kind: 'cad_geometry_draft', units: 'mm', boundsMm, verification,
      fitAndPrintabilityVerified: false,
      sha256: createHash('sha256').update(stl).digest('hex'),
    },
  };
}
