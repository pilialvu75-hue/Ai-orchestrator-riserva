import { readStudioStl } from './studio_3d_preview.mjs';
import { inspectPhotoStlTopology, reinforcePhotoStl, thinPhotoWalls } from './studio_3d_fdm.mjs';

// The same local frame is used for wall sampling and the slicer's bed centre.
// Derive normals from winding: binary STL facet normals may be zero or stale.
export function normalizePrintMesh(input) {
  const {faces,bounds}=readStudioStl(input,true);
  const size=bounds.map(([lo,hi])=>hi-lo);
  if (size.some(d=>!Number.isFinite(d) || d<=0 || d>1000)) throw Error('dimensions');
  const buffer=new ArrayBuffer(84+50*faces.length);
  const view=new DataView(buffer);
  view.setUint32(80,faces.length,true);
  faces.forEach((face,i)=>{
    const start=84+50*i;
    const [a,b,c]=face;
    const normal=[0,1,2].map(k=>{
      const j=(k+1)%3,l=(k+2)%3;
      return (b[j]-a[j])*(c[l]-a[l])-(b[l]-a[l])*(c[j]-a[j]);
    });
    const length=Math.hypot(...normal);
    if (!Number.isFinite(length) || !length) throw Error('faces');
    normal.forEach((n,j)=>view.setFloat32(start+4*j,n/length,true));
    face.forEach((point,j)=>point.forEach((v,k)=>
      view.setFloat32(start+12+12*j+4*k,v-bounds[k][0],true)));
  });
  const topology=inspectPhotoStlTopology(buffer);
  if (!topology.edgeCheckPassed) throw Error('topology');
  return {buffer,size,topology};
}

// Meshy print-analyze v1: read only a bounded set of scalar fields.
// Never display task credentials, retrieve result links or assume a matching STL.
export function readMeshyReport(text) {
  if(typeof text!=='string' || text.length>2000000) throw Error('report');
  const job=JSON.parse(text);
  const p=job?.printability;
  if(job?.type!=='print-analyze' || job.status!=='SUCCEEDED' || p?._version!=='v1') throw Error('report');
  const m=p.metrics,profile=p.intended_print,walls=p.thin_walls;
  const counts=[m?.holes,m?.non_manifold_edges,m?.degenerate_faces,p.error_count,p.warning_count];
  const dimensions=profile?.dimensions_mm;
  if(!counts.every(n=>Number.isSafeInteger(n)&&n>=0) || typeof m?.is_watertight!=='boolean' ||
     !['fdm','sla','full_color'].includes(profile?.printer_type) || !Array.isArray(dimensions)||dimensions.length!==3 ||
     !dimensions.every(n=>Number.isFinite(n)&&n>0&&n<=100000) ||
     !Number.isFinite(profile.wall_thickness_mm)||profile.wall_thickness_mm<=0 ||
     !Number.isFinite(walls?.thin_area_ratio)||walls.thin_area_ratio<0||walls.thin_area_ratio>1)
    throw Error('report');
  return {closed:m.is_watertight,holes:m.holes,nonManifold:m.non_manifold_edges,
    degenerate:m.degenerate_faces,errors:p.error_count,warnings:p.warning_count,
    printer:profile.printer_type.toUpperCase(),dimensions,wall:profile.wall_thickness_mm,
    thinPercent:100*walls.thin_area_ratio};
}

