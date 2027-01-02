export function detectPhotoSilhouette({ data, width, height }, withPixels = false) {
  if (width < 8 || height < 8 || width * height > 1_000_000) return null;
  const count = width * height;
  const contrast = id => {
    const offset = id * 4;
    return Math.max(Math.abs(data[offset] - data[0]), Math.abs(data[offset + 1] - data[1]),
      Math.abs(data[offset + 2] - data[2]));
  };
  if ([width - 1, count - width, count - 1].some(id => contrast(id) > 24)) return null;
  const mask = new Uint8Array(count);
  for (let id = 0; id < count; id++) mask[id] = +(data[id * 4 + 3] >= 200 && contrast(id) > 48);
  const queue = new Int32Array(count);
  let largest;
  let runnerUp = 0;
  for (let id = 0; id < count; id++) {
    if (!mask[id]) continue;
    let left = width, top = height, right = 0, bottom = 0, size = 1;
    queue[0] = id;
    mask[id] = 0;
    const visit = neighbor => {
      if (!mask[neighbor]) return;
      mask[neighbor] = 0;
      queue[size++] = neighbor;
    };
    for (let slot = 0; slot < size; slot++) {
      const index = queue[slot];
      const x = index % width;
      const y = Math.floor(index / width);
      left = Math.min(left, x);
      right = Math.max(right, x);
      top = Math.min(top, y);
      bottom = Math.max(bottom, y);
      if (x > 0) visit(index - 1);
      if (x + 1 < width) visit(index + 1);
      if (y > 0) visit(index - width);
      if (y + 1 < height) visit(index + width);
    }
    if (!largest || size > largest.size) {
      runnerUp = largest?.size ?? 0;
      largest = { left, top, right, bottom, size };
      if (withPixels) largest.pixels = queue.slice(0, size);
    } else {
      runnerUp = Math.max(runnerUp, size);
    }
  }
  if (!largest || largest.size < count * 0.02 || runnerUp > largest.size / 4 ||
      !largest.left || !largest.top || largest.right === width - 1 ||
      largest.bottom === height - 1) return null;
  return largest;
}

export function tracePhotoProfile(image) {
  const silhouette = detectPhotoSilhouette(image, true);
  if (!silhouette) return null;
  const { width } = image;
  const stride = width + 1;
  const pixels = new Set(silhouette.pixels);
  const boundary = new Map();
  function edge(start, end) {
    if (boundary.has(start)) return false;
    boundary.set(start, end);
    return true;
  }
  for (const pixel of pixels) {
    const x = pixel % width, y = Math.floor(pixel / width);
    const corner = y * stride + x;
    if ((!pixels.has(pixel - width) && !edge(corner, corner + 1)) ||
        (!pixels.has(pixel + 1) && !edge(corner + 1, corner + stride + 1)) ||
        (!pixels.has(pixel + width) && !edge(corner + stride + 1, corner + stride)) ||
        (!pixels.has(pixel - 1) && !edge(corner + stride, corner))) return null;
  }
  const start = boundary.keys().next().value;
  let vertex = start;
  const contour = [];
  do {
    contour.push({ x: vertex % stride, y: Math.floor(vertex / stride) });
    const next = boundary.get(vertex);
    boundary.delete(vertex);
    if (next === undefined) return null;
    vertex = next;
  } while (vertex !== start);
  if (boundary.size) return null;
  const corners = contour.filter((p, i) => turn(contour.at(i - 1), p, contour[(i + 1) % contour.length]) !== 0);
  return corners.length >= 3 && corners.length <= 64 ? corners : null;
}

export function isRectangularPhotoSilhouette(outline) {
  if (!outline) return false;
  const width = outline.right - outline.left + 1;
  const height = outline.bottom - outline.top + 1;
  // A loose bounding box around flaps, an oblique view or an articulated
  // object should not supply a rectangular model's dimensions.
  return width >= 8 && height >= 8 && outline.size >= width * height * 0.85;
}

export function detectPhotoCavity(imageData, bounds) {
  const { data, width: imageWidth } = imageData;
  const { left, top, right, bottom } = bounds;
  const width = right - left + 1;
  const height = bottom - top + 1;
  const crop = new Uint8ClampedArray(width * height * 4);
  for (let y = 0; y < height; y++) {
    const start = ((top + y) * imageWidth + left) * 4;
    crop.set(data.subarray(start, start + width * 4), y * width * 4);
  }
  const cavity = detectPhotoSilhouette({ data: crop, width, height });
  if (!cavity) return null;
  const area = (cavity.right - cavity.left + 1) * (cavity.bottom - cavity.top + 1);
  const margins = [cavity.left, width - cavity.right - 1, cavity.top, height - cavity.bottom - 1];
  const wallPixels = margins.reduce((sum, value) => sum + value, 0) / margins.length;
  if (cavity.size < area * 0.9 || wallPixels < 2 ||
      margins.some(value => Math.abs(value - wallPixels) > Math.max(2, wallPixels * 0.25))) return null;
  return { wallPixels };
}

export function nextPhotoView(axes) {
  if (!axes.has('width') || !axes.has('height')) return 'Usa una foto frontale per larghezza e altezza.';
  if (!axes.has('depth')) return 'Aggiungi una foto laterale per stimare la profondità.';
  if (!axes.has('wall')) return 'Aggiungi una foto superiore per stimare le pareti.';
  return 'Controlla le stime e inserisci lo spessore del fondo misurato.';
}
export function estimatePhotoDimension(points, referenceMm) {
  if (points.length !== 4 || !Number.isFinite(referenceMm) || referenceMm <= 0 ||
      points.some(point => !Number.isFinite(point.x) || !Number.isFinite(point.y))) return null;
  const distance = (a, b) => Math.hypot(b.x - a.x, b.y - a.y);
  const reference = distance(points[0], points[1]);
  const target = distance(points[2], points[3]);
  if (reference < 1 || target < 1) return null;
  const estimate = target * referenceMm / reference;
  return estimate >= 0.1 && estimate <= 500 ? Number(estimate.toFixed(1)) : null;
}

const turn = (a, b, c) => (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);

// Estimate a varying studio backdrop from both margins of each scanline.
export function photoMask({width, height, data}) {
  if (width < 32 || height < 32 || width * height > 1000000) throw new RangeError('Foto non valida.');
  const pixels = new Uint8ClampedArray(width * height * 4);
  // Distinguish changes in colour from soft illumination and cast shadows.
  const raw = new Uint8Array(width*height);
  const contrast = new Uint8Array(width*height);
  let coloured = 0;
  for (let y = 0; y < height; y++) {
    const start = y * width * 4;
    for (let x = 0; x < width; x++) {
      const i = start + x * 4;
      if (data[i+3] < 200) continue;
      let low = 255, high = -255;
      for (let c = 0; c < 3; c++) {
        const a = data[start+c], b = data[start+c+(width-1)*4];
        const diff = data[i+c] - a - (b-a)*x/(width-1);
        low = Math.min(low,diff);
        high = Math.max(high,diff);
      }
      const change = Math.max(Math.abs(low),Math.abs(high));
      const chroma = high-low;
      if (chroma > 12) coloured++;
      contrast[i/4] = change;
      raw[i/4] = Number(chroma > 9 || change > 109);
    }
  }
  if (coloured < raw.length*0.02) {
    for (let i=0;i<raw.length;i++) raw[i] = Number(contrast[i] > 45);
  }
  // Close small gaps across highlights with separable max/min filters.
  const radius = Math.max(1,Math.round(Math.min(width,height)/140));
  function filter(source, step, dilate) {
    const result = new Uint8Array(source.length);
    for (let i=0;i<source.length;i++) {
      const pos = step === 1 ? i%width : Math.floor(i/width);
      const size = step === 1 ? width : height;
      let value = Number(!dilate);
      for (let d=Math.max(-pos,-radius);d<=Math.min(size-1-pos,radius);d++) {
        if (source[i+d*step] === Number(dilate)) { value = Number(dilate); break; }
      }
      result[i] = value;
    }
    return result;
  }
  let closed = raw;
  for (const dilate of [true,false]) closed = filter(filter(closed,1,dilate),width,dilate);
  for (let i=0;i<closed.length;i++) {
    pixels[i*4] = closed[i]*255;
    pixels[i*4+3] = 255;
  }

  const object = detectPhotoSilhouette({width,height,data:pixels}, true);
  if (!object) throw new RangeError('Oggetto non isolato. Ritaglia la foto lasciando un margine attorno al soggetto intero. Se resta confuso con lo sfondo, ripeti lo scatto su uno sfondo uniforme e contrastante, senza ombre forti.');
  const w = object.right-object.left+1, h = object.bottom-object.top+1;
  const mask = new Uint8Array(w*h);
  for (const i of object.pixels) mask[(Math.floor(i/width)-object.top)*w+i%width-object.left] = 1;
  // Fill tiny enclosed highlight gaps only. Preserve openings connected to the outside.
  const queue = new Int32Array(mask.length);
  for (let start=0; start<mask.length; start++) {
    if (mask[start]) continue;
    let size = 1, exterior = false;
    queue[0] = start;
    mask[start] = 2;
    for (let j=0; j<size; j++) {
      const i = queue[j];
      if (! (i%w) || i%w===w-1 || i<w || i>=mask.length-w) exterior = true;
      for (const n of [i-w,i+w,i-1,i+1]) {
        if (mask[n] === 0) {
          mask[n] = 2;
          queue[size++] = n;
        }
      }
    }
    if (!exterior && size < mask.length*0.005) {
      for (let j=0; j<size; j++) mask[queue[j]] = 1;
    }
  }
  for (let i=0;i<mask.length;i++) if (mask[i] === 2) mask[i] = 0;

  const luminance = new Uint8Array(mask.length);
  for (let y=0;y<h;y++) for (let x=0;x<w;x++) {
    const offset = ((y+object.top)*width+x+object.left)*4;
    luminance[y*w+x] = Math.round((data[offset]*3+data[offset+1]*6+data[offset+2])/10);
  }
  return {mask,w,h,luminance};
}

