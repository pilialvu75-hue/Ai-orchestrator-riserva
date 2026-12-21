export const REFERENCE_FDM_PROFILE = Object.freeze({
  bedMm: Object.freeze([220, 220, 250]), nozzleMm: 0.4, layerMm: 0.2, material: 'PLA',
});

export function checkOpenBoxFdm({ width, depth, height, wall, floor }, profile = REFERENCE_FDM_PROFILE) {
  const fitsVolume = [width, depth, height].every((value, axis) => value <= profile.bedMm[axis]);
  const wallMeetsMinimum = wall >= 2 * profile.nozzleMm;
  const floorMeetsMinimum = floor >= 3 * profile.layerMm - 1e-9;
  return { profile, fitsVolume, wallMeetsMinimum, floorMeetsMinimum };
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
