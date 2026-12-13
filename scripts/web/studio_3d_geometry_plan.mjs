// Geometry-only compiler. The planner supplies a JSON string, not source code.
const LIMIT = 500;
const PREFIX = '$fn=64;\n';
const keys = {
  cuboid: ['op', 'size'],
  cylinder: ['op', 'diameter', 'height'],
  sphere: ['op', 'diameter'],
  frustum: ['op', 'baseDiameter', 'topDiameter', 'height'],
  translate: ['op', 'offset', 'child'],
  union: ['op', 'children'],
  difference: ['op', 'solid', 'cut'],
};

function reject(reason) { throw new RangeError(reason); }

function metric(value, min, max) {
  if (!Number.isFinite(value) || value < min || value > max) reject('Invalid millimetre value');
  // Limit precision rather than allow near-coincident faces from noisy guesses.
  if (Math.abs(value * 100 - Math.round(value * 100)) > 1e-8) reject('At most two decimal places');
  return value;
}

function triple(input, min, max) {
  if (!Array.isArray(input) || input.length !== 3) reject('Expected three coordinates');
  return input.map(value => metric(value, min, max));
}

function extent(bounds) {
  if (bounds.flat().some(value => Math.abs(value) > LIMIT)) reject('Geometry outside build envelope');
  return bounds;
}

function add(a, b) { return a.map((n, i) => n + b[i]); }
function scadVector(values) { return '[' + values.join(',') + ']'; }

export function compileStudio3dGeometryPlan(json) {
  if (typeof json !== 'string' || json.length > 12_000) reject('Invalid geometry document');
  const plan = JSON.parse(json);
  if (!plan || plan.version !== 1 || Object.keys(plan).sort().join(',') !== 'shape,version') {
    reject('Expected geometry plan version 1');
  }
  let total = 0;
  function compile(node, position = [0, 0, 0], depth = 1) {
    if (++total > 24 || depth > 7) reject('Geometry plan too complex');
    if (!node || Array.isArray(node) || typeof node !== 'object' ||
        typeof node.op !== 'string' || !Object.hasOwn(keys, node.op)) reject('Unknown geometry operation');
    const required = keys[node.op];
    if (Object.keys(node).length !== required.length ||
        !required.every(key => Object.hasOwn(node, key))) reject('Unexpected geometry field');
    const child = value => compile(value, position, depth + 1);
    if (node.op === 'cuboid') {
      const size = triple(node.size, 0.1, LIMIT);
      return { bounds: extent([position, add(position, size)]),
        code: 'cube(' + scadVector(size) + ');' };
    }
    if (node.op === 'cylinder') {
      const diameter = metric(node.diameter, 0.2, LIMIT);
      const height = metric(node.height, 0.1, LIMIT);
      const r = diameter / 2;
      return { bounds: extent([add(position, [-r, -r, 0]), add(position, [r, r, height])]),
        code: 'cylinder(d=' + diameter + ',h=' + height + ');' };
    }
    if (node.op === 'sphere') {
      const diameter = metric(node.diameter, 0.2, LIMIT);
      const r = diameter / 2;
      return { bounds: extent([add(position, [-r, -r, -r]), add(position, [r, r, r])]),
        code: 'sphere(d=' + diameter + ');' };
    }
    if (node.op === 'frustum') {
      const base = metric(node.baseDiameter, 0.2, LIMIT);
      const top = metric(node.topDiameter, 0.2, LIMIT);
      const height = metric(node.height, 0.1, LIMIT);
      const r = Math.max(base, top) / 2;
      return { bounds: extent([add(position, [-r, -r, 0]), add(position, [r, r, height])]),
        code: 'cylinder(d1=' + base + ',d2=' + top + ',h=' + height + ');' };
    }
    if (node.op === 'translate') {
      const offset = triple(node.offset, -LIMIT, LIMIT);
      const out = compile(node.child, add(position, offset), depth + 1);
      return { bounds: out.bounds, code: 'translate(' + scadVector(offset) + '){' + out.code + '}' };
    }
    if (node.op === 'union') {
      if (!Array.isArray(node.children) || node.children.length < 2 || node.children.length > 6) {
        reject('Union requires two to six shapes');
      }
      const parts = node.children.map(child);
      return {
        bounds: [position.map((_, i) => Math.min(...parts.map(p => p.bounds[0][i]))),
          position.map((_, i) => Math.max(...parts.map(p => p.bounds[1][i])))],
        code: 'union(){' + parts.map(p => p.code).join('') + '}',
      };
    }
    const solid = child(node.solid);
    const cut = child(node.cut);
    const [lo, hi] = solid.bounds;
    const [cutLo, cutHi] = cut.bounds;
    if (lo.some((v, i) => Math.max(v, cutLo[i]) >= Math.min(hi[i], cutHi[i]))) {
      reject('Cut does not intersect the solid bounds');
    }
    return { bounds: solid.bounds, code: 'difference(){' + solid.code + cut.code + '}' };
  }
  const { bounds, code } = compile(plan.shape);
  // Conservative bounds, not a closed-mesh or physical fit guarantee.
  return { scad: PREFIX + code + '\n', boundsMm: bounds };
}