export function projectPhotoInfo(text) {
  const accession = text.match(/\b\d{1,5}\.[A-Z]{1,6}\.\d{1,7}(?:\.\d+)?\b/i)?.[0].toUpperCase();
  const match = text.match(/(?:altezza|height|hauteur|alto|alta|\bh)\s*(?:originale|reale|réelle)?\s*[:=]?\s*(\d+(?:[.,]\d+)?)\s*(mm|cm)\b/i)
    ?? (!/larghezza|profondità|width|depth|spessore|diametro|largeur|profondeur|thickness|épaisseur|diameter|diamètre|\b(?:largo|larga|profondo|profonda)\b/i.test(text) && text.match(/\d+(?:[.,]\d+)?\s*(?:mm|cm)\b/gi)?.length === 1
      ? text.match(/(\d+(?:[.,]\d+)?)\s*(mm|cm)\b/i) : null);
  const height = match && Number(match[1].replace(',','.')) * (match[2].toLowerCase() === 'cm' ? 10 : 1);
  return { accession, height };
}

// Only extract a short public work title following an explicit museum attribution.
export function museumTitle(text) {
  const match = text.match(/\bGetty Museum\s*[,:\u2014-]\s*["«“]?([\p{L}][\p{L} '’-]{2,64})(?=["»”,.;\n]|$)/iu);
  const title = match?.[1].trim();
  if (!title || title.split(/\s+/).length > 8) return '';
  return title.replace(/\s+(?:o|ou)\s+/gi, ' or ');
}

export function resolveCatalogTitle(pages, title) {
  const key = title.toLowerCase();
  const ids = new Set();
  for (const page of Object.values(pages)) {
    const name = page.title.toLowerCase();
    if (!name.includes(key + ',') || !name.includes(' - getty museum (')) continue;
    const id = projectPhotoInfo(page.title).accession;
    if (id) ids.add(id);
  }
  if (ids.size !== 1) throw new RangeError(ids.size
    ? 'Più opere corrispondenti. Serve il codice di inventario.'
    : 'Nessuna corrispondenza univoca nel catalogo consultato. Il titolo da solo non identifica le altre viste. Indica il codice di inventario oppure carica le viste mancanti dello stesso esemplare.');
  return [...ids][0];
}