// Conservative local repair, following the topology categories documented at
// https://docs.meshy.ai/en/api/repair-printability. Never weld near vertices.
// Close only one unambiguous three-edge gap, on explicit request.
export function repairPrintMesh(input,closeTriangle=false) {
  const {faces}=readStudioStl(input,true);
  const ids=new Map(),vertices=[],triangles=[],unique=new Set(),edges=new Map();
  const report={duplicates:0,degenerate:0,reversed:0,filled:0};
  const vertex=p=>{
    const key=p.join(',');
    if(!ids.has(key)) {ids.set(key,vertices.length);vertices.push(p);}
    return ids.get(key);
  };
  function add(face) {
    const id=triangles.length;
    triangles.push(face);
    for(let i=0;i<3;i++) {
      const a=face[i],b=face[(i+1)%3];
      const key=Math.min(a,b)*1000000+Math.max(a,b);
      const uses=edges.get(key)||[];
      if(uses.length>=2) throw Error('nonmanifold');
      uses.push({id,a,b});
      edges.set(key,uses);
    }
  }
  for(const face of faces) {
    const [a,b,c]=face;
    const u=b.map((x,i)=>x-a[i]),v=c.map((x,i)=>x-a[i]);
    if([0,1,2].every(i=>u[i]*v[(i+1)%3]===v[i]*u[(i+1)%3])) {
      report.degenerate++;
      continue;
    }
    const ids=face.map(vertex);
    const key=ids.slice().sort((x,y)=>x-y).join(':');
    if(unique.has(key)) {report.duplicates++;continue;}
    unique.add(key);
    add(ids);
  }
  const boundary=[...edges.values()].filter(row=>row.length===1).map(row=>row[0]);
  if(boundary.length) {
    const loop=[...new Set(boundary.flatMap(e=>[e.a,e.b]))];
    if(!closeTriangle || boundary.length!==3 || loop.length!==3 ||
       unique.has(loop.slice().sort((a,b)=>a-b).join(':'))) throw Error('opening');
    add(loop);
    report.filled++;
  }
  if(triangles.length<4 || triangles.length>300000) throw Error('topology');
  const adjacency=triangles.map(()=>[]);
  for(const [a,b] of edges.values()) {
    if(!b) throw Error('opening');
    const invert=Number(a.a===b.a);
    adjacency[a.id].push([b.id,invert]);
    adjacency[b.id].push([a.id,invert]);
  }
  const flip=new Int8Array(triangles.length).fill(-1);
  const queue=[0];
  flip[0]=0;
  let volume=0;
  const anchor=vertices[triangles[0][0]];
  for(let j=0;j<queue.length;j++) {
    const i=queue[j];
    for(const [next,reverse] of adjacency[i]) {
      const sign=flip[i]^reverse;
      if(flip[next]===-1) {flip[next]=sign;queue.push(next);}
      else if(flip[next]!==sign) throw Error('orientation');
    }
    const [a,b,c]=triangles[i].map(k=>vertices[k].map((n,d)=>n-anchor[d]));
    volume+=(flip[i]?-1:1)*(a[0]*(b[1]*c[2]-b[2]*c[1])+
      a[1]*(b[2]*c[0]-b[0]*c[2])+a[2]*(b[0]*c[1]-b[1]*c[0]));
  }
  if(queue.length!==triangles.length) throw Error('shells');
  if(!Number.isFinite(volume)||Math.abs(volume)<1e-10) throw Error('orientation');
  const out=new ArrayBuffer(84+50*triangles.length);
  const view=new DataView(out);
  view.setUint32(80,triangles.length,true);
  triangles.forEach((face,i)=>{
    const reverse=flip[i]^Number(volume<0);
    if(reverse) report.reversed++;
    const order=reverse?[face[0],face[2],face[1]]:face;
    order.forEach((id,j)=>vertices[id].forEach((value,k)=>
      view.setFloat32(96+i*50+j*12+k*4,value,true)));
  });
  const result=normalizePrintMesh(out);
  return {buffer:result.buffer,report};
}

// Estimate an orientation, never silently rotate fitted assemblies. Scores
// are geometric areas, not probabilities or a mechanical load rating.
export function printSurfaces(buffer,size) {
  const view=new DataView(buffer);
  const rows=['+Z','-Z','+X','-X','+Y','-Y'].map(up=>({
    up,contact:0,overhang:0,axis:'XYZ'.indexOf(up[1]),sign:up[0]==='+'?1:-1
  }));
  let volume=0,area=0;
  for(let i=0;i<view.getUint32(80,true);i++) {
    const off=96+i*50;
    const [a,b,c]=[0,12,24].map(offset=>[0,4,8].map(k=>view.getFloat32(off+offset+k,true)));
    const n=[0,1,2].map(axis=>{
      const j=(axis+1)%3,k=(axis+2)%3;
      return (b[j]-a[j])*(c[k]-a[k])-(b[k]-a[k])*(c[j]-a[j]);
    });
    const length=Math.hypot(...n);
    volume+=a.reduce((sum,v,j)=>sum+v*n[j],0)/6;
    area+=length/2;
    for(const row of rows) {
      const {axis,sign}=row;
      if(sign*n[axis]>-Math.SQRT1_2*length) continue;
      const base=sign===1?0:size[axis];
      if(Math.max(Math.abs(a[axis]-base),Math.abs(b[axis]-base),Math.abs(c[axis]-base))<=.001)
        row.contact+=length/2;
      else row.overhang+=length/2;
    }
  }
  const options=rows.filter(row=>row.contact>0 && size[row.axis]<=350 &&
    size.every((n,i)=>i===row.axis||n<=220));
  options.sort((a,b)=>a.overhang-b.overhang||b.contact-a.contact);
  return {surface_mm2:area,volume_mm3:Math.abs(volume),bed_mm2:rows[0].contact,
    overhang_mm2:rows[0].overhang,suggested_up:options[0]?.up??null};
}

