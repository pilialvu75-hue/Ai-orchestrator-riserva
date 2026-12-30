// Deterministic local sketches. Unsupported geometry goes back to the
// existing CAD or photo workflow instead of inventing a substitute.
const dimensions={
  box:['width','depth','height'],container:['width','depth','height','wall','base'],
  cylinder:['diameter','height'],ball:['diameter'],tube:['diameter','height','wall'],
  cup:['diameter','height','wall','base'],cone:['diameter','height']
};
const patterns={
  container:/\b(scatol[ae]|contenitor[ei]|bo[iî]te|box)\b/i,
  box:/\b(parallelepipedo|blocco|piastra|bloc|plaque|block|plate|cubo|cube)\b/i,
  cylinder:/\b(cilindro|cilindri|cylindre|cylinder)\b/i,
  ball:/\b(pall[ae]|pallone|sfera|sph[eè]re|ballon|boule|sphere|ball)\b/i,
  tube:/\b(tubo|tubetto|manicotto|tube|sleeve)\b/i,
  cup:/\b(bicchiere|vaso|vasetto|verre|vase|tumbler|cup)\b/i,
  cone:/\b(cono|c[oô]ne|cone)\b/i
};
const measures={
  width:'larghezza|larg[oa]|largeur|width|wide|lato|side|côté',
  depth:'profondità|profondita|profond[oa]|profondeur|depth|deep',
  height:'altezza|alt[oa]|hauteur|height|high|tall',
  diameter:'diametro(?: esterno)?|diamètre(?: extérieur)?|outer diameter|diameter|ø',
  wall:'paret[ei]|spessore|parois?|épaisseur|wall(?: thickness)?',
  base:'fondo|fond|base|bottom'
};
export function parsePrintBrief(text) {
  // Match complete measurements. A partial numeric prefix would silently turn
  // a thread size, a fraction or a decimal into the wrong physical dimension.
  const request=text.toLowerCase().trim()
    .replace(/\b(?:millimetr[oi]|millim[eè]tres?|millimeters?)\b/g,'mm')
    .replace(/\b(?:centimetr[oi]|centim[eè]tres?|centimeters?)\b/g,'cm')
    .replace(/\b(?:metr[oi]|m[eè]tres?|meters?)\b/g,'m')
    .replace(/(^|[\s=:])([.,])(?=\d)/g,'$10$2');
  if(/[-−]\s*\d|\d\s*(?:in|inch|inches|pollic[ei]|pouces?|ft|dm|km|µm|mil|["″'′])(?:\b|$)|\d\s*[/⁄]\s*\d|[¼½¾⅓⅔⅛⅜⅝⅞]|\d[.,]\d+[.,]\d|\d[eE][+-]?\d/.test(request))
    throw Error('unit');
  const kinds=Object.keys(patterns).filter(key=>patterns[key].test(request));
  if(kinds.length!==1 || /\b(?:manic[oi]|for[oi]|filettat\w*|trou|anse|hole|handle|thread|conic[oa]|coperchio|lid|couvercle|incis\w*|ovale|hollow|cav[oa]|arrotondat\w*|raggio|radius|intern[oa]|intérieur|inner)\b/i.test(request))
    return null;
  const kind=kinds[0],required=dimensions[kind];
  const values={};
  if(/\d\s*(?:cm|mm|m)?\s*[x×*]\s*\d/.test(request) && !required.includes('width')) return null;
  if((request.match(/\d\s*(?:x|×|\*)\s*\d/g)||[]).length>2) return null;
  if(kind==='box'&&/\b(?:paret[ei]|fondo|parois?|bottom|walls?)\b/i.test(request)) return null;
  const units=[...request.matchAll(/\d\s*(mm|cm|m)\b/g)].map(m=>m[1]);
  const unit=new Set(units).size===1?units[0]:units.length?null:'mm';
  const mm=(raw,u=unit)=>{
    if(!u) throw Error('unit');
    return Number(raw.replace(',','.'))*({m:1000,cm:10,mm:1}[u]);
  };
  for(const key of required) {
    const re=new RegExp('(?:^|[^a-z])(?:'+measures[key]+')\\s*(?:di|de|da|:|=)?\\s*(\\d+(?:[.,]\\d+)?)\\s*(mm|cm|m)?\\b','igu');
    const matches=[...request.matchAll(re)].map(m=>mm(m[1],m[2]));
    if(new Set(matches).size>1) throw Error('conflict');
    if(matches.length) values[key]=matches[0];
  }
  const triplet=request.match(/(\d+(?:[.,]\d+)?)\s*(?:x|×|\*)\s*(\d+(?:[.,]\d+)?)\s*(?:x|×|\*)\s*(\d+(?:[.,]\d+)?)\s*(mm|cm|m)?\b/);
  if(triplet && required.includes('width')) {
    for(const [i,key] of ['width','depth','height'].entries()) {
      const n=mm(triplet[i+1],triplet[4]);
      if(values[key]!==undefined && values[key]!==n) throw Error('conflict');
      values[key]=n;
    }
  }
  if(required.includes('diameter')) {
    const reverse=/(\d+(?:[.,]\d+)?)\s*(mm|cm|m)\s*(?:di |de )?(?:diametro|diamètre|diameter)\b(?!\s*(?:di|de|da|:|=)?\s*\d)/gi;
    for(const match of request.matchAll(reverse)) {
      const n=mm(match[1],match[2]);
      if(values.diameter!==undefined && values.diameter!==n) throw Error('conflict');
      values.diameter=n;
    }
  }
  const single=[...request.matchAll(/(\d+(?:[.,]\d+)?)\s*(mm|cm|m)\b/g)];
  if(single.length===1 && !Object.keys(values).length) {
    if(kind==='ball') values.diameter=mm(single[0][1],single[0][2]);
    if(/\b(cubo|cube)\b/.test(request)) values.width=mm(single[0][1],single[0][2]);
  }
  if(/\b(cubo|cube)\b/.test(request) && values.width) {
    values.height??=values.width;
    values.depth??=values.width;
  }
  return {kind,values,required};
}

// Units in Wikidata quantity statements are entity IDs. Never treat an
// unqualified value, a radius or a model name as a millimetre measurement.
export function catalogPrintData(entity) {
  const data={};
  for(const [prop,axis] of [['P2048','height'],['P2049','width'],['P2386','diameter']]) {
    const rows=(entity?.claims?.[prop]||[]).filter(row=>['preferred','normal'].includes(row.rank)&&!row.qualifiers);
    const chosen=rows.some(row=>row.rank==='preferred')?rows.filter(row=>row.rank==='preferred'):rows;
    const values=chosen.map(row=>{
      const v=row.mainsnak?.datavalue?.value;
      const key=/^https?:\/\/www\.wikidata\.org\/entity\/(Q\d+)$/.exec(v?.unit)?.[1];
      const factor={Q11573:1000,Q174728:10,Q174789:1}[key];
      const n=Number(v?.amount)*factor;
      return n>0&&n<=500?+n.toFixed(3):null;
    });
    if(values[0] && values.every(v=>v===values[0])) data[axis]=values[0];
  }
  const image=entity?.claims?.P18?.find(row=>row.rank!=='deprecated')?.mainsnak?.datavalue?.value;
  if(typeof image==='string' && /^[^/\\?#]{1,180}\.(jpe?g|png|webp)$/i.test(image)) data.image=image;
  return data;
}

export function buildBriefMesh(kind,d) {
  if(!Object.hasOwn(dimensions,kind) || dimensions[kind].some(k=>!Number.isFinite(d[k])||d[k]<.1||d[k]>500))
    throw Error('measure');
  const faces=[];
  function quad(a,b,c,d) {
    if(a!==b) faces.push([a,b,c]);
    if(c!==d) faces.push([a,c,d]);
  }
  const {width:w,depth:l,height:h,diameter,wall:t,base}=d;
  if(kind==='box'||kind==='container') {
    const frame=(m,z)=>[[m,m,z],[w-m,m,z],[w-m,l-m,z],[m,l-m,z]];
    const bottom=frame(0,0),top=frame(0,h);
    const sides=(a,b)=>{
      for(let i=0;i<4;i++) {
        const j=(i+1)%4;
        quad(a[i],a[j],b[j],b[i]);
      }
    };
    quad(...bottom.slice().reverse());
    sides(bottom,top);
    if(kind==='container') {
      if(2*t>=Math.min(w,l)||base>=h) throw Error('wall');
      const lip=frame(t,h),floor=frame(t,base);
      sides(top,lip);
      sides(lip,floor);
      quad(...floor);
    } else quad(...top);
  } else {
    const r=diameter/2;
    const n=80;
    const ring=(radius,z)=>{
      if(!radius) return Array(n).fill([r,r,z]);
      return Array.from({length:n},(_,i)=>[r+radius*Math.cos(2*Math.PI*i/n),r+radius*Math.sin(2*Math.PI*i/n),z]);
    };
    let profile=[[0,0],[r,0],[r,h],[0,h]];
    if(kind==='ball') {
      profile=Array.from({length:41},(_,i)=>[i===0||i===40?0:r*Math.sin(Math.PI*i/40),r*(1-Math.cos(Math.PI*i/40))]);
    } else if(kind==='cone') profile=[[0,0],[r,0],[0,h]];
    else if(kind==='tube'||kind==='cup') {
      if(t>=r || (kind==='cup' && base>=h)) throw Error('wall');
      profile=kind==='tube'?[[r-t,0],[r,0],[r,h],[r-t,h],[r-t,0]]:
        [[0,0],[r,0],[r,h],[r-t,h],[r-t,base],[0,base]];
    }
    const rings=profile.map(([rad,z])=>ring(rad,z));
    for(let i=1;i<rings.length;i++) {
      const a=rings[i-1],b=rings[i];
      for(let j=0;j<n;j++) {
        const k=(j+1)%n;
        quad(a[j],a[k],b[k],b[j]);
      }
    }
  }
  const data=new ArrayBuffer(84+50*faces.length),view=new DataView(data);
  view.setUint32(80,faces.length,true);
  faces.forEach((face,i)=>{
    const [a,b,c]=face;
    const normal=[0,1,2].map(k=>{
      const j=(k+1)%3,l=(k+2)%3;
      return (b[j]-a[j])*(c[l]-a[l])-(b[l]-a[l])*(c[j]-a[j]);
    });
    const length=Math.hypot(...normal);
    if(!length) throw Error('measure');
    normal.map(x=>x/length).concat(...face).forEach((value,k)=>view.setFloat32(84+50*i+k*4,value,true));
  });
  return data;
}

// Public-name search is opt-in. The request never includes the prompt,
// private images, project identifiers or the user's session.
export function mountBrief(panel,{description,language,signal,onReady,onReset,onPhoto,onCad}) {
  const local=(it,fr)=>language==='fr'?fr:it;
  const ask=panel.querySelector('textarea');
  const more=panel.querySelector('[data-brief-fields]');
  const note=panel.querySelector('[data-brief-note]');
  const create=panel.querySelector('[data-brief-create]');
  const lookup=panel.querySelector('[data-public-name]');
  const notice=panel.querySelector('[data-public-notice]');
  const choices=panel.querySelector('[data-public-options]');
  const names={
    width:local('Larghezza','Largeur'),depth:local('Profondità','Profondeur'),height:local('Altezza','Hauteur'),
    diameter:local('Diametro esterno','Diamètre extérieur'),wall:local('Parete','Paroi'),base:local('Fondo','Fond')
  };
  let brief,revision=0;
  if(!ask.value) ask.value=description.slice(0,600);
  function invalidate() {
    onReset();
    create.hidden=true;
    more.replaceChildren();
    brief=null;
    note.textContent='';
  }
  ask.addEventListener('input',invalidate,{signal});
  function refresh() {
    const missing=[...more.querySelectorAll('input')].filter(el=>!el.value||!el.checkValidity());
    note.textContent=missing.length?local('Quali misure vuoi usare? ','Quelles dimensions souhaitez-vous ? ')+
      missing.map(field=>names[field.name]).join(', ')+'.':
      local('Conferma le quote in millimetri.','Confirmez les dimensions en millimètres.');
    create.disabled=missing.length>0;
  }
  function analyze() {
    invalidate();
    try {brief=parsePrintBrief(ask.value);}
    catch(error) {
      if(error.message==='unit') {
        note.textContent=local('Usa misure positive in mm o cm.','Utilisez des dimensions positives en mm ou cm.');
        return;
      }
      note.textContent=local('Trovo due quote diverse. Specifica una sola misura per asse.','Dimensions contradictoires. Indiquez une valeur par axe.');
      return;
    }
    if(!brief) {
      note.textContent=local('Per forme complesse scegli le foto. Per fori, incastri e modifiche usa il CAD con quote.','Pour les formes complexes, choisissez les photos. Pour les trous, assemblages et modifications, utilisez la CAO cotée.');
      return;
    }
    for(const key of brief.required) {
      const label=document.createElement('label');
      label.textContent=names[key]+' (mm)';
      const field=document.createElement('input');
      Object.assign(field,{type:'number',min:'.1',max:'500',step:'any',name:key,required:true});
      field.value=brief.values[key]??'';
      field.addEventListener('input',()=>{onReset();refresh();},{signal});
      label.append(field);
      more.append(label);
    }
    create.hidden=false;
    refresh();
  }
  panel.querySelector('[data-brief-read]').addEventListener('click',analyze,{signal});
  panel.querySelector('[data-brief-cad]').addEventListener('click',()=>onCad(ask.value),{signal});
  create.addEventListener('click',()=>{
    if(!brief||create.disabled) return;
    const values=Object.fromEntries([...more.querySelectorAll('input')].map(e=>[e.name,e.valueAsNumber]));
    try {
      onReady(buildBriefMesh(brief.kind,values));
      note.textContent=local('STL pronto. Controlla la scala prima di stampare.','STL prêt. Vérifiez la taille avant impression.');
    } catch(error) {
      note.textContent=error.message==='wall'?local('Riduci la parete o il fondo per mantenere la cavità.','Réduisez la paroi ou le fond pour garder la cavité.'):
        local('Controlla le quote da 0,1 a 500 mm.','Vérifiez les dimensions de 0,1 à 500 mm.');
    }
  },{signal});
  if(ask.value.trim()) analyze();

  function clearSearch() {
    revision++;
    choices.replaceChildren();
    notice.textContent='';
  }
  lookup.addEventListener('input',clearSearch,{signal});
  const get=async params=>{
    const url=new URL('https://www.wikidata.org/w/api.php');
    url.search=new URLSearchParams({format:'json',origin:'*',...params});
    const r=await fetch(url,{credentials:'omit',referrerPolicy:'no-referrer',signal:AbortSignal.any([signal,AbortSignal.timeout(12000)])});
    if(!r.ok) throw Error('lookup');
    return r.json();
  };
  panel.querySelector('[data-public-find]').addEventListener('click',async()=>{
    clearSearch();
    const version=revision;
    const name=lookup.value.trim();
    const valid=()=>!signal.aborted&&revision===version;
    if(name.length<2 || name.length>75 || /[@:\\/]/.test(name)) {
      notice.textContent=local('Inserisci solo il nome pubblico o il codice Wikidata.','Saisissez uniquement le nom public ou le code Wikidata.');
      return;
    }
    notice.textContent=local('Ricerca in corso…','Recherche en cours…');
    try {
      const lang=language==='fr'?'fr':'it';
      const hits=/^Q[1-9]\d{0,11}$/i.test(name)?[name.toUpperCase()]:
        (await get({action:'wbsearchentities',language:lang,search:name,limit:'5'})).search.map(item=>item.id);
      if(!valid()) return;
      const ids=hits.filter(id=>/^Q[1-9]\d{0,11}$/.test(id)).slice(0,5);
      if(!ids.length) throw Error('empty');
      const {entities}=await get({action:'wbgetentities',ids:ids.join('|'),props:'labels|descriptions|claims',languages:lang+'|en'});
      if(!valid()) return;
      notice.textContent=local('Verifica il riferimento. Le misure disponibili sono in mm.','Vérifiez la référence. Dimensions disponibles en mm.');
      for(const id of ids) {
        const entity=entities[id];
        if(!entity || entity.id!==id) continue;
        const {image,...dims}=catalogPrintData(entity);
        const row=document.createElement('div'),link=document.createElement('a');
        link.href='https://www.wikidata.org/wiki/'+id;
        link.rel='noopener noreferrer';
        link.target='_blank';
        link.textContent=(entity.labels?.[lang]?.value||entity.labels?.en?.value||id)+' · '+id;
        row.append(link);
        const note=document.createElement('p');
        note.textContent=(entity.descriptions?.[lang]?.value||entity.descriptions?.en?.value||'')+' · '+
          (Object.entries(dims).map(([k,v])=>names[k]+' '+v+' mm').join(', ')||
          local('Misure non documentate','Dimensions non renseignées'));
        row.append(note);
        if(image) {
          const photo=document.createElement('a');
          photo.href='https://commons.wikimedia.org/wiki/File:'+encodeURIComponent(image);
          photo.rel='noopener noreferrer';
          photo.target='_blank';
          photo.textContent=local('Vedi foto e licenza','Voir photo et licence');
          row.append(photo);
          for(const [attribute,label] of [['data-front',local('Usa come fronte','Utiliser de face')],['data-side',local('Usa come lato','Utiliser de profil')]]) {
            const use=document.createElement('button');
            use.type='button';
            use.textContent=label;
            use.onclick=async()=>{
              const field=onPhoto().querySelector('['+attribute+']');
              const occupied=()=>field.files.length||field.dataset.batchView==='true';
              if(occupied()) {
                notice.textContent=local('Vista già caricata. Mantengo la foto esistente.','Vue déjà ajoutée. Je garde la photo actuelle.');
                return;
              }
              const versionOfView=field.files;
              use.disabled=true;
              try {
                const uri='https://commons.wikimedia.org/wiki/Special:FilePath/'+encodeURIComponent(image)+'?width=960';
                const r=await fetch(uri,{credentials:'omit',referrerPolicy:'no-referrer',signal:AbortSignal.any([signal,AbortSignal.timeout(15000)])});
                if(!r.ok||!['commons.wikimedia.org','upload.wikimedia.org'].includes(new URL(r.url).hostname) ||
                  !['image/jpeg','image/png','image/webp'].includes(r.headers.get('content-type')) ||
                  Number(r.headers.get('content-length'))>8000000) throw Error('image');
                const reader=r.body.getReader();
                const parts=[];
                let bytes=0;
                for(;;) {
                  const {done,value}=await reader.read();
                  if(done) break;
                  bytes+=value.length;
                  if(!valid()||bytes>8000000) {await reader.cancel();throw Error('image');}
                  parts.push(value);
                }
                if(!valid() || field.files!==versionOfView || occupied()) return;
                const pick=new DataTransfer();
                pick.items.add(new File(parts,image,{type:r.headers.get('content-type')}));
                field.files=pick.files;
                field.dispatchEvent(new Event('change',{bubbles:true}));
                notice.textContent=id+' · '+local('Vista di riferimento importata. Verifica posa, licenza e scala.','Vue de référence importée. Vérifiez la pose, la licence et les dimensions.');
              } catch {
                if(valid()) notice.textContent=local('Immagine non accessibile. Apri la fonte e aggiungi manualmente la vista.','Image inaccessible. Ouvrez la source et ajoutez la vue manuellement.');
              } finally {use.disabled=false;}
            };
            row.append(use);
          }

        }
        if(Object.keys(dims).length) {
          const apply=document.createElement('button');
          apply.type='button';
          apply.textContent=local('Usa quote mancanti','Compléter les dimensions');
          apply.onclick=()=>{
            if(!valid()) return;
            let applied=0;
            const inText=brief&&!ask.closest('[data-brief-panel]').hidden;
            const fields=inText?[...more.querySelectorAll('input')]:[...onPhoto().querySelectorAll('[data-width],[data-height]')];
            for(const field of fields) {
              const key=inText?field.name:field.hasAttribute('data-height')?'height':'width';
              if(!field.value&&dims[key]) {
                field.value=dims[key];
                field.dispatchEvent(new Event('input',{bubbles:true}));
                applied++;
              }
            }
            notice.textContent=id+' · '+local('Quote aggiunte da confermare: ','Dimensions à confirmer : ')+applied;
          };
          row.append(apply);
        }
        choices.append(row);
      }
      if(!choices.children.length) throw Error('empty');
    } catch {
      if(valid()) notice.textContent=local('Nessuna fonte verificabile disponibile. Aggiungi una misura reale o un’altra vista.','Aucune source vérifiable disponible. Ajoutez une mesure ou une autre vue.');
    }
  },{signal});
}