export function catalogViews(pages, accession) {
  const results = {};
  const heights = new Set();
  for (const page of Object.values(pages)) {
    const title = page.title.toLowerCase();
    if (!title.includes('(' + accession.toLowerCase() + ')')) continue;
    const info = page.imageinfo?.[0];
    if (!info || !/^https:\/\/(thumb|upload)\.wikimedia\.org\/wikipedia\/commons\//.test(info.thumburl)) continue;
    const desc = info.metadata?.find(m => m.name === 'ImageDescription')?.value ?? '';
    const measure = desc.split(';').find(v => /^\s*\d+(?:[.,]\d+)?\s*(?:cm|mm)\b/i.test(v));
    const height = measure && projectPhotoInfo(measure).height;
    if (height) heights.add(height);
    const key = title.includes(', front -') ? 'front' : title.includes(', right side -') ? 'side'
      : title.includes(', left side -') ? 'left' : title.includes(', back -') ? 'back' : undefined;
    if (key) results[key] = info.thumburl;
  }
  return {...results, height: heights.size === 1 ? [...heights][0] : null};
}

// Local files never leave the browser. Named views take precedence over capture order.
export function classifyPhotoSet(files, previous = {}) {
  if (files.length > 5) throw new RangeError('Seleziona al massimo cinque viste della stessa posa.');
  const result = {...previous}, unnamed = [];
  const labels = {
    back: /^(back|rear|retro|dietro|posteriore|dos)$/,
    left: /^(sinistra|sinistro|left|gauche)$/,
    right: /^(destra|destro|right|droite)$/,
    top: /^(top|sopra|alto|superiore|dessus)$/,
    front: /^(front|fronte|frontale|davanti|face)$/,
    side: /^(side|lato|laterale|profilo|profil|cote)$/,
  };
  for (const file of files) {
    const words = file.name.toLowerCase().normalize('NFD').replace(/\p{M}/gu,'').split(/[^a-z]+/);
    const key = Object.keys(labels).find(k => words.some(word => labels[k].test(word)));
    if (!key) { unnamed.push(file); continue; }
    if (result[key]) throw new RangeError('Più foto per la stessa vista. Scegline una per angolazione.');
    result[key] = file;
  }
  for (const key of ['front','side','back','right','top']) {
    if (!unnamed.length) break;
    if (result[key] || (key === 'side' && result.left)) continue;
    result[key] = unnamed.shift();
  }
  if (Object.keys(result).length > 5) throw new RangeError('Seleziona al massimo cinque viste della stessa posa.');
  if (unnamed.length) throw new RangeError('Specifica le angolazioni nei nomi dei file.');
  return result;
}

export function localPhotoScale(profiles, measures) {
  const ratio = profile => {
    if (profile.mask) return profile.w/profile.h;
    const span = key => Math.max(...profile.map(p => p[key])) - Math.min(...profile.map(p => p[key]));
    return span('x')/span('y');
  };
  const [width,depth,knownHeight] = measures;
  const x = profiles.front ? ratio(profiles.front) : ratio(profiles.side)*ratio(profiles.top);
  const y = profiles.side ? ratio(profiles.side) : x/ratio(profiles.top);
  const height = knownHeight ?? (width != null ? width/x : depth != null ? depth/y : 100/Math.max(1,x,y));
  return {dimensions:[width ?? x*height,depth ?? y*height,height],
    nominal: measures.every(v => v == null)};
}

export function photoDimensions(text) {
  const mm = (value,unit) => Number(value.replace(',','.')) * (unit.toLowerCase() === 'cm' ? 10 : 1);
  const triple = text.match(/\b(\d+(?:[.,]\d+)?)\s*[x×]\s*(\d+(?:[.,]\d+)?)\s*[x×]\s*(\d+(?:[.,]\d+)?)\s*(mm|cm)\b/i);
  if (triple) return triple.slice(1,4).map(n => mm(n,triple[4]));
  const axis = pattern => {
    const m = text.match(pattern);
    return m ? mm(m[1],m[2]) : null;
  };
  return [axis(/\b(?:larghezza|largo|larga|width|largeur|diametro|diameter|diamètre)\s*[:=]?\s*(\d+(?:[.,]\d+)?)\s*(mm|cm)\b/i),
    axis(/\b(?:profondità|profondo|profonda|depth|profondeur)\s*[:=]?\s*(\d+(?:[.,]\d+)?)\s*(mm|cm)\b/i),
    projectPhotoInfo(text).height];
}

// Recover an axisymmetric exterior from one view only when the brief explicitly allows it.
export function revolutionProfile(front) {
  const {w,h,mask} = front;
  if (!mask) throw new RangeError('Carica la foto frontale per la simmetria di rotazione.');
  const centered = new Uint8Array(mask.length);
  for (let y=0;y<h;y++) {
    const row = mask.subarray(y*w,(y+1)*w);
    const start = row.indexOf(1), end = row.lastIndexOf(1);
    if (start < 0) throw new RangeError('Profilo interrotto. Verifica la vista frontale.');
    const length = end-start+1;
    const offset = y*w+Math.floor((w-length)/2);
    centered.fill(1,offset,offset+length);
  }
  return {mask:centered,w,h};
}


// Average on an integer grid. Canvas scaling depends on the GPU and browser.
export function samplePhotoPixels({data,width,height},mirror=false) {
  const ratio=Math.min(1,640/Math.max(width,height));
  const w=Math.max(1,Math.round(width*ratio));
  const h=Math.max(1,Math.round(height*ratio));
  const pixels=new Uint8ClampedArray(w*h*4);
  for(let y=0;y<h;y++) {
    const top=Math.floor(y*height/h), bottom=Math.floor((y+1)*height/h);
    for(let x=0;x<w;x++) {
      const left=Math.floor(x*width/w), right=Math.floor((x+1)*width/w);
      const offset=4*(y*w+(mirror ? w-1-x : x));
      let r=0,g=0,b=0,a=0;
      for(let j=top;j<bottom;j++) {
        for(let i=4*(j*width+left);i<4*(j*width+right);i+=4) {
          const alpha=data[i+3];
          r+=data[i]*alpha;
          g+=data[i+1]*alpha;
          b+=data[i+2]*alpha;
          a+=alpha;
        }
      }
      if(a) {
        pixels[offset]=Math.round(r/a);
        pixels[offset+1]=Math.round(g/a);
        pixels[offset+2]=Math.round(b/a);
        pixels[offset+3]=Math.round(a/((right-left)*(bottom-top)));
      }
    }
  }
  return {data:pixels,width:w,height:h};
}

async function readPhotoMask(blob, mirror = false) {
  if (blob.size > 8388608 || !/^image\/(jpeg|png|webp)$/.test(blob.type)) throw new RangeError('Foto non valida.');
  const bitmap = await createImageBitmap(blob);
  try {
    if (bitmap.width*bitmap.height > 24000000) throw new RangeError('Foto troppo grande.');
    const canvas = document.createElement('canvas');
    canvas.width=bitmap.width;
    canvas.height=bitmap.height;
    const ctx = canvas.getContext('2d',{willReadFrequently:true,colorSpace:'srgb'});
    ctx.drawImage(bitmap,0,0);
    return photoMask(samplePhotoPixels(ctx.getImageData(0,0,bitmap.width,bitmap.height),mirror));
  } finally { bitmap.close(); }
}



// Compare normalized, mirrored silhouettes with a small tolerance for perspective.
export function combinePhotoMasks(primary, opposite) {
  const {w,h,mask} = primary;
  if (!opposite || Math.abs((opposite.w/opposite.h)/(w/h)-1) > 0.18) return primary;
  const merged = mask.slice();
  const dx = Math.max(1,Math.round(opposite.w*0.02));
  const dy = Math.max(1,Math.round(opposite.h*0.01));
  let removed = 0, occupied = 0;
  for (let i=0;i<mask.length;i++) {
    if (!mask[i]) continue;
    occupied++;
    const x = Math.floor((i%w+0.5)*opposite.w/w);
    const y = Math.floor((Math.floor(i/w)+0.5)*opposite.h/h);
    let supported = false;
    for (let v=Math.max(0,y-dy);v<=Math.min(opposite.h-1,y+dy) && !supported;v++) {
      for (let u=Math.max(0,x-dx);u<=Math.min(opposite.w-1,x+dx);u++) {
        if (opposite.mask[v*opposite.w+u]) { supported = true; break; }
      }
    }
    if (!supported) { merged[i] = 0; removed++; }
  }
  if (removed > occupied*0.15) return primary;
  return {...primary,mask:merged,opposite};
}

// For figurines only, round each pair of silhouette intervals instead of leaving square corners.
function ellipticalSections(mask, width) {
  const weights = new Float32Array(mask.length);
  for (let i=0;i<mask.length;) {
    if (!mask[i]) { i++; continue; }
    const start = i;
    do { i++; } while (i%width && mask[i]);
    for (let j=start;j<i;j++) weights[j] = ((2*j+1-start-i)/(i-start))**2;
  }
  return weights;
}


// Estimate a shallow relief from local contrast. Subtract the broad lighting
// gradient and ignore background pixels so silhouette edges do not become ridges.
function tonalRelief(profile) {
  if (!profile?.luminance) return () => 0;
  const {w,h,mask,luminance} = profile;
  const stride = w+1;
  const sum = new Float64Array(stride*(h+1)), count = new Uint32Array(sum.length);
  for (let y=0;y<h;y++) for (let x=0;x<w;x++) {
    const i = y*w+x, j = (y+1)*stride+x+1;
    sum[j] = sum[j-1]+sum[j-stride]-sum[j-stride-1]+mask[i]*luminance[i];
    count[j] = count[j-1]+count[j-stride]-count[j-stride-1]+mask[i];
  }
  const broad = Math.max(3,Math.round(h/53)), fine = Math.max(1,Math.round(h/280));
  function average(x,y,r) {
    const a = Math.max(0,x-r), b = Math.min(w,x+r+1);
    const c = Math.max(0,y-r)*stride, d = Math.min(h,y+r+1)*stride;
    const n = count[b+d]-count[a+d]-count[b+c]+count[a+c];
    return n ? (sum[b+d]-sum[a+d]-sum[b+c]+sum[a+c])/n : 0;
  }
  const field = new Float32Array(w*h);
  for (let y=0;y<h;y++) for (let x=0;x<w;x++) {
    if (mask[y*w+x]) field[y*w+x] = Math.tanh((average(x,y,fine)-average(x,y,broad))/38);
  }
  return (u,v) => {
    const x = Math.max(0,Math.min(w-1.001,u*w-0.5)), y = Math.max(0,Math.min(h-1.001,v*h-0.5));
    const i = Math.floor(y)*w+Math.floor(x), a = x%1, b = y%1;
    return (field[i]*(1-a)+field[i+1]*a)*(1-b)+(field[i+w]*(1-a)+field[i+w+1]*a)*b;
  };
}


// A narrow forward projection can span the whole torso in a visual hull.
// Estimate the body envelope from adjacent sections. Constrain only short
// protrusions, leaving the blended connection and full side outline intact.
function projectionLimits(front, side, nx, ny, rows) {
  const edges = (mask,n) => Array.from({length:rows},(_,r) => {
    const line=mask.subarray(r*n,(r+1)*n);
    return [line.indexOf(1),line.lastIndexOf(1)];
  });
  const a=edges(front,nx), b=edges(side,ny);
  const reach = Math.max(3,Math.round(rows*0.075));
  const result = Array(rows).fill(null);
  for (let r=reach;r<rows-reach;r++) {
    const [left,right]=a[r], [near,far]=b[r];
    if (left<0 || near<0 || right-left<0.25*nx) continue;
    const window = b.slice(r-reach,r+reach+1).map(pair=>pair[0]).filter(v=>v>=0).sort((u,v)=>u-v);
    const core = window[Math.floor(window.length*0.7)];
    if (core-near < ny*0.14 || far-core < ny*0.16) continue;
    // The greater lateral extension over neighbouring sections indicates
    // which side is likely to contain the protrusion.
    const above=a[r-reach], below=a[r+reach];
    const leftExtra = (above[0]+below[0])/2-left;
    const rightExtra = right-(above[1]+below[1])/2;
    if (Math.max(leftExtra,rightExtra)<0.01*nx && !result[r-1]) continue;
    const sign = leftExtra>rightExtra ? -1 : 1;
    const span=right-left;
    const center=result[r-1]?.center ?? ((left+right)/2+sign*span*0.26);
    result[r]={core,near,center,span};
  }
  return result;
}


// Two disjoint silhouettes in a row can create four phantom intersections.
// In figure mode estimate a stable trunk axis from the middle of the object.
// Only pair a narrow outlying span with an extended side contour. The split
// fades at the joint. Never impose this prior on mechanical parts.
function figureDepthBands(front, side, nx, ny, rows) {
  function ranges(mask, width, row) {
    const line = mask.subarray(row*width,(row+1)*width);
    const runs = [];
    for (let i=0; i<width;) {
      if (!line[i]) { i++; continue; }
      const start = i;
      while (i<width && line[i]) i++;
      const last = runs.at(-1);
      if (last && start-last.end <= width*0.045) last.end = i;
      else runs.push({start,end:i});
    }
    return runs.map(({start,end})=>({start,end,width:end-start,center:(start+end)/2}));
  }
  const spans = Array.from({length:rows},(_,r)=>ranges(side,ny,r));
  const cores = spans.slice(Math.floor(rows*0.25),Math.ceil(rows*0.65))
    .filter(line=>line.length).map(line=>line.reduce((a,b)=>a.width>b.width?a:b));
  if (!cores.length) return [];
  const median = key => cores.map(s=>s[key]).sort((a,b)=>a-b)[Math.floor(cores.length/2)];
  const center = median('center'), width = median('width');
  const bands = [];
  const sections = Array.from({length:rows},(_,r)=>ranges(front,nx,r));
  for (let r=0;r<rows;r++) {
    const line = sections[r];
    const depth = spans[r];
    if (line.length!==2 || !depth.length || depth.length>2) continue;
    const [main,tip] = line.sort((a,b)=>b.width-a.width);
    if (tip.width>0.72*main.width || Math.abs(main.center-tip.center)<0.32*nx) continue;
    const near=depth[0].start, far=depth.at(-1).end;
    const direction=far-center>center-near?1:-1;
    const reach=direction>0?far-center:center-near;
    if (reach<0.56*width || center<=near || center>=far) continue;
    const cut=center+direction*Math.max(width*0.36,reach*0.57);
    bands[r]={cut,direction,split:(main.center+tip.center)/2,tipRight:tip.center>main.center};
  }
  // Reject isolated detections. Interpolate through small gaps rather than
  // switching back to a full cross product for a single noisy scanline.
  const gap = Math.max(2,Math.round(rows*0.045));
  let last = -1;
  for (let r=0;r<rows;r++) {
    const here=bands[r];
    if (!here) continue;
    const prev=bands[last];
    if (prev && r-last<=gap && prev.direction===here.direction && prev.tipRight===here.tipRight) {
      for (let j=last+1;j<r;j++) {
        const t=(j-last)/(r-last);
        bands[j]={...prev,cut:prev.cut*(1-t)+here.cut*t,split:prev.split*(1-t)+here.split*t};
      }
    }
    last=r;
  }
  for (let i=0;i<rows;) {
    if (!bands[i]) { i++; continue; }
    const start=i;
    while (i<rows && bands[i]?.direction===bands[start].direction &&
      bands[i].tipRight===bands[start].tipRight) i++;
    if (i-start<gap) { bands.fill(null,start,i); continue; }
    // Use one depth boundary per track. A single truncation or a cast
    // shadow must not flip the association halfway down a thin limb.
    const cuts = bands.slice(start,i).map(b=>b.cut).sort((a,b)=>a-b);
    const cut = cuts[Math.floor(cuts.length/2)];
    for (let j=start;j<i;j++) {
      const row = spans[j];
      if (!row.length) { bands[j]=null; continue; }
      const weight = Math.min(1,(i-j)/gap);
      const far = bands[j].direction===1 ? row.at(-1).end : row[0].start;
      const near = bands[j].direction===1 ? row[0].start : row.at(-1).end;
      bands[j].mainEnd = far + (cut-far)*weight;
      bands[j].tipStart = near + (cut-near)*weight;
    }
  }
  return bands;
}

export function reconstructPhotoVolume(profiles, dimensions) {
  if (!profiles.front || !profiles.side) {
    if (!profiles.top || !(profiles.front || profiles.side)) throw new RangeError('Servono due viste ortogonali: frontale, laterale o superiore.');
    // A missing projection imposes no constraint. The other two carve the volume.
    const all = {mask:Uint8Array.of(1),w:1,h:1};
    profiles = {...profiles,front:profiles.front ?? all,side:profiles.side ?? all,rounded:false,figure:false};
  }
  if (dimensions.length !== 3 || dimensions.some(value => !Number.isFinite(value) || value < 0.1 || value > 500)) {
    throw new RangeError('Inserisci larghezza, profondità e altezza reali in mm.');
  }
  // Sample an isotropic grid with an empty border on all sides.
  const resolution = profiles.coarse ? 64 : profiles.detail ?
    Math.min(156,Math.max(96,profiles.front.h ?? 96,profiles.side.h ?? 96)) : 96;
  const size = dimensions.map(d => Math.max(8, Math.round(resolution * d / Math.max(...dimensions))));
  const [nx, ny, rows] = size;
  const baseRows = profiles.plinth ? 2 : 0;
  const nz = rows + baseRows;
  const stride = nx + 2, plane = stride * (ny + 2);
  const grid = new Uint8Array(plane * (nz + 2));
  function mask(points, cols, rows) {
    if (points.mask instanceof Uint8Array) {
      const {mask,w,h} = points;
      return Uint8Array.from({ length: cols * rows }, (_,i) => {
        const x = Math.floor((i%cols+0.5)*w/cols), y = Math.floor((Math.floor(i/cols)+0.5)*h/rows);
        const r = Math.max(1,Math.floor(w/cols/2)), t = Math.max(1,Math.floor(h/rows/2));
        let hits = 0, count = 0;
        for (let v=Math.max(0,y-t);v<=Math.min(h-1,y+t);v++) {
          for (let u=Math.max(0,x-r);u<=Math.min(w-1,x+r);u++) {
            hits += mask[v*w+u];
            count++;
          }
        }
        return Number(hits >= count*0.35);
      });
    }
    extrudePhotoProfile(points, 10, 1);
    const xs = points.map(p => p.x), ys = points.map(p => p.y);
    const left = Math.min(...xs), top = Math.min(...ys);
    const width = Math.max(...xs) - left, height = Math.max(...ys) - top;
    return Uint8Array.from({ length: cols * rows }, (_, i) => {
      const x = left + (i % cols + 0.5) * width / cols;
      const y = top + (Math.floor(i / cols) + 0.5) * height / rows;
      let inside = false;
      for (let j = 0; j < points.length; j++) {
        const a = points[j], b = points.at(j - 1);
        if ((a.y > y) !== (b.y > y) && x < a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)) inside = !inside;
      }
      return Number(inside);
    });
  }
  const front = mask(profiles.front, nx, rows), side = mask(profiles.side, ny, rows);
  const top = profiles.top && mask(profiles.top, nx, ny);
  const fx = profiles.rounded && ellipticalSections(front,nx);
  const sy = profiles.rounded && ellipticalSections(side,ny);
  const bands = profiles.figure && !top && figureDepthBands(front,side,nx,ny,rows);
  const limits = profiles.figure && !top && projectionLimits(front,side,nx,ny,rows);
  for (let z = baseRows; z < nz; z++) {
    const row = nz - z - 1;
    for (let y = 0; y < ny; y++) {
      if (!side[row * ny + y]) continue;
      for (let x = 0; x < nx; x++) {
        const band = bands && bands[row];
        if (band) {
          const tip = (x+0.5 > band.split) === band.tipRight;
          const depth = (y+0.5-(tip ? band.tipStart : band.mainEnd))*band.direction;
          if (tip ? depth < -1 : depth > 1) continue;
        }
        const limit = limits && limits[row];
        if (limit && y<limit.core) {
          const t = (limit.core-y)/(limit.core-limit.near);
          if (Math.abs(x-limit.center) > limit.span*(0.14+0.65*(1-t)**3)) continue;
        }
        if (front[row * nx + x] && (!top || top[y * nx + x]) &&
            (!fx || fx[row*nx+x]+sy[row*ny+y] <= 1)) {
          grid[(z + 1) * plane + (y + 1) * stride + x + 1] = 1;
        }
      }
    }
  }

  // Sampling small background specks may create detached islands. Never discard substantial parts.
  if (profiles.front.mask || profiles.side.mask) {
    const queue = new Int32Array(grid.length);
    let largest = [], total = 0;
    for (let i=0;i<grid.length;i++) {
      if (grid[i] !== 1) continue;
      let count = 1;
      queue[0] = i;
      grid[i] = 2;
      for (let j=0;j<count;j++) {
        for (const delta of [1,-1,stride,-stride,plane,-plane]) {
          const n = queue[j]+delta;
          if (grid[n] === 1) {
            queue[count++] = n;
            grid[n] = 2;
          }
        }
      }
      total += count;
      if (count > largest.length) largest = queue.slice(0,count);
    }
    if (largest.length < total*0.99) throw new RangeError('Parti separate. Controlla la posa e i contorni.');
    grid.fill(0);
    for (const i of largest) grid[i] = 1;
  }

  // Unite the base with the occupied cells before triangulation. Extend only
  // existing bottom contacts, never a separate shell intersecting the model.
  if (baseRows) {
    const bottom = new Set();
    let first = 1;
    while (first <= nz && !grid.subarray(first*plane,(first+1)*plane).includes(1)) first++;
    if (first > nz) throw new RangeError('Sagome senza appoggio.');
    for (let i=0;i<plane;i++) if (grid[first*plane+i]) bottom.add(i);
    const cells = [...bottom];
    const centerX = cells.reduce((s,i) => s+i%stride,0)/cells.length;
    const centerY = cells.reduce((s,i) => s+Math.floor(i/stride),0)/cells.length;
    const cx = 0.6*(nx+1)/2+0.4*centerX, cy = 0.6*(ny+1)/2+0.4*centerY;
    const dist = (x,y) => Math.hypot((x-cx)/nx,(y-cy)/ny);
    const radius = Math.max(0.39,...cells.map(i => dist(i%stride,Math.floor(i/stride))+0.04));
    for (let z=1;z<first;z++) for (let y=1;y<=ny;y++) for (let x=1;x<=nx;x++) {
      if (dist(x,y)<=radius) grid[z*plane+y*stride+x] = 1;
    }
  }


  // Consistent tetrahedra across shared cube faces avoid ambiguous diagonal contacts.
  const vertices = [], faces = [], neighbors = [], cuts = new Map();
  const xyz = i => [i % stride, Math.floor(i / stride) % (ny + 2), Math.floor(i / plane)];
  function midpoint(a, b) {
    const key = Math.min(a, b) * grid.length + Math.max(a, b);
    if (!cuts.has(key)) {
      cuts.set(key, vertices.length);
      const q = xyz(b);
      vertices.push(xyz(a).map((v, k) => (v + q[k]) / 2));
      neighbors.push(new Set());
    }
    return cuts.get(key);
  }
  const sub = (a, b) => a.map((v, k) => v - b[k]);
  const cross = (a, b) => [0, 1, 2].map(k => a[(k+1)%3]*b[(k+2)%3] - a[(k+2)%3]*b[(k+1)%3]);
  function triangle(a, b, c, outward) {
    const n = cross(sub(vertices[b], vertices[a]), sub(vertices[c], vertices[a]));
    faces.push(n.reduce((s, v, k) => s + v * outward[k], 0) > 0 ? [a,b,c] : [a,c,b]);
    neighbors[a].add(b).add(c);
    neighbors[b].add(a).add(c);
    neighbors[c].add(a).add(b);
    if (faces.length > 300000) throw new RangeError('Sagome troppo complesse.');
  }
  const end = plane + stride + 1;
  const ring = [1, 1 + stride, stride, stride + plane, plane, plane + 1];
  for (let z = 0; z <= nz; z++) for (let y = 0; y <= ny; y++) for (let x = 0; x <= nx; x++) {
    const i = z * plane + y * stride + x;
    if (grid[i] === grid[i + end] && ring.every(d => grid[i + d] === grid[i])) continue;
    for (let j = 0; j < 6; j++) {
      const ids = [i, i + ring[j], i + ring[(j+1)%6], i + end];
      const inside = ids.filter(v => grid[v]), outside = ids.filter(v => !grid[v]);
      if (!inside.length || !outside.length) continue;
      const outward = sub(xyz(outside[0]), xyz(inside[0]));
      const [a,b,c,d] = inside.flatMap(u => outside.map(v => midpoint(u,v)));
      triangle(a,b,c,outward);
      if (d !== undefined) triangle(b,c,d,outward);
    }
  }
  if (!faces.length) throw new RangeError('Le sagome non hanno un volume comune.');
  const reached = new Set([0]);
  for (const id of reached) for (const v of neighbors[id]) reached.add(v);
  if (reached.size !== vertices.length) throw new RangeError('Parti separate. Controlla la posa e i contorni.');
  // Smooth the staircase, then restore measured extents independently.
  let points = vertices;
  for (let pass = 0; pass < (profiles.rounded ? 12 : 4); pass++) {
    points = points.map((p,i) => {
      if (baseRows && p[2] === 0.5) return p;
      const avg = [0,0,0];
      for (const id of neighbors[i]) for (let k=0;k<3;k++) avg[k] += points[id][k];
      return p.map((v,k) => (v + avg[k] / neighbors[i].size) / 2);
    });
  }
  if (profiles.relief && profiles.front?.luminance) {
    const frontTone = tonalRelief(profiles.front), backTone = tonalRelief(profiles.front.opposite);
    // Displace along the viewing direction only, well below a voxel. Leave
    // the flat base untouched. The result is a tonal estimate, not depth data.
    for (const p of points) {
      if (p[2] <= baseRows+1) continue;
      const u = (p[0]-0.5)/nx, v = 1-(p[2]-baseRows-0.5)/rows;
      const t = (p[1]-0.5)/ny;
      p[1] += 0.42*(backTone(u,v)*t-frontTone(u,v)*(1-t));
    }
  }
  const low = [Infinity,Infinity,Infinity], high = [-Infinity,-Infinity,-Infinity];
  for (const p of points) p.forEach((v,k) => {
    low[k] = Math.min(low[k],v);
    high[k] = Math.max(high[k],v);
  });
  points = points.map(p => p.map((v,k) => Math.fround((v-low[k])*dimensions[k]/(high[k]-low[k]))));
  const result = new ArrayBuffer(84 + faces.length * 50);
  const data = new DataView(result);
  data.setUint32(80, faces.length, true);
  let offset = 84;
  for (const face of faces) {
    const [a,b,c] = face.map(i => points[i]);
    const n = cross(sub(b,a),sub(c,a)), length = Math.hypot(...n);
    if (!length) throw new RangeError('Triangolo degenere. Verifica le sagome.');
    for (const value of [...n.map(v => v/length), ...a,...b,...c]) {
      data.setFloat32(offset,value,true);
      offset += 4;
    }
    offset += 2;
  }
  return result;
}