export function printReview(input,nozzle,wall=nozzle,minShift=0) {
  if (!Number.isFinite(nozzle) || nozzle<0.1 || nozzle>1) throw Error('nozzle');
  // The target is a design constraint; it never changes the physical nozzle
  // used to estimate the G-code bead footprint.
  if (!Number.isFinite(wall) || wall<nozzle || wall>1) throw Error('wall');
  const {buffer,size,topology}=normalizePrintMesh(input);
  const defects=[];
  const original=thinPhotoWalls(buffer,wall,1,defects,10000);
  if (!original.samples || original.thin>defects.length) throw Error('budget');
  const {after,copy}=original.thin ? reinforcePhotoStl(buffer,wall,10000,minShift) : {};
  // Keep the intended print dimensions separate from the sampling result.
  // Reference: https://docs.meshy.ai/en/api/analyze-printability
  return {
    intended_print:{printer_type:'fdm',height_mm:size[2],dimensions_mm:size,nozzle_mm:nozzle,wall_thickness_mm:wall},
    metrics:topology, surfaces:printSurfaces(copy||buffer,size),
    samples:original.samples, before:original.thin, remaining:(after||original).thin,
    minimum:(after||original).minimum, copy, defects
  };
}

const roles=new Set(['Perimeter','External perimeter','Overhang perimeter','Solid infill',
  'Internal infill','Top solid infill','Gap fill','Bridge infill']);

function extrusionSettings(text) {
  if (!text.startsWith('; AIVEXUS FDM preview v1\n') && !/^; generated by PrusaSlicer 2\./.test(text)) throw Error('format');
  const config=new Map();
  for (const match of text.slice(-65536).matchAll(/^; (\w+) = ([^\r\n]*)/gm)) {
    config.set(match[1],match[2]);
  }
  if (config.get('use_volumetric_e')!=='0' || config.get('filament_diameter')?.includes(','))
    throw Error('profile');
  const first=Number(config.get('first_layer_height'));
  const layer=Number(config.get('layer_height'));
  const filament=Number(config.get('filament_diameter'));
  const nozzle=Number(config.get('nozzle_diameter'));
  if (!(first>0 && first<=1 && layer>=0.04 && layer<=1 && filament>1 && filament<4 &&
        nozzle>=0.1 && nozzle<=1 && Number(config.get('z_offset'))===0 &&
        ['0','1'].includes(config.get('use_relative_e_distances')) && Number(config.get('extrusion_multiplier'))===1))
    throw Error('profile');
  return {supportDeclared:['0','1'].includes(config.get('support_material')),
    automatic:config.get('support_material')==='1' && config.get('support_material_auto')==='1',
    first,layer,filament,nozzle,relative:config.get('use_relative_e_distances')==='1'};
}

