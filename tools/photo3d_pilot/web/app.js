"use strict";
const $=id=>document.getElementById(id);
const phases = {scontorno:[0,"Rimozione dello sfondo"],motore:[1,"Caricamento del motore"],ricostruzione:[2,"Ricostruzione 3D"],verifica:[3,"Verifica ed esportazione del modello"]};
function uploadMime(file){
 const ext=file.name.toLowerCase().split(".").pop();
 if(ext==="heic"||ext==="heif")return "image/"+ext;
 return file.type || ({jpg:"image/jpeg",jpeg:"image/jpeg",png:"image/png",webp:"image/webp"}[ext]||"application/octet-stream");
}
let cancelPreview=null,version=0,selected=null;
$("reviewed").addEventListener("change",()=>{$("exports").hidden=!$("reviewed").checked;});
for(const id of ["source","camera"]) $(id).addEventListener("change",()=>{
 const picked=$(id).files[0];
 if(!picked)return;
 selected=picked;
 $(id==="source"?"camera":"source").value="";
 $("selection").textContent="Foto selezionata: "+picked.name;
});
$("photo").addEventListener("submit",async e=>{
 e.preventDefault();const image=selected;
 if(!image){$("status").textContent="Scegli o scatta una foto prima di generare.";return;}
 if(image.size>12*1024*1024){$("status").textContent="La foto supera 12 MB.";return;}
 const id=++version;
 $("reviewed").checked=false;$("exports").hidden=true;
 $("go").disabled=true;$("result").hidden=true;$("status").textContent="Foto in invio…";$("steps").value=0;$("steps").hidden=false;
 if(cancelPreview){cancelPreview();cancelPreview=null}
 try{
   const r=await fetch("/api/foto3d",{method:"POST",headers:{"Content-Type":uploadMime(image),"X-Altezza-MM":$("mm").value},body:image});
   const data=await r.json();if(!r.ok)throw Error(data.errore);
   const path="/api/foto3d/"+data.prova;
   const until=Date.now()+200000;
   let out;
   while(Date.now()<until){
     const result=await fetch(path,{cache:"no-store"});
     out=await result.json();
     if(!result.ok||out.stato==="errore")throw Error(out.errore);
     if(out.stato==="pronto")break;
     const phase=Object.hasOwn(phases,out.fase)?phases[out.fase]:null;
     if(phase){
       $("steps").value=phase[0];
       const label=phase[1]+" ("+(phase[0]+1)+"/4)";
       if($("status").textContent!==label)$("status").textContent=label;
     }
     await new Promise(resolve=>setTimeout(resolve,1100));
   }
   if(out?.stato!=="pronto")throw Error("Non è arrivato un risultato dal motore.");
   const m=out.risultato;
   $("steps").value=4;
   $("status").textContent="Bozza 3D pronta · "+m.triangoli.toLocaleString("it-IT")+" triangoli · "+(m.altezza_mm?m.altezza_mm+" mm di altezza":"scala non impostata");
   const notes=["Ruota la bozza e controlla che non manchino parti o che non ci siano pezzi dello sfondo. Una superficie chiusa non prova la fedeltà alla foto."];
   if(m.bande_nere_rimosse)notes.push("Bande nere esterne rimosse.");
   if(m.percentuale_facce_scartate>=10)notes.push("Il motore ha scartato frammenti separati: controlla anche le parti sottili.");
   $("quality").textContent=notes.join(" ");
   $("cropped").src=path+"/anteprima-ritaglio.png";
   $("stl").href=path+"/modello.stl";
   $("glb").href=path+"/modello-colore.glb";
   $("zip").href=path+"/progetto-3d.zip";
   $("result").hidden=false;
   $("hint").textContent="Trascina per ruotare. Usa la rotella per ingrandire.";
   try{
      const payload=await (await fetch($("stl").href)).arrayBuffer();
      if(id===version)cancelPreview=drawMesh(payload);
   }catch{
      if(id===version)$("hint").textContent="L’anteprima non è disponibile: apri la bozza in uno slicer per controllarla prima di stampare.";
   }
 }catch(err){
   $("steps").hidden=true;
   $("status").textContent=err.message || "Generazione non riuscita.";
 }finally{$("go").disabled=false;}
});