export function extrudePhotoProfile(points, widthMm, thicknessMm) {
  if (points.length < 3 || points.length > 64 || points.some(p =>
    !Number.isFinite(p.x) || !Number.isFinite(p.y)) ||
    ![widthMm, thicknessMm].every(value => value >= 0.1 && value <= 500)) {
    throw new RangeError('Servono da 3 a 64 punti, larghezza e spessore da 0,1 a 500 mm.');
  }
  const minX = Math.min(...points.map(p => p.x));
  const maxY = Math.max(...points.map(p => p.y));
  const span = Math.max(...points.map(p => p.x)) - minX;
  const scale = widthMm / span;
  const ring = points.map(p => ({ x: (p.x - minX) * scale, y: (maxY - p.y) * scale }));
  const height = Math.max(...ring.map(p => p.y));
  if (!Number.isFinite(scale) || height < 0.1 || height > 500) {
    throw new RangeError('La sagoma deve avere dimensioni comprese tra 0,1 e 500 mm.');
  }
  const next = i => (i + 1) % ring.length;
  const epsilon = 1e-8;
  function onSegment(a, b, p) {
    return Math.abs(turn(a, b, p)) <= epsilon &&
      p.x >= Math.min(a.x, b.x) && p.x <= Math.max(a.x, b.x) &&
      p.y >= Math.min(a.y, b.y) && p.y <= Math.max(a.y, b.y);
  }
  for (const [i, a] of ring.entries()) {
    const b = ring[next(i)];
    if (Math.abs(turn(a, b, ring[next(next(i))])) <= epsilon) {
      throw new RangeError('Rimuovi i punti duplicati o allineati sullo stesso lato.');
    }
    for (let j = i + 2; j < ring.length; j++) {
      if (next(j) === i) continue;
      const c = ring[j], d = ring[next(j)];
      if ((turn(a, b, c) * turn(a, b, d) < 0 && turn(c, d, a) * turn(c, d, b) < 0) ||
          onSegment(a, b, c) || onSegment(a, b, d) || onSegment(c, d, a) || onSegment(c, d, b)) {
        throw new RangeError('Il contorno si incrocia. Segna i punti seguendo il bordo in ordine.');
      }
    }
  }
  const area = ring.reduce((sum, p, i) => sum + p.x * ring[next(i)].y - p.y * ring[next(i)].x, 0);
  if (area < 0) ring.reverse();
  const remaining = [...ring];
  const faces = [];
  const vertex = (p, z) => [p.x, p.y, z];
  function triangle(u, v, w) {
    const d = v.map((value, axis) => value - u[axis]);
    const e = w.map((value, axis) => value - u[axis]);
    const normal = [d[1] * e[2] - d[2] * e[1], d[2] * e[0] - d[0] * e[2], d[0] * e[1] - d[1] * e[0]];
    const magnitude = Math.hypot(...normal);
    const vertices = [u, v, w].map(point => `  vertex ${point.join(' ')}`).join('\n');
    faces.push(`facet normal ${normal.map(value => value / magnitude).join(' ')}\n outer loop\n${vertices}\n endloop\nendfacet`);
  }
  while (remaining.length >= 3) {
    const ear = remaining.findIndex((b, i) => {
      const a = remaining.at(i - 1), c = remaining[(i + 1) % remaining.length];
      return turn(a, b, c) > epsilon && !remaining.some(p => p !== a && p !== b && p !== c &&
        turn(a, b, p) >= -epsilon && turn(b, c, p) >= -epsilon && turn(c, a, p) >= -epsilon);
    });
    if (ear < 0) throw new RangeError('Impossibile chiudere la sagoma. Controlla i punti.');
    const a = remaining.at(ear - 1), b = remaining[ear], c = remaining[(ear + 1) % remaining.length];
    triangle(vertex(a, thicknessMm), vertex(b, thicknessMm), vertex(c, thicknessMm));
    triangle(vertex(c, 0), vertex(b, 0), vertex(a, 0));
    remaining.splice(ear, 1);
  }
  for (const [i, a] of ring.entries()) {
    const b = ring[next(i)];
    triangle(vertex(a, 0), vertex(b, 0), vertex(b, thicknessMm));
    triangle(vertex(a, 0), vertex(b, thicknessMm), vertex(a, thicknessMm));
  }
  return `solid sagoma\n${faces.join('\n')}\nendsolid sagoma\n`;
}