// Absolute XYZ, single-tool PrusaSlicer G-code. Never execute machine commands.
export function auditPaths(text,review,centre) {
  const {first,layer,filament,nozzle,relative,automatic,supportDeclared}=extrusionSettings(text);
  const {dimensions_mm:size,nozzle_mm}=review.intended_print;
  if ((!review.defects.length && !supportDeclared && !text.startsWith('; AIVEXUS FDM preview v1\n')) || Math.abs(nozzle-nozzle_mm)>1e-6 || centre.length!==2 ||
      centre.some(n=>!Number.isFinite(n))) throw Error('profile');
  // The local fine profile absorbs a short tip in the preceding layer.
  // Verify the exact top, bead height and printer limits before using it.
  const final=text.startsWith('; AIVEXUS FDM preview v1\n')
    ?Number(text.slice(-256).match(/^; aivexus_final_layer = ([0-9.]+)$/m)?.[1]??0):0;
  const regular=Math.floor(size[2]/layer+1e-6);
  const end=regular*layer;
  const lastHeight=final-(end-layer);
  if(final!==0 && (!Number.isFinite(final) || first!==layer || regular<1 ||
      Math.abs(final-size[2])>.00051 || lastHeight<=layer ||
      lastHeight>Math.min(.2,nozzle/2)+.00051)) throw Error('profile');
  const layers=new Map(), samples=[];
  for (const d of review.defects) {
    const top=first+Math.max(0,Math.ceil((d.z-first)/layer-1e-7))*layer;
    const z=Math.round(1000*(final && top>=end-1e-7?final:top));
    if (!layers.has(z)) layers.set(z,[]);
    const row=layers.get(z);
    for(let i=0;i<5;i++) {
      const depth=d.lo+(d.hi-d.lo)*i/4;
      const sample={x:(d.axis===0?depth:d.x)+centre[0]-size[0]/2,
        y:(d.axis===0?d.x:depth)+centre[1]-size[1]/2,z:d.z,margin:null};
      row.push(sample);
      samples.push(sample);
    }
  }
  // The maximum accepted bead radius is half a nozzle. Search only the
  // expanded XY bounds of each extrusion, even on densely sampled shells.
  for(const row of layers.values()) row.sort((a,b)=>a.x-b.x);
  let x=0,y=0,z=0,e=0,debt=0,top=-1,role='',maxZ=0;
  let minX=Infinity,minY=Infinity,maxX=-Infinity,maxY=-Infinity;
  let absolute=false,modeSet=false,compared=0;
  const supportLayers=new Set();
  let supportMoves=0, interfaceMoves=0;
  const area=Math.PI*(filament/2)**2;
  for(let offset=0;offset<text.length;) {
    let end=text.indexOf('\n',offset);
    if(end<0) end=text.length;
    const line=text.slice(offset,end).trim();
    offset=end+1;
    // PrusaSlicer retains the previous role across layers until TYPE changes.
    // A one-perimeter cylinder may have a single TYPE for the entire object.
    if(line.startsWith(';Z:')) { top=Math.round(Number(line.slice(3))*1000);continue; }
    if(line.startsWith(';TYPE:')) {role=line.slice(6);continue;}
    if(!line || line.startsWith(';')) continue;
    const cmd=line.split(';',1)[0].trim();
    if(cmd==='M82' || cmd==='M83') {
      if((cmd==='M83')!==relative) throw Error('profile');
      modeSet=true;
      continue;
    }
    if(cmd==='G90') {absolute=true;continue;}
    if(/^G92 E-?(?:[0-9]+(?:[.][0-9]*)?|[.][0-9]+)$/.test(cmd)) {
      e=Number(cmd.slice(5));
      continue;
    }
    // Reject unsupported motion and scaling instead of trusting an old pose.
    if (/^(?:G(?![01] |21$|28(?: |$)|4 )|M(?:200|221)\b|T(?!0$)|N\d|SET_GCODE_OFFSET)/.test(cmd))
      throw Error('unsupported');
    if(!/^G[01] /.test(cmd)) continue;
    if(!absolute && !modeSet && /^G1 Z[0-9.]+ F[0-9.]+$/.test(cmd)) continue;
    if(!absolute || !modeSet) throw Error('mode');
    let a=x,b=y,c=e;
    for(const entry of cmd.slice(3).split(/\s+/)) {
      const n=Number(entry.slice(1));
      if(!Number.isFinite(n)) throw Error('syntax');
      switch(entry[0]) {
        case 'X':a=n;break;
        case 'Y':b=n;break;
        case 'Z':z=n;break;
        case 'E':c=relative?e+n:n;break;
        case 'F':break;
        default:throw Error('syntax');
      }
    }
    const deposited=Math.max(0,c-e-debt);
    debt=Math.max(0,debt+e-c);
    if(deposited>0 && (x!==a || y!==b) &&
        (role==='Support material' || role==='Support material interface')) {
      // Support-only layers can have their own Z spacing.
      if(z<=0) throw Error('layer');
      supportLayers.add(Math.round(z*1000));
      if(role==='Support material interface') interfaceMoves++;
      else supportMoves++;
    }
    if(deposited>0 && roles.has(role) && (x!==a || y!==b)) {
      if(Math.abs(z-top/1000)>0.001) throw Error('layer');
      minX=Math.min(minX,a,x);maxX=Math.max(maxX,a,x);
      minY=Math.min(minY,b,y);maxY=Math.max(maxY,b,y);
      maxZ=Math.max(maxZ,z);
      const points=layers.get(top);
      if(points) {
        const length=Math.hypot(a-x,b-y);
        const h=final && top===Math.round(final*1000)?lastHeight:
          top===Math.round(first*1000)?first:layer;
        const flow=deposited*area/length;
        const width=Math.min(nozzle,flow/h+h*(1-Math.PI/4));
        if (width < nozzle*0.25) {x=a;y=b;e=c;continue;}
        let left=0,right=points.length;
        const low=Math.min(x,a)-nozzle/2,high=Math.max(x,a)+nozzle/2;
        while(left<right) {
          const mid=(left+right)>>>1;
          if(points[mid].x<low) left=mid+1;
          else right=mid;
        }
        for(let i=left;i<points.length && points[i].x<=high;i++) {
          const p=points[i];
          if (p.y<Math.min(y,b)-nozzle/2 || p.y>Math.max(y,b)+nozzle/2) continue;
          if(++compared>20000000) throw Error('budget');
          const t=Math.max(0,Math.min(1,((p.x-x)*(a-x)+(p.y-y)*(b-y))/length**2));
          const margin=width/2-Math.hypot(p.x-x-t*(a-x),p.y-y-t*(b-y));
          if(p.margin===null || margin>p.margin) p.margin=margin;
        }
      }
    }
    x=a;y=b;e=c;
  }
  if((final && Math.abs(maxZ-final)>.00051) || Math.abs(maxZ-size[2])>2*layer+.001 ||
      [[minX,maxX],[minY,maxY]].some(([lo,hi],i)=>
        Math.abs((lo+hi)/2-centre[i])>nozzle || Math.abs(hi-lo-size[i])>nozzle*3))
    throw Error('alignment');
  return {first,layer,supports:{automatic,layers:supportLayers.size,supportMoves,interfaceMoves},
    total:samples.length,covered:samples.filter(p=>p.margin!==null && p.margin>=0).length,
    missing:samples.filter(p=>p.margin===null || p.margin<0)};
}

