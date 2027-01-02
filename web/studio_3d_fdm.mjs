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

// Sample horizontal chords through opposed surfaces. A grazing cut through
// a rounded edge has aligned normals and must not trigger wall compensation.
export function thinPhotoWalls(buffer, nozzle, scale = 1, defects = null, maxSamples = 100) {
  const view = new DataView(buffer);
  const count = view.getUint32(80,true);
  if (!count || 84+50*count !== buffer.byteLength || !(nozzle>0 && scale>0) ||
      !Number.isFinite(nozzle+scale)) throw new RangeError('STL o scala non valida');
  const step = nozzle / (2*scale);
  let budget = 4000000;
  let thin = 0, samples = 0, minimum = Infinity;
  for (const axis of [0,1]) {
    const rays = new Map();
    for (let i=0;i<count;i++) {
      const offset=84+i*50;
      const normal=[0,1,2].map(j=>view.getFloat32(offset+j*4,true));
      if (Math.abs(normal[axis])<0.7) continue;
      const vertices=[0,1,2].map(j=>[1-axis,2,axis].map(k=>
        view.getFloat32(offset+12+j*12+k*4,true)));
      const [a,b,c]=vertices;
      const det=(b[0]-a[0])*(c[1]-a[1])-(c[0]-a[0])*(b[1]-a[1]);
      if (!det) continue;
      const bounds = k=>vertices.map(p=>Math.ceil(p[k]/step-0.5));
      const x=bounds(0), y=bounds(1);
      const end=Math.max(...x), top=Math.max(...y);
      budget -= (end-Math.min(...x))*(top-Math.min(...y));
      if (budget<0) return {thin:0,samples:0,minimum:null};
      for(let j=Math.min(...y);j<top;j++) {
        const dy=(j+0.5)*step-a[1];
        for(let k=Math.min(...x);k<end;k++) {
          const dx=(k+0.5)*step-a[0];
          const u=(dx*(c[1]-a[1])-dy*(c[0]-a[0]))/det;
          const v=(dy*(b[0]-a[0])-dx*(b[1]-a[1]))/det;
          if(u<0 || v<0 || u+v>1) continue;
          const key=j+','+k;
          if(!rays.has(key)) rays.set(key,[]);
          rays.get(key).push({depth:a[2]+u*(b[2]-a[2])+v*(c[2]-a[2]),normal});
        }
      }
    }
    for(const [key,hits] of rays) {
      hits.sort((a,b)=>a.depth-b.depth);
      for(let i=1;i<hits.length;i++) {
        const a=hits[i-1], b=hits[i];
        if(a.normal[axis]>=0 || b.normal[axis]<=0 ||
           a.normal.reduce((sum,n,k)=>sum+n*b.normal[k],0)>-0.8) continue;
        const width=(b.depth-a.depth)*scale;
        if(width<=0) continue;
        samples++;
        minimum=Math.min(minimum,width);
        if(width<nozzle-1e-6) {
          thin++;
          if(defects && defects.length<Math.min(10000,maxSamples)) { const [j,k]=key.split(",").map(Number); defects.push({axis,lo:a.depth,hi:b.depth,
            x:(k+0.5)*step,z:(j+0.5)*step}); }
        }
      }
    }
  }
  return {thin,samples,minimum};
}

// Preserve the source. Move shared vertices together, only within a small
// neighbourhood of an opposed pair, and reject changes to the envelope.
export function reinforcePhotoStl(buffer,nozzle,maxSamples=100,minShift=0) {
  const defects=[];
  const before=thinPhotoWalls(buffer,nozzle,1,defects,maxSamples);
  if(!before.thin || before.thin>defects.length || nozzle>1) return {before};
  // Retry from the original, never accumulate offsets on an edited mesh.
  for (const fraction of [0.35,0.39,0.49,0.60]) {
    if(fraction<minShift) continue;
    const copy=tryReinforcement(buffer,nozzle,defects,fraction);
    if (!copy) continue;
    const after=thinPhotoWalls(copy,nozzle);
    if (after.samples && !after.thin && inspectPhotoStlTopology(copy).edgeCheckPassed) {
      return {before,after,copy};
    }
  }
  // At the end of a taper a discontinuous displacement can invert
  // triangles. Retry sparse tips with a bounded smooth field instead.
  // For densely sampled curved walls preserve the base and rim planes.
  // Limit retries to the same vertex/sample work budget as the first pass.
  // The sparse fallback also tries expansion along measured axes alone.
  // Lower that transition by at most 15% of the shift to support its edge.
  const sparse=defects.length<=100;
  const attempts=sparse ? [.45,.6,.8,.35] : [.35,.49,.6];
  for(const fraction of attempts) {
    if(fraction<minShift) continue;
    const contact=sparse && fraction===.35;
    const copy=tryReinforcement(buffer,nozzle,defects,fraction,true,contact);
    if(!copy) continue;
    const after=thinPhotoWalls(copy,nozzle);
    if(after.samples && !after.thin && inspectPhotoStlTopology(copy).edgeCheckPassed) {
      return {before,after,copy};
    }
  }
  return {before};
}

