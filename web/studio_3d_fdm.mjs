export const REFERENCE_FDM_PROFILE = Object.freeze({
  bedMm: Object.freeze([220, 220, 250]), nozzleMm: 0.4, layerMm: 0.2, material: 'PLA',
});

export function checkOpenBoxFdm({ width, depth, height, wall, floor }, profile = REFERENCE_FDM_PROFILE) {
  const fitsVolume = [width, depth, height].every((value, axis) => value <= profile.bedMm[axis]);
  const wallMeetsMinimum = wall >= 2 * profile.nozzleMm;
  const floorMeetsMinimum = floor >= 3 * profile.layerMm - 1e-9;
  return { profile, fitsVolume, wallMeetsMinimum, floorMeetsMinimum };
}


// Read-only exact edge-incidence check for the locally generated binary STL.
// This is intentionally narrower than a printability certification: vertex
// manifoldness, self-intersections and actual wall thickness are not measured.
export function inspectPhotoStlTopology(source) {
  if (!(source instanceof ArrayBuffer) || source.byteLength < 84) {
    throw new RangeError('STL non valido.');
  }
  const view = new DataView(source);
  const triangles = view.getUint32(80, true);
  // Match the existing preview limit; avoid unbounded browser allocations.
  if (!triangles || triangles > 300000 || source.byteLength !== 84 + 50*triangles) {
    throw new RangeError('STL non valido.');
  }
  const vertices = new Map(), edges = new Map();
  // Maximum vertex IDs = 3*triangles. Integer edge keys stay below 2^53.
  const stride = 3*triangles + 1;
  // Pack incidence and positively directed incidence in one safe integer.
  const incidenceBase = 1048576;
  function vertex(point) {
    // Exact float32 coordinates; no tolerance weld that could hide a gap.
    const key = point.join(',');
    let id = vertices.get(key);
    if (id === undefined) { id = vertices.size; vertices.set(key, id); }
    return id;
  }
  function edge(from, to) {
    const low = Math.min(from, to), high = Math.max(from, to);
    const key = low*stride + high;
    edges.set(key, (edges.get(key) || 0) + incidenceBase + (from < to ? 1 : 0));
  }
  let degenerateFaces = 0;
  for (let i=0; i<triangles; i++) {
    const start = 96+50*i;
    const points = [0,1,2].map(j =>
      [0,1,2].map(k => view.getFloat32(start+12*j+4*k, true)));
    if (points.some(point => point.some(value => !Number.isFinite(value)))) {
      throw new RangeError('Vertice non valido.');
    }
    const [a,b,c] = points;
    const u = b.map((value,k) => value-a[k]), v = c.map((value,k) => value-a[k]);
    const cross = [u[1]*v[2]-u[2]*v[1], u[2]*v[0]-u[0]*v[2], u[0]*v[1]-u[1]*v[0]];
    if (cross.every(value => value === 0)) { degenerateFaces++; continue; }
    const [x,y,z] = points.map(vertex);
    edge(x,y); edge(y,z); edge(z,x);
  }
  let openEdges = 0, nonManifoldEdges = 0, inconsistentEdges = 0;
  for (const packed of edges.values()) {
    const count = Math.floor(packed/incidenceBase), forward = packed % incidenceBase;
    if (count === 1) openEdges++;
    else if (count > 2) nonManifoldEdges++;
    else if (count === 2 && forward !== 1) inconsistentEdges++;
  }
  return {
    triangles, openEdges, nonManifoldEdges, inconsistentEdges, degenerateFaces,
    edgeCheckPassed: !openEdges && !nonManifoldEdges && !inconsistentEdges && !degenerateFaces,
  };
}

// Only for the locally generated binary mesh, whose coordinates start at the origin.
export function fitPhotoStl(source, bed) {
  const view = new DataView(source);
  const count = view.getUint32(80,true);
  if (!count || 84+50*count !== source.byteLength || bed.length !== 3 ||
      bed.some(x => !Number.isFinite(x) || x <= 0)) throw new RangeError('STL o piano di stampa non valido.');
  const size = [0,0,0];
  let overhang = 0, contact = 0, volume = 0;
  for (let i=0; i<count; i++) {
    const start = 84+i*50;
    const zNormal = view.getFloat32(start+8,true);
    const p = [];
    for (let j=0;j<9;j++) {
      const value = view.getFloat32(start+12+4*j,true);
      if (!Number.isFinite(value) || value < 0) throw new RangeError('Vertice non valido.');
      size[j%3] = Math.max(size[j%3],value);
      p.push(value);
    }
    const [a,b,c,d,e,f,g,h,k] = p;
    const areaXY = ((d-a)*(h-b)-(e-b)*(g-a))/2;
    volume += areaXY*(c+f+k)/3;
    if (Math.max(c,f,k) < 0.05) contact += Math.abs(areaXY);
    else if (zNormal < -Math.SQRT1_2) overhang++;
  }
  if (!(volume > 0) || size.includes(0)) throw new RangeError('Volume STL non valido.');
  const ratio = Math.min(1,...size.map((v,k) => bed[k]/v));
  const scale = ratio < 1 ? 0.98*ratio : 1;
  let copy = null;
  if (scale < 1) {
    copy = source.slice(0);
    const target = new DataView(copy);
    for (let i=0;i<count;i++) for (let j=0;j<9;j++) {
      const offset = 96+i*50+j*4;
      target.setFloat32(offset,view.getFloat32(offset,true)*scale,true);
    }
  }
  return {size, scale, copy, overhang, contact, volume};
}
