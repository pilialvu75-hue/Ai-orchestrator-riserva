import Clipper from './studio_3d_clipper.mjs';
import { readStudioStl } from './studio_3d_preview.mjs';

// Keep intersections on a micron grid. Always interpolate low to high so
// adjacent triangles agree exactly, even when their winding is reversed.
function contours(faces,z) {
  const edges=new Map();
  for(const face of faces) {
    const cut=[];
    for(let i=0;i<3;i++) {
      let a=face[i],b=face[(i+1)%3];
      if(a[2]>b[2]) [a,b]=[b,a];
      if(a[2]>z || b[2]<=z) continue;
      const t=(z-a[2])/(b[2]-a[2]);
      const X=Math.round(1000*(a[0]+t*(b[0]-a[0])));
      const Y=Math.round(1000*(a[1]+t*(b[1]-a[1])));
      cut.push({X,Y,key:X+','+Y});
    }
    if(!cut.length || cut[0].key===cut[1].key) continue;
    for(const p of cut) {
      if(!edges.has(p.key)) edges.set(p.key,[]);
      edges.get(p.key).push(cut.find(q=>q!==p));
    }
  }
  const rings=[];
  for(const [key,links] of edges) {
    if(links.length!==2) throw Error('section');
    let prev=key,p=links[0];
    const ring=[];
    while(true) {
      const pair=edges.get(p.key);
      if(pair?.length!==2) throw Error('section');
      edges.delete(p.key);
      ring.push(p);
      if(p.key===key) break;
      const next=pair.find(q=>q.key!==prev);
      if(!next) throw Error('section');
      prev=p.key;
      p=next;
    }
    if(ring.length<3) throw Error('section');
    rings.push(ring);
  }
  return Clipper.Clipper.SimplifyPolygons(rings,Clipper.PolyFillType.pftEvenOdd);
}

function inset(paths,distance) {
  const offset=new Clipper.ClipperOffset(2,2);
  offset.AddPaths(paths,Clipper.JoinType.jtRound,Clipper.EndType.etClosedPolygon);
  const out=[];
  offset.Execute(out,-distance);
  return out;
}

// Clip alternating solid raster lines by parity, including nested cavities.
function fill(paths,pitch,swap,move) {
  const rows=new Map();
  for(const ring of paths) {
    let a=ring.at(-1);
    for(const b of ring) {
      const [x,y]=swap?[a.Y,a.X]:[a.X,a.Y];
      const [u,v]=swap?[b.Y,b.X]:[b.X,b.Y];
      for(let j=Math.ceil(Math.min(y,v)/pitch);j*pitch<Math.max(y,v);j++) {
        if(!rows.has(j)) rows.set(j,[]);
        rows.get(j).push(Math.round(x+(j*pitch-y)*(u-x)/(v-y)));
      }
      a=b;
    }
  }
  const point=(x,y)=>swap?{X:y,Y:x}:{X:x,Y:y};
  for(const j of [...rows.keys()].sort((a,b)=>a-b)) {
    const row=rows.get(j).sort((a,b)=>a-b);
    if(row.length%2) throw Error('section');
    if(j%2) row.reverse();
    for(let i=0;i<row.length;i+=2) {
      if(row[i]===row[i+1]) continue;
      move(point(row[i],j*pitch),false);
      move(point(row[i+1],j*pitch),true);
    }
  }
}

// Restrict a retry to previously missed wall samples on this layer. A
// circular patch must overlap existing material, and may not merge islands,
// close a hole or extend the XY envelope. No isolated dots in empty space.
function reinforceSection(paths,points,pitch,size) {
  // The five tests across one wall can all miss. Try a single bead at
  // their midpoint before growing several overlapping regions.
  const groups=[];
  for(const p of points) {
    const group=groups.find(g=>Math.hypot(p.X-g[0].X,p.Y-g[0].Y)<pitch*.45);
    if(group) group.push(p);
    else groups.push([p]);
  }
  const midpoints=groups.map(g=>({
    X:g.reduce((sum,p)=>sum+p.X,0)/g.length,
    Y:g.reduce((sum,p)=>sum+p.Y,0)/g.length
  }));
  for(const factor of [.66,.55,.45,.36,.33]) {
    const result=patchSection(paths,midpoints,pitch*factor,size);
    if(result!==paths) return result;
  }
  return paths;
}

function patchSection(paths,points,radius,size) {
  const circles=[];
  if(paths.reduce((n,ring)=>n+ring.length,0)*points.length>100000) throw Error('budget');
  for(const point of points) {
    const ring=Array.from({length:24},(_,j)=>{
      const angle=Math.PI*j/12;
      return {X:Math.round(point.X+radius*Math.cos(angle)),Y:Math.round(point.Y+radius*Math.sin(angle))};
    });
    if(ring.some(p=>p.X<0||p.Y<0||p.X>size[0]*1000||p.Y>size[1]*1000)) continue;
    if(![point,...ring].some(p=>paths.reduce((inside,path)=>inside!==!!Clipper.Clipper.PointInPolygon(p,path),false))) continue;
    circles.push(ring);
  }
  if(!circles.length) return paths;
  const clip=new Clipper.Clipper();
  clip.AddPaths(paths,Clipper.PolyType.ptSubject,true);
  clip.AddPaths(circles,Clipper.PolyType.ptClip,true);
  const out=[];
  const rule=Clipper.PolyFillType.pftNonZero;
  if(!clip.Execute(Clipper.ClipType.ctUnion,out,rule,rule)) throw Error('section');
  const positive=rings=>rings.filter(p=>Clipper.Clipper.Orientation(p)).length;
  return out.length===paths.length && positive(out)===positive(paths)?out:paths;
}