function tipShift(p,wall,defects,fraction,contact,curved) {
  const sums=[0,0,0];
  let weight=0;
  for(const d of defects) {
    const delta=[d.x,d.x,d.z];
    delta[d.axis]=(d.lo+d.hi)/2;
    const offsets=p.map((n,k)=>n-delta[k]);
    const r=Math.hypot(...offsets)/(4*wall);
    if(r>=1) continue;
    const w=(1-r*r)**3;
    weight+=w;
    offsets.forEach((v,k)=>{if(!contact || k===d.axis) sums[k]+=w*v;});
  }
  if(!weight) return [0,0,0];
  const radius=wall*(contact ? .2 : curved ? .6 : .4);
  const amplitude=wall*fraction*Math.min(1,weight);
  return sums.map((v,k)=>amplitude*(contact && k===2 ? -.15 : Math.tanh(v/(radius*weight))));
}

function tryReinforcement(buffer,nozzle,defects,fraction,smooth=false,contact=false) {
  const copy=buffer.slice(0);
  const view=new DataView(copy);
  const count=view.getUint32(80,true);
  const size=fitPhotoStl(buffer,[1000,1000,1000]).size;
  const nearby=indexWallSamples(defects,nozzle);
  let work=12000000;
  for(let i=0;i<count;i++) {
    const start=84+50*i;
    const points=[];
    for(let j=0;j<3;j++) {
      const offset=start+12+j*12;
      const p=[0,1,2].map(k=>view.getFloat32(offset+4*k,true));
      const candidates=nearby(p);
      work-=candidates.length;
      if(work<0 && defects.length>100) return null;
      const delta=smooth?tipShift(p,nozzle,candidates,fraction,contact,defects.length>100):localWallShift(p,nozzle,candidates,fraction);
      for(let k=0;k<(smooth && defects.length<=100?3:2);k++) {
        if(!delta[k]) continue;
        // Near an outside tangent several vertices can otherwise collapse
        // onto the same bounding plane. Keep a positive gap on curved walls.
        const gap=delta[k]>0?size[k]-p[k]:p[k];
        if(smooth && defects.length>100) {
          p[k]+=Math.sign(delta[k])*Math.min(Math.abs(delta[k]),gap*.6);
        } else p[k]+=delta[k];
        if(p[k]<0 || p[k]>size[k]) {
          if(defects.length<=100) return null;
          p[k]=Math.max(0,Math.min(p[k],size[k]));
        }
        view.setFloat32(offset+k*4,p[k],true);
      }
      points.push(p);
    }
    const [a,b,c]=points;
    const n=[0,1,2].map(i=>{
      const j=(i+1)%3,k=(i+2)%3;
      return (b[j]-a[j])*(c[k]-a[k])-(b[k]-a[k])*(c[j]-a[j]);
    });
    const length=Math.hypot(...n);
    if(!length || n.reduce((sum,v,j)=>sum+v*view.getFloat32(start+4*j,true),0)<0.001*length) return null;
    n.forEach((v,j)=>view.setFloat32(start+j*4,v/length,true));
  }
  const finalSize=fitPhotoStl(copy,[1000,1000,1000]).size;
  return finalSize.every((n,i)=>n===size[i]) ? copy : null;
}

export function localWallShift(p,nozzle,defects,fraction) {
  const delta=[0,0,0];
  const closest=[Infinity,Infinity];
  for(const {axis,lo,hi,x,z} of defects) {
    const d=p[axis]-(lo+hi)/2;
    const r=Math.hypot(p[1-axis]-x,p[2]-z,d)/(4*nozzle);
    if(r>=1) continue;
    const shift=Math.sign(d)*nozzle*fraction*(1-r*r)**2;
    // Neighbouring tips may have opposite outward directions. Prefer
    // samples on this layer: a stronger offset from a different layer
    // can push a vertex across the centre of its own thin section.
    const distance=Math.hypot(p[1-axis]-x,3*(p[2]-z));
    if(distance<closest[axis]) {
      closest[axis]=distance;
      delta[axis]=shift;
    }
  }
  return delta;
}

// A local shift has compact support within four nozzle diameters. Index by
// height without changing the order used to break ties within each bucket.
function indexWallSamples(defects,nozzle) {
  if(defects.length<=100) return ()=>defects;
  const bands=new Map();
  const key=z=>Math.floor(z/(4*nozzle));
  for(const d of defects) {
    for(let i=key(d.z)-1;i<=key(d.z)+1;i++) {
      if(!bands.has(i)) bands.set(i,[]);
      bands.get(i).push(d);
    }
  }
  return p=>bands.get(key(p[2]))||[];
}