// Re-slice the original with a larger reinforcement target only when the
// deposited paths leave gaps. Never patch machine instructions in place.
export async function automaticSlice(input,nozzle,wall,centre) {
  const {sliceFdm}=await import('./studio_3d_slice.mjs');
  const original=printReview(input,nozzle,wall);
  let best;
  for(const shift of [0,'fill','fine',.49,.60]) {
    const fill=shift==='fill';
    if(fill && (!best || !best.paths.missing.length)) continue;
    const fine=shift==='fine';
    if(fine && (!best || nozzle<.25 || !original.before)) continue;
    let current;
    try {
      current=shift===0||fine||fill?original:printReview(input,nozzle,wall,shift);
      if(current.remaining) throw Error('thin');
      const mesh=normalizePrintMesh(current.copy||input).buffer;
      const {code,count,segments,unresolved,reinforced}=sliceFdm(mesh,nozzle,centre,fine?[]:best?.paths.missing,fine,fill);
      const paths=auditPaths(code,original,centre);
      if(!best || unresolved.length+paths.missing.length<best.unresolved.length+best.paths.missing.length) {
        const {copy,defects,...summary}=current;
        best={summary,copy,paths,count,segments,code,unresolved,reinforced};
      }
      if((!paths.missing.length && !unresolved.length) || !original.before) break;
    } catch(error) {
      // A complex model may exceed the local projection or toolpath limit.
      // Return the reviewed part only, never a partial or unverified G-code.
      if(!best && error.message==='budget' && current && !current.remaining && current.samples) {
        const {copy,defects,...summary}=current;
        return {summary,copy:copy||normalizePrintMesh(input).buffer,handoff:true};
      }
      if(!best && (error.message==='budget'||error.message==='bed'||!original.before)) throw error;
      if(best && !fine && !fill && error.message!=='thin') break;
      if(!best && shift===.60) throw error;
    }
  }
  if(!best) throw Error('section');
  return best;
}

// Worker only. File parsing and reinforcement stay off the Flutter UI thread.
if (typeof WorkerGlobalScope !== 'undefined' && self instanceof WorkerGlobalScope) {
  self.onmessage=async ({data})=>{
    try {
      const {stl,nozzle,wall,centre,gcode,slice}=data;
      if (!stl.size || stl.size>15000084 || (gcode && gcode.size>160000000)) throw Error('size');
      if(data.repair) {
        const {buffer,report}=repairPrintMesh(await stl.arrayBuffer(),data.patch===true);
        self.postMessage({repair:report,buffer},[buffer]);
        return;
      }
      if(slice) {
        const result=await automaticSlice(await stl.arrayBuffer(),nozzle,wall,centre);
        self.postMessage(result,result.copy?[result.copy]:[]);
        return;
      }
      const report=printReview(await stl.arrayBuffer(),nozzle,wall);
      const {copy,defects,...summary}=report;
      self.postMessage({summary,copy},copy?[copy]:[]);
      if(gcode) {
        const paths=auditPaths(await gcode.text(),report,centre);
        self.postMessage({paths});
      }
    } catch (error) {
      self.postMessage({error:error.message});
    }
  };
}