export function sliceFdm(mesh,nozzle,centre,gaps=[],fine=false) {
  const {faces,bounds}=readStudioStl(mesh,true);
  const size=bounds.map(([lo,hi])=>hi-lo);
  if(nozzle<0.2 || nozzle>1 || !Number.isFinite(nozzle) || centre.length!==2 ||
     centre.some((c,i)=>!Number.isFinite(c)||c<size[i]/2 || c+size[i]/2>220) ||
     size[2]>350) throw Error('bed');
  // The second pass uses 80% of the nominal height, with the same nozzle.
  // Never leave an unprintably short cap if the preceding layer can absorb it.
  const nominal=Math.floor(Math.min(.2,nozzle/2)*1000)/1000;
  const h=fine?Math.floor(nominal*800)/1000:nominal;
  const full=Math.floor(size[2]/h+1e-6);
  const rest=size[2]-full*h;
  const combine=fine && full>0 && rest>.00001 && rest+h<=nominal+.00001;
  const count=full+(rest>.00001 && !combine?1:0);
  if((combine?size[2]:count*h)>350) throw Error('bed');
  if(!count || faces.length>300000) throw Error('budget');
  const bins=Array.from({length:count},()=>[]);
  // The final partial section can contain a tip above the nominal midpoint.
  const plane=i=>combine && i===count-1?size[2]:(i+1)*h;
  const middle=i=>((i===0?0:plane(i-1))+Math.min(size[2],plane(i)))/2;
  const layerAt=z=>Math.min(count-1,Math.max(0,Math.floor(z/h)));
  let budget=2500000;
  for(const face of faces) {
    const heights=face.map(p=>p[2]-bounds[2][0]);
    for(let i=layerAt(Math.min(...heights));i<count && middle(i)<Math.max(...heights);i++) {
      if(middle(i)<Math.min(...heights)) continue;
      if(--budget<0) throw Error('budget');
      bins[i].push(face);
    }
  }
  const pitch=Math.round(nozzle*1000);
  const origin=centre.map((v,i)=>v-size[i]/2-bounds[i][0]);
  const patches=new Map();
  if(gaps.length>500) throw Error('budget');
  for(const p of gaps) {
    const layer=Math.max(0,Math.min(count-1,Math.ceil(p.z/h-1e-7)-1));
    if(!patches.has(layer)) patches.set(layer,[]);
    patches.get(layer).push({X:1000*(p.x-origin[0]),Y:1000*(p.y-origin[1])});
  }
  const lines=['; AIVEXUS FDM preview v1','; Simulation only - no machine startup or shutdown','G21','G90','M83'];
  let last,width,segments=0,thickness=h;
  const unresolved=[],reinforced=[];
  function move(p,deposit) {
    if(lines.length>1500000) throw Error('budget');
    const x=p.X/1000+origin[0],y=p.Y/1000+origin[1];
    let cmd='G1 X'+x.toFixed(4)+' Y'+y.toFixed(4);
    if(deposit) {
      const length=Math.hypot(p.X-last.X,p.Y-last.Y)/1000;
      const volume=length*thickness*(width-thickness*(1-Math.PI/4));
      cmd+=' E'+(volume/(Math.PI*.875**2)).toFixed(7)+' F1200';
      segments++;
    } else cmd+=' F3600';
    lines.push(cmd);
    last=p;
  }
  for(const [i,active] of bins.entries()) {
    thickness=combine && i===count-1?h+rest:h;
    const z=plane(i).toFixed(3);
    const section=contours(active,bounds[2][0]+middle(i));
    const polygons=patches.has(i)?reinforceSection(section,patches.get(i),pitch,size):section;
    if(polygons!==section) reinforced.push(z);
    // If erosion eliminates a closed feature, retry with a narrower bead.
    // Never consider a missing hole or island a successful repair.
    const survives=(poly)=>shells.some(s=>{
      const outer=Clipper.Clipper.Orientation(poly);
      if(Clipper.Clipper.Orientation(s)!==outer) return false;
      return Clipper.Clipper.PointInPolygon(outer?s[0]:poly[0],outer?poly:s)!==0;
    });
    let shells;
    for(const ratio of [1,.75,.5]) {
      width=nozzle*ratio;
      shells=inset(polygons,pitch*ratio/2);
      if(polygons.every(survives)) break;
      if(ratio===.5) unresolved.push(z);
    }
    if(!shells.length) continue;
    lines.push(';Z:'+z,'G1 Z'+z+' F600',';TYPE:External perimeter');
    for(const ring of shells) {
      move(ring.at(-1),false);
      for(const p of ring) move(p,true);
    }
    lines.push(';TYPE:Solid infill');
    const core=inset(polygons,1000*width+pitch/2);
    width=nozzle;
    fill(core,pitch,i%2,move);
  }
  lines.push('; use_volumetric_e = 0','; filament_diameter = 1.75','; extrusion_multiplier = 1',
    '; use_relative_e_distances = 1','; z_offset = 0','; nozzle_diameter = '+nozzle,
    '; first_layer_height = '+h,'; layer_height = '+h);
  if(combine) lines.push('; aivexus_final_layer = '+size[2].toFixed(3));
  return {unresolved,reinforced,code:lines.join('\n'),segments,count};
}