export function mountStudioPhotoMeasurement(panel, onApply, signal, onPhotoLoaded, onProfile, t = text => text, description = '', currentVersion = () => 0, onDraftChange = () => {}) {
  const input = panel.querySelector('[data-photo-file]');
  const canvas = panel.querySelector('canvas');
  const status = panel.querySelector('[data-photo-status]');
  const reference = panel.querySelector('[data-photo-reference]');
  const axis = panel.querySelector('[data-photo-axis]');
  const apply = panel.querySelector('[data-photo-apply]');
  const reset = panel.querySelector('[data-photo-reset]');
  const profileMode = panel.querySelector('[data-photo-profile-mode]');
  const profile = panel.querySelector('[data-photo-profile]');
  const volume = panel.querySelector('[data-photo-volume]');
  const savedViews = {};
  const automatic = panel.querySelector('[data-auto-photo]');
  const code = automatic.querySelector('[data-accession]');
  const heightField = automatic.querySelector('[data-height]');
  const run = automatic.querySelector('[data-auto-analyze]');
  const generate = automatic.querySelector('[data-auto-generate]');
  const message = automatic.querySelector('output');
  const titleField = automatic.querySelector('[data-museum-title]');
  const batch = automatic.querySelector('[data-batch]');
  const additions = automatic.querySelector('[data-add-views]');
  const count = automatic.querySelector('[data-view-count]');
  let localViews = {};
  const fields = [automatic.querySelector('[data-width]'),automatic.querySelector('[data-depth]'),heightField];
  const rotation = automatic.querySelector('[data-rotation]');
  const relief = automatic.querySelector('[data-relief]');
  const setMeasures = text => {
    relief.checked = /statuett|scultur|sculptur|figurine/i.test(text);
    const values = photoDimensions(text);
    fields.forEach((f,i) => { f.value = values[i] ?? ''; });
    rotation.checked = /simmetria (?:di rotazione|assiale)|assialsimmetric|solido di rotazione|axisymmetric/i.test(text);
  };
  const initial = projectPhotoInfo(description);
  titleField.value = museumTitle(description);
  code.value = initial.accession ?? '';
  setMeasures(description);
  let rerun = false;
  let prepared = null;
  let preparationVersion = 0;
  let catalogMeasurement = null;
  function invalidate(changed = true) {
    if (changed) onDraftChange();
    preparationVersion++;
    prepared = null;
    generate.disabled = true;
  }
  for (const field of fields) field.addEventListener('input', () => {
    if (field === heightField) catalogMeasurement = null;
    invalidate();
    if (run.disabled) rerun = true;
  },{signal});
  for (const field of fields) field.addEventListener('change', () => {
    if (Object.keys(localViews).length || automatic.querySelector('[data-front]').files.length ||
        automatic.querySelector('[data-side]').files.length) autoRun();
    else {
      invalidate();
      message.textContent = t('Misure modificate. Ripeti l’analisi.');
    }
  },{signal});
  function autoRun() {
    if (signal.aborted) return;
    invalidate();
    if (run.disabled) rerun = true;
    else void prepare(false);
  }
  for (const field of [code,titleField]) field.addEventListener('input', () => {
    // A height taken from a different catalog object is not a user measure.
    if (catalogMeasurement?.value === heightField.valueAsNumber) heightField.value = '';
    catalogMeasurement = null;
    invalidate();
    if (run.disabled) rerun = true;
    message.textContent = t('Dati pubblici modificati. Ripeti l’analisi.');
  },{signal});
  const showCount = () => {
    for(const view of ['front','side']) {
      const field=automatic.querySelector('[data-'+view+']');
      if(field?.dataset) field.dataset.batchView=String(!!localViews[view]);
    }
    count.textContent = t('Foto locali selezionate: ') + Object.keys(localViews).length;
  };
  automatic.querySelector('[data-clear-views]').addEventListener('click', () => {
    for (const field of automatic.querySelectorAll('input[type=file]')) field.value = '';
    localViews = {};
    invalidate();
    rerun = false;
    showCount();
    message.textContent = t('Foto locali rimosse.');
  }, {signal});
  for (const field of [batch, additions]) {
    field.addEventListener('change', () => {
      if (!field.files.length) return;
      try {
        localViews = classifyPhotoSet([...field.files], field === batch ? {} : localViews);
        showCount();
        autoRun();
      } catch (error) {
        invalidate();
        rerun = false;
        message.textContent = t(error.message);
      } finally {
        field.value = '';
      }
    }, {signal});
  }
  for (const field of automatic.querySelectorAll('input[data-front],input[data-side],input[type=checkbox]')) {
    field.addEventListener('change',autoRun,{signal});
  }
  run.addEventListener('click', () => void prepare(true), {signal});

  async function prepare(allowCatalog) {
    if (signal.aborted || run.disabled) return;
    invalidate();
    const version = preparationVersion;
    const current = () => !signal.aborted && version === preparationVersion;
    let accession = code.value.trim().toUpperCase();
    const title = titleField.value.trim();
    const snapshot = currentVersion();
    const profiles = {detail:true, relief:relief.checked};
    let height = heightField.valueAsNumber;
    let catalogHeight = catalogMeasurement != null &&
      catalogMeasurement.value === height && catalogMeasurement.accession === accession;
    let retrievedMeasurement = null;
    const sources = [];
    const originals = {};
    profiles.rounded = /statuett|scultur|sculptur|figurine/i.test(description);
    profiles.figure = profiles.rounded;
    run.disabled = true;
    message.textContent = 'Analisi delle viste…';
    const load = async url => {
      const response = await fetch(url, { credentials: 'omit', referrerPolicy: 'no-referrer',
        signal: AbortSignal.any([signal, AbortSignal.timeout(15000)]) });
      if (!response.ok) throw new RangeError('Catalogo temporaneamente indisponibile.');
      return response;
    };
    try {
      const files = {...localViews};
      for (const axis of ['front','side']) {
        const file = automatic.querySelector('[data-' + axis + ']').files[0];
        if (file) files[axis] = file;
      }
      for (const [axis,candidates] of [
        ['front',[[files.front,false],[files.back,true]]],
        ['side',[[files.side ?? files.left,false],[files.right,true]]],
        ['top',[[files.top,false]]],
      ]) {
        const masks = [];
        for (const [file,mirror] of candidates) {
          if (file) {
            masks.push(await readPhotoMask(file,mirror));
            if (!current()) return;
          }
        }
        if (masks.length) {
          originals[axis] = masks[0];
          profiles[axis] = combinePhotoMasks(masks[0],masks[1]);
        } else if (savedViews[axis]) profiles[axis] = savedViews[axis];
      }
      let revolved = false;
      if (rotation.checked && profiles.front && !profiles.side) {
        profiles.front = profiles.side = revolutionProfile(profiles.front);
        profiles.rounded = revolved = true;
        profiles.figure = false;
      }
      if (allowCatalog && (accession || title) &&
          (!profiles.front || !profiles.side || fields.every(field => field.value === ''))) {
        if (accession && projectPhotoInfo(accession).accession !== accession) throw new RangeError('Controlla il codice di inventario.');
        if (!accession && !/^[\p{L}][\p{L} '’-]{2,64}$/u.test(title)) throw new RangeError('Controlla il titolo pubblico.');
        const url = new URL('https://commons.wikimedia.org/w/api.php');
        url.search = new URLSearchParams({action:'query', generator:'search', gsrnamespace:'6',
          gsrsearch:accession ? 'intitle:"' + accession + '"' : 'intitle:"' + title + '" intitle:"Getty Museum"', gsrlimit:'12', prop:'imageinfo',
          iiprop:'url|metadata', iiurlwidth:'960', format:'json', origin:'*'});
        const response = await load(url);
        if (!current()) return;
        const data = await response.json();
        if (!current()) return;
        if (data.error) throw new RangeError('Ricerca temporaneamente non disponibile.');
        if (!accession) {
          if (data.continue) throw new RangeError('Troppe corrispondenze. Indica il codice di inventario.');
          accession = resolveCatalogTitle(data.query?.pages ?? {}, title);
        }
        const found = catalogViews(data.query?.pages ?? {}, accession);
        if (Number.isNaN(height) && found.height >= 0.1 && found.height <= 500) {
          height = found.height;
          catalogHeight = true;
          retrievedMeasurement = {value:height, accession};
        }
        for (const axis of ['front','side']) {
          if (profiles[axis]) continue;
          const candidates = axis === 'front'
            ? [[found.front,false],[found.back,true]] : [[found.side,true],[found.left,false]];
          const masks = [];
          for (const [address,mirror] of candidates) {
            if (!address || signal.aborted) continue;
            try {
              const response = await load(address);
              if (!current()) return;
              const blob = await response.blob();
              if (!current()) return;
              masks.push(await readPhotoMask(blob, mirror));
            } catch { /* try the opposite view before asking for a photo */ }
            if (!current()) return;
          }
          if (!masks.length) continue;
          originals[axis] = masks[0];
          profiles[axis] = combinePhotoMasks(masks[0],masks[1]);
          sources.push((axis === 'front' ? 'frontale' : 'laterale') +
            (profiles[axis] !== masks[0] ? ' con vista opposta' : ''));
        }
      }
      const missing = [];
      if (!profiles.front && !profiles.side) missing.push(profiles.top ? 'foto frontale o laterale' : 'foto frontale e laterale');
      else if (!profiles.top && !profiles.front) missing.push('foto frontale o superiore');
      else if (!profiles.top && !profiles.side) missing.push('foto laterale o superiore');

      if (missing.length) throw new RangeError('Serve ancora: ' + missing.join(', ') + '. ' +
        t('Inquadra lo stesso oggetto intero. Per la vista laterale ruotalo di 90° dalla frontale, per la superiore scatta in verticale da sopra. Indica una misura reale per la scala. Se mancano foto, prova la ricerca delle viste con il codice di inventario.'));
      const measures = fields.map(f => {
        if (!f.validity.valid) throw new RangeError('Ogni misura deve essere compresa tra 0,1 e 500 mm.');
        return f.value === '' ? null : f.valueAsNumber;
      });
      if (catalogHeight) measures[2] = height;
      if (measures.every(value => value == null)) {
        throw new RangeError(t('Inserisci almeno una misura reale prima di generare STL.'));
      }
      const {dimensions} = localPhotoScale(profiles,measures);
      if (dimensions.some(value => !Number.isFinite(value) || value < 0.1 || value > 500)) {
        throw new RangeError('Ogni misura deve essere compresa tra 0,1 e 500 mm.');
      }
      if (!current() || rerun) return;
      if (currentVersion() !== snapshot) { message.textContent = 'Anteprima cambiata. Ripeti per aggiornare.'; return; }
      if (retrievedMeasurement) catalogMeasurement = retrievedMeasurement;
      if (catalogHeight && heightField.value === '') {
        heightField.value = String(height);
        // Keep the retrieved public measurement editable.
        code.value = accession;
      }
      prepared = {accession, profiles, originals, dimensions, sources,
        catalogHeight, revolved, snapshot};
      message.textContent = summary(prepared) + ' ' + t('Controlla le quote e conferma la generazione STL.');
      generate.disabled = false;
    } catch (error) {
      if (current()) message.textContent = error instanceof RangeError ? error.message : 'Recupero non riuscito. Riprova o usa foto locali.';
    } finally {
      run.disabled = false;
      if (rerun && !signal.aborted) { rerun = false; void prepare(false); }
    }
  }

  function summary({accession, profiles, dimensions, sources, catalogHeight, revolved}) {
    const display = dimensions.map(value => Number(value.toFixed(2)));
    return (sources.length ? 'Wikimedia Commons (' + accession + '): ' + sources.join(', ') + '. ' : '') +
      (profiles.relief && profiles.front?.luminance ? 'Rilievo stimato dal contrasto, influenzato da luci e ombre. ' : '') +
      (revolved ? 'Esterno pieno per rotazione della vista frontale. ' : '') +
      t('Quote proposte (L × P × H): ') + display.join(' × ') + ' mm. ' +
      (catalogHeight ? 'Altezza ' + display[2] + ' mm da metadati. ' : '') +
      t('Le quote mancanti sono stimate. Verifica dettagli, appoggio e supporti.');
  }

  generate.addEventListener('click', async () => {
    if (signal.aborted || !prepared || prepared.snapshot !== currentVersion()) {
      invalidate();
      message.textContent = 'Anteprima cambiata. Ripeti per aggiornare.';
      return;
    }
    const plan = prepared;
    const {profiles, originals, dimensions, sources, revolved} = plan;
    invalidate(false);
    const generationVersion = preparationVersion;
    message.textContent = t('Generazione STL in corso…');
    // Give the browser a turn to display progress; geometry is still local.
    await new Promise(resolve => setTimeout(resolve, 0));
    if (signal.aborted || generationVersion !== preparationVersion ||
        plan.snapshot !== currentVersion()) return;
    try {
      let source;
      let based = null;
      let failure;
      // Try full resolution first. Drop noisy opposite views only as a last resort.
      for (const attempt of [profiles,{...profiles,detail:false},
          {...profiles,detail:false,coarse:true},
          ...(revolved ? [] : [{...profiles,...originals,rounded:false,figure:false,detail:false,coarse:true}])]) {
        try {
          source = reconstructPhotoVolume(attempt,dimensions);
        } catch (error) {
          if (!(error instanceof RangeError)) throw error;
          failure = error;
          continue;
        }
        if (/statuett|scultur|sculptur|figurine/i.test(description)) {
          try { based = reconstructPhotoVolume({...attempt,plinth:true},dimensions); }
          catch { /* the original is still usable */ }
        }
        if (attempt.front !== profiles.front || attempt.side !== profiles.side) {
          sources.splice(0,sources.length,...sources.map(s => s.replace(' con vista opposta','')));
        }
        break;
      }
      if (!source) throw failure;
      onProfile(source, 'volume-da-foto.stl', based);
      message.textContent = summary(plan) + ' STL pronto.';
    } catch (error) {
      message.textContent = error instanceof RangeError ? error.message : 'Recupero non riuscito. Riprova o usa foto locali.';
    }
  }, {signal});


  const context = canvas.getContext('2d');
  if (!context) return;

  const view = panel.querySelector('[data-photo-view]');
  const guide = panel.querySelector('[data-photo-guide]');
  const measured = new Set();
  guide.textContent = t(nextPhotoView(measured));
  let image;
  let imageView;
  let points = [];
  let estimate;
  let imageVersion = 0;

  function redraw() {
    if (!image) return;
    if (!profileMode.checked && imageView !== view.value) {
      apply.disabled = true;
      canvas.hidden = true;
      status.textContent = t("Carica una foto per la nuova angolazione selezionata.");
      return;
    }
    canvas.hidden = false;
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    if (profileMode.checked && points.length > 1) {
      context.beginPath();
      context.moveTo(points[0].x, points[0].y);
      for (const point of points.slice(1)) context.lineTo(point.x, point.y);
      if (points.length > 2) context.closePath();
      context.strokeStyle = '#54e7ff';
      context.lineWidth = 2;
      context.stroke();
    }
    for (const [index, point] of points.entries()) {
      context.beginPath();
      context.arc(point.x, point.y, 5, 0, Math.PI * 2);
      context.fillStyle = index < 2 ? '#ffcd52' : '#54e7ff';
      context.fill();
    }
    if (profileMode.checked) {
      status.textContent = `${points.length} ${t("punti. Segna il contorno esterno in ordine.")}`;
      return;
    }
    const prompts = [
      t("Segna il primo estremo del riferimento."),
      t("Segna il secondo estremo del riferimento."),
      t("Segna il primo estremo dell’oggetto."),
      t("Segna il secondo estremo dell’oggetto."),
    ];
    estimate = estimatePhotoDimension(points, reference.valueAsNumber);
    apply.disabled = estimate === null;
    status.textContent = estimate === null
      ? prompts[points.length] ?? t("Controlla i due segmenti e la misura di riferimento.")
      : `${t("Stima sul piano della foto: ")}${estimate} mm. ${t("Verifica prima di usare la misura.")}`;
  }

  input.addEventListener('change', async () => {
    const version = ++imageVersion;
    const uploadedView = view.value;
    image?.close();
    image = undefined;
    points = [];
    apply.disabled = true;
    canvas.hidden = true;
    status.textContent = '';
    const file = input.files[0];
    if (!file) return;
    let bitmap;
    try {
      if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type) || file.size > 8 * 1024 * 1024) {
        throw new Error('Invalid photo');
      }
      bitmap = await createImageBitmap(file);
      if (signal.aborted || version !== imageVersion) return;
      if (bitmap.width < 2 || bitmap.height < 2 || bitmap.width * bitmap.height > 24_000_000) {
        throw new Error('Invalid photo dimensions');
      }
      image = bitmap;
      imageView = uploadedView;
      bitmap = undefined;
      const scale = Math.min(1, 1000 / Math.max(image.width, image.height));
      canvas.width = Math.max(2, Math.round(image.width * scale));
      canvas.height = Math.max(2, Math.round(image.height * scale));
      canvas.hidden = false;
      if (!profileMode.checked) onPhotoLoaded?.();
      redraw();
    } catch {
      if (!signal.aborted && version === imageVersion) {
        status.textContent = t("Apri una foto JPG, PNG o WebP fino a 8 MB e 24 megapixel.");
      }
    } finally {
      bitmap?.close();
    }
  }, { signal });

  canvas.addEventListener('click', event => {
    if (!image || (!profileMode.checked && imageView !== view.value) ||
        points.length >= (profileMode.checked ? 64 : 4)) return;
    const bounds = canvas.getBoundingClientRect();
    points.push({
      x: (event.clientX - bounds.left) * canvas.width / bounds.width,
      y: (event.clientY - bounds.top) * canvas.height / bounds.height,
    });
    redraw();
  }, { signal });
  reset.addEventListener('click', () => { points = []; redraw(); }, { signal });
  profileMode.addEventListener('change', () => {
    points = [];
    profile.hidden = !profileMode.checked;
    for (const field of panel.querySelectorAll('[data-photo-measure]')) field.hidden = profileMode.checked;
    if (!profileMode.checked && image) onPhotoLoaded?.();
    redraw();
  }, { signal });
  profile.querySelector('[data-profile-detect]').addEventListener('click', () => {
    if (!image) {
      status.textContent = t('Carica una foto prima di rilevare la sagoma.');
      return;
    }
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    const detected = tracePhotoProfile(context.getImageData(0, 0, canvas.width, canvas.height));
    if (!detected) {
      redraw();
      status.textContent = t("Contorno incerto o complesso. Usa uno sfondo uniforme oppure traccia il bordo a mano.");
      return;
    }
    points = detected;
    redraw();
    status.textContent = t("Sagoma rilevata. Controlla il bordo e inserisci le misure.");
  }, { signal });
  profile.querySelector('[data-profile-generate]').addEventListener('click', () => {
    try {
      if (!image) throw new RangeError('Carica una foto prima di tracciare la sagoma.');
      const width = profile.querySelector('[data-profile-width]').valueAsNumber;
      const thickness = profile.querySelector('[data-profile-thickness]').valueAsNumber;
      onProfile(extrudePhotoProfile(points, width, thickness));
      status.textContent = t("Sagoma estrusa. Controlla il modello nell’anteprima 3D.");
    } catch (error) {
      status.textContent = error instanceof RangeError ? t(error.message) : t("Impossibile generare la sagoma.");
    }
  }, { signal });
  volume.querySelector('[data-volume-reset]').addEventListener('click', () => {
    for (const key of Object.keys(savedViews)) delete savedViews[key];
    volume.querySelector('output').textContent = 'Viste cancellate.';
  }, { signal });
  volume.querySelector('[data-volume-save]').addEventListener('click', () => {
    try {
      if (!image || points.length < 3) throw new RangeError('Rileva o traccia la sagoma di questa vista.');
      const orientation = volume.querySelector('select').value;
      savedViews[orientation] = points.slice();
      const missing = [...volume.querySelectorAll('option')].filter(option => option.value !== 'top' && !savedViews[option.value]);
      if (missing.length) volume.querySelector('select').value = missing[0].value;
      volume.querySelector('output').textContent = missing.length
        ? 'Vista acquisita. Mancano: ' + missing.map(option => option.textContent).join(', ') + '.'
        : 'Viste sufficienti. Controlla le misure prima di generare.';
    } catch (error) {
      volume.querySelector('output').textContent = error.message;
    }
  }, { signal });
  volume.querySelector('[data-volume-generate]').addEventListener('click', () => {
    const feedback = volume.querySelector('output');
    try {
      const dimensions = [...volume.querySelectorAll('input')].map(field => field.valueAsNumber);
      if (savedViews.front && savedViews.side && dimensions[2] > 0) {
        for (const [k, outline] of [savedViews.front, savedViews.side].entries()) {
          const span = axis => Math.max(...outline.map(p => p[axis])) - Math.min(...outline.map(p => p[axis]));
          if (Number.isNaN(dimensions[k])) dimensions[k] = dimensions[2] * span('x') / span('y');
        }
      }
      onProfile(reconstructPhotoVolume(savedViews, dimensions), 'volume-da-foto.stl');
      feedback.textContent = 'Volume stimato. Controlla il modello nell’anteprima 3D.';
    } catch (error) {
      feedback.textContent = error instanceof RangeError ? error.message : 'Impossibile generare il volume.';
    }
  }, { signal });
  reference.addEventListener('input', redraw, { signal });
  view.addEventListener('change', () => {
    const allowed = { front: ['width', 'height'], side: ['depth', 'height'], top: ['width', 'depth', 'wall'] }[view.value];
    for (const option of axis.options) option.disabled = !allowed.includes(option.value);
    if (!allowed.includes(axis.value)) axis.value = allowed[0];
    points = [];
    redraw();
  }, { signal });
  axis.addEventListener('change', () => {
    points = points.slice(0, 2);
    redraw();
  }, { signal });
  panel.querySelector('[data-photo-detect]').addEventListener('click', () => {
    if (!image || imageView !== view.value || points.length < 2) {
      status.textContent = t("Segna prima i due estremi del riferimento.");
      return;
    }
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    const pixels = context.getImageData(0, 0, canvas.width, canvas.height);
    const bounds = detectPhotoSilhouette(pixels);
    if (!bounds) {
      redraw();
      status.textContent = t("Contorno incerto. Usa uno sfondo uniforme o segna gli estremi a mano.");
      return;
    }
    if (!isRectangularPhotoSilhouette(bounds)) {
      points = points.slice(0, 2);
      redraw();
      status.textContent = t("La sagoma non è abbastanza rettangolare. Riprova con una foto perpendicolare all’oggetto.");
      return;
    }
    const { left, top, right, bottom } = bounds;
    const x = (left + right) / 2;
    const y = (top + bottom) / 2;
    if (axis.value === 'wall') {
      const cavity = detectPhotoCavity(pixels, bounds);
      if (!cavity) {
        redraw();
        status.textContent = t("Cavità non distinguibile. Prova una vista superiore con bordi ben visibili.");
        return;
      }
      points = [...points.slice(0, 2), { x: left, y }, { x: left + cavity.wallPixels, y }];
      redraw();
      return;
    }
    const vertical = axis.value === 'height' || (axis.value === 'depth' && view.value === 'top');
    const extremes = vertical
      ? [{ x, y: top - 0.5 }, { x, y: bottom + 0.5 }]
      : [{ x: left - 0.5, y }, { x: right + 0.5, y }];
    points = [...points.slice(0, 2), ...extremes];
    redraw();
  }, { signal });
  apply.addEventListener('click', () => {
    if (imageView !== view.value || estimate === null || axis.selectedOptions[0]?.disabled) return;
    if (onApply(axis.value, estimate) === false) return;
    measured.add(axis.value);
    guide.textContent = t(nextPhotoView(measured));
  }, { signal });
  signal.addEventListener('abort', () => image?.close(), { once: true });
  return (brief, auto = false) => {
    const info = projectPhotoInfo(brief);
    const title = museumTitle(brief);
    const photographic = /\b(?:da foto(?:grafi[ae])?|dalle foto|from photos?|from photographs?|depuis (?:une )?photo)\b/i.test(brief);
    if (!photographic && ((!info.accession && !title) || !/foto|photo|statuett|scultur|sculptur|Getty Museum/i.test(brief))) return false;
    if (auto && (run.disabled || currentVersion() || input.files.length || panel.open)) return false;
    panel.open = automatic.open = true;
    panel.closest('section')?.classList.add('photo-project');
    invalidate();
    catalogMeasurement = null;
    if (run.disabled) rerun = true;
    code.value = info.accession ?? '';
    titleField.value = title;
    setMeasures(brief);
    if (!info.accession && !title) {
      message.textContent = rotation.checked ? 'Carica la foto frontale.' : 'Carica insieme la foto frontale e quella laterale.';
    } else {
      message.textContent = t('Controlla titolo e codice pubblici e scegli la ricerca delle viste.');
    }
    return true;
  };
}