function drawMesh(bytes){
 const stl=new DataView(bytes);
 const count=stl.getUint32(80,true), positions=new Float32Array(count*18), lo=[Infinity,Infinity,Infinity], hi=[-Infinity,-Infinity,-Infinity];
 if(!count||bytes.byteLength!==84+count*50)throw Error("STL non valido");
 for(let i=0;i<count;i++)for(let v=0;v<3;v++)for(let j=0;j<3;j++){
   const off=84+i*50, k=i*18+v*6;
   const a=stl.getFloat32(off+12+v*12+j*4,true);
   if(!Number.isFinite(a))throw Error("STL non valido");
   positions[k+j]=a;positions[k+3+j]=stl.getFloat32(off+j*4,true);
   lo[j]=Math.min(lo[j],a);hi[j]=Math.max(hi[j],a);
 }
 const span=Math.max(...hi.map((x,i)=>x-lo[i]));
 if(!span)throw Error("Mesh vuota");
 for(let i=0;i<positions.length;i+=6)for(let a=0;a<3;a++)positions[i+a]=2*(positions[i+a]-(hi[a]+lo[a])/2)/span;
 const c=$("mesh"), gl=c.getContext("webgl",{antialias:true});
 if(!gl)throw Error("WebGL non disponibile");
 const vertex=`attribute vec3 p;attribute vec3 n;uniform vec4 angle;uniform vec3 scale;varying vec3 vn;
 vec3 rot(vec3 v){float a=angle.x,b=angle.y,s=angle.z,t=angle.w;vec3 w=vec3(a*v.x+b*v.z,v.y,-b*v.x+a*v.z);return vec3(w.x,s*w.y-t*w.z,t*w.y+s*w.z);}
 void main(){vn=rot(vec3(n.x,n.z,-n.y));vec3 q=rot(vec3(p.x,p.z,-p.y));gl_Position=vec4(q*scale,1.);}`;
 const fragment=`precision mediump float;varying vec3 vn;void main(){float l=.37+.63*max(0.,dot(normalize(vn),normalize(vec3(.30,.60,-1.))));gl_FragColor=vec4(vec3(.31,.86,.78)*l,1.);}`;
 function shader(type,src){const x=gl.createShader(type);gl.shaderSource(x,src);gl.compileShader(x);if(!gl.getShaderParameter(x,gl.COMPILE_STATUS))throw Error("WebGL non disponibile");return x;}
 const v=shader(gl.VERTEX_SHADER,vertex),f=shader(gl.FRAGMENT_SHADER,fragment),p=gl.createProgram();
 gl.attachShader(p,v);gl.attachShader(p,f);gl.linkProgram(p);if(!gl.getProgramParameter(p,gl.LINK_STATUS))throw Error("WebGL non disponibile");
 gl.useProgram(p);
 const b=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,b);gl.bufferData(gl.ARRAY_BUFFER,positions,gl.STATIC_DRAW);
 for(const [name,off] of [["p",0],["n",12]]){const a=gl.getAttribLocation(p,name);gl.enableVertexAttribArray(a);gl.vertexAttribPointer(a,3,gl.FLOAT,false,24,off);}
 gl.enable(gl.DEPTH_TEST);gl.clearColor(.071,.106,.173,1.);
 const angle=gl.getUniformLocation(p,"angle"),scale=gl.getUniformLocation(p,"scale");
 let pitch=-.22,yaw=1.77,z=.75,drag=null;
 function paint(){
   const w=Math.round(c.clientWidth*Math.min(devicePixelRatio,2)),h=Math.round(c.clientHeight*Math.min(devicePixelRatio,2));
   if(!w||!h)return;
   if(c.width!==w||c.height!==h){c.width=w;c.height=h}
   gl.viewport(0,0,w,h);gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
   gl.uniform4f(angle,Math.cos(yaw),Math.sin(yaw),Math.cos(pitch),Math.sin(pitch));
   gl.uniform3f(scale,z*Math.min(1,h/w),z*Math.min(1,w/h),.49);
   gl.drawArrays(gl.TRIANGLES,0,count*3);
 }
 const stop=new AbortController();
 c.addEventListener("pointerdown",e=>{drag=[e.clientX,e.clientY];c.setPointerCapture(e.pointerId)},{signal:stop.signal});
 c.addEventListener("pointermove",e=>{if(!drag)return;yaw+=(e.clientX-drag[0])*.012;pitch+=(e.clientY-drag[1])*.012;drag=[e.clientX,e.clientY];paint()},{signal:stop.signal});
 for(const name of ["pointerup","pointercancel","lostpointercapture"])c.addEventListener(name,()=>drag=null,{signal:stop.signal});
 c.addEventListener("wheel",e=>{e.preventDefault();z=Math.max(.24,Math.min(3,z*(e.deltaY<0?1.12:.9)));paint()},{passive:false,signal:stop.signal});
 c.addEventListener("keydown",e=>{if(!e.key.startsWith("Arrow"))return;e.preventDefault();if(e.key==="ArrowLeft")yaw-=.15;if(e.key==="ArrowRight")yaw+=.15;if(e.key==="ArrowUp")pitch-=.15;if(e.key==="ArrowDown")pitch+=.15;paint()},{signal:stop.signal});
 const obs=new ResizeObserver(paint);obs.observe(c);paint();
 return ()=>{stop.abort();obs.disconnect();gl.deleteBuffer(b);gl.deleteProgram(p);gl.deleteShader(v);gl.deleteShader(f);};
}
