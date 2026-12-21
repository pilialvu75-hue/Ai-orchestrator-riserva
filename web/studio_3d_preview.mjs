export function readStudioStl(source, localVolume = false) {
  if (source instanceof ArrayBuffer) {
    const view = new DataView(source);
    const count = source.byteLength >= 84 ? view.getUint32(80, true) : 0;
    if (count > 0 && count <= (localVolume ? 300000 : 1310) && 84 + 50 * count === source.byteLength) {
      const vertices = [];
      for (let face = 0; face < count; face++) for (let vertex = 0; vertex < 3; vertex++) {
        const offset = 84 + face * 50 + 12 + vertex * 12;
        vertices.push([0,1,2].map(axis => view.getFloat32(offset + axis * 4, true)));
      }
      return studioStlVertices(vertices);
    }
    source = new TextDecoder().decode(source);
  }
  if (typeof source !== 'string' || source.length > 131072) {
    throw new Error('Invalid STL size');
  }
  const vertices = [...source.matchAll(/\bvertex\s+(\S+)\s+(\S+)\s+(\S+)/g)]
    .map(match => match.slice(1).map(Number));
  return studioStlVertices(vertices);
}

function studioStlVertices(vertices) {
  if (vertices.length < 12 || vertices.length % 3 ||
      vertices.some(vertex => vertex.some(value => !Number.isFinite(value)))) {
    throw new Error('Invalid ASCII STL vertices');
  }
  const bounds = [0, 1, 2].map(axis => {
    const coordinates = vertices.map(vertex => vertex[axis]);
    return [coordinates.reduce((a,b) => Math.min(a,b)), coordinates.reduce((a,b) => Math.max(a,b))];
  });
  const faces = [];
  for (let index = 0; index < vertices.length; index += 3) {
    faces.push(vertices.slice(index, index + 3));
  }
  return { faces, bounds };
}

export function mountStudioStlPreview(canvas, source, dimensionsLabel, localVolume = false) {
  let faces, bounds;
  if (localVolume) {
    const binary = new DataView(source);
    const count = binary.getUint32(80,true);
    if (!count || count > 300000 || source.byteLength !== 84+50*count) throw new Error('Invalid volume');
    bounds = [[0,0],[0,0],[0,0]];
    for (let start=96;start<source.byteLength;start+=50) for (let j=0;j<9;j++) {
      const component = binary.getFloat32(start+4*j,true);
      if (!Number.isFinite(component) || component < 0) throw new Error('Invalid vertex');
      bounds[j%3][1] = Math.max(bounds[j%3][1],component);
    }
  } else ({faces,bounds} = readStudioStl(source));
  const context = canvas.getContext('2d');
  if (!context) throw new Error('Canvas 2D is unavailable');
  const dimensions = bounds.map(([low, high]) => high - low);
  dimensionsLabel.textContent = dimensions.map(value => Number(value.toFixed(3))).join(' × ') + ' mm';
  const center = bounds.map(([low, high]) => (low + high) / 2);
  const radius = Math.max(...dimensions);
  if (radius <= 0) throw new Error('Empty STL bounds');

  let yaw = localVolume ? -0.25 : -0.55;
  let pitch = localVolume ? 1.4 : 0.8;
  let zoom = 1;
  let panX = 0;
  let panY = 0;
  let drag = null;

  function draw() {
    const { width, height } = canvas;
    const scale = Math.min(width, height) * (localVolume ? 0.82 : 0.48) * zoom / radius;
    const cosYaw = Math.cos(yaw);
    const sinYaw = Math.sin(yaw);
    const cosPitch = Math.cos(pitch);
    const sinPitch = Math.sin(pitch);
    function project(vertex) {
      const [x, y, z] = vertex.map((value, axis) => value - center[axis]);
      const rotatedY = x * sinYaw + y * cosYaw;
      return [
        width / 2 + panX + scale * (x * cosYaw - y * sinYaw),
        height / 2 + panY + scale * (rotatedY * cosPitch - z * sinPitch),
        rotatedY * sinPitch + z * cosPitch,
      ];
    }
    function path(points) {
      context.beginPath();
      context.moveTo(points[0][0], points[0][1]);
      for (const [x, y] of points.slice(1)) context.lineTo(x, y);
    }

    context.fillStyle = '#111822';
    context.fillRect(0, 0, width, height);
    const [left, front, bottom] = bounds.map(([low]) => low);
    const [right, back, top] = bounds.map(([, high]) => high);
    context.strokeStyle = '#334457';
    for (let index = 0; index <= 10; index++) {
      const x = left + dimensions[0] * index / 10;
      const y = front + dimensions[1] * index / 10;
      path([[x, front, bottom], [x, back, bottom]].map(project));
      context.stroke();
      path([[left, y, bottom], [right, y, bottom]].map(project));
      context.stroke();
    }

    if (localVolume) {
      // Scan-convert the dense photo mesh with a depth buffer. The front photo
      // faces negative Y. Avoid drawing a wireframe over subpixel triangles.
      const frame = context.getImageData(0,0,width,height);
      const depth = new Float32Array(width*height).fill(Infinity);
      const v = new Float64Array(9);
      const binary = new DataView(source);
      for (let offset=84;offset<source.byteLength;offset+=50) {
        for (let j=0;j<9;j+=3) {
          const start = offset+12+j*4;
          const x = binary.getFloat32(start,true)-center[0];
          const y = binary.getFloat32(start+4,true)-center[1];
          const z = binary.getFloat32(start+8,true)-center[2];
          const r = x*sinYaw+y*cosYaw;
          v[j] = width/2+panX+scale*(x*cosYaw-y*sinYaw);
          v[j+1] = height/2+panY+scale*(r*cosPitch-z*sinPitch);
          v[j+2] = r*sinPitch+z*cosPitch;
        }
        const bx = v[3]-v[0], by = v[4]-v[1], cx = v[6]-v[0], cy = v[7]-v[1];
        const area = bx*cy-by*cx;
        if (area >= -1e-8) continue;
        const x0 = Math.max(0,Math.floor(Math.min(v[0],v[3],v[6])));
        const x1 = Math.min(width-1,Math.ceil(Math.max(v[0],v[3],v[6])));
        const y0 = Math.max(0,Math.floor(Math.min(v[1],v[4],v[7])));
        const y1 = Math.min(height-1,Math.ceil(Math.max(v[1],v[4],v[7])));
        const nx = binary.getFloat32(offset,true), ny = binary.getFloat32(offset+4,true);
        const nz = binary.getFloat32(offset+8,true);
        const light = 0.41+0.59*Math.max(0, -0.36*(nx*cosYaw-ny*sinYaw)
          -0.75*(nx*sinYaw+ny*cosYaw)+0.55*nz);
        for (let y=y0;y<=y1;y++) for (let x=x0;x<=x1;x++) {
          const dx=x+0.5-v[0], dy=y+0.5-v[1];
          const b=(dx*cy-dy*cx)/area, c=(dy*bx-dx*by)/area;
          if (b<0 || c<0 || b+c>1) continue;
          const z=v[2]+b*(v[5]-v[2])+c*(v[8]-v[2]);
          const i=y*width+x;
          if (z >= depth[i]) continue;
          depth[i]=z;
          frame.data[4*i]=229*light;
          frame.data[4*i+1]=192*light;
          frame.data[4*i+2]=139*light;
        }
      }
      context.putImageData(frame,0,0);
    } else {

      const projectedFaces = faces.map(face => {
        const points = face.map(project);
        return { points, depth: points.reduce((sum, point) => sum + point[2], 0) };
      });
      projectedFaces.sort((first, second) => first.depth - second.depth);
      context.strokeStyle = '#4e718a';
      for (const { points, depth } of projectedFaces) {
        path(points);
        context.closePath();
        const light = Math.round(56 + 40 * (0.5 + depth / (6 * radius)));
        context.fillStyle = `rgb(${light}, ${light + 51}, ${light + 76})`;
        context.fill();
        context.stroke();
      }
    }

    const axes = [
      ['X', '#ff8a82', [right + radius * 0.18, front, bottom]],
      ['Y', '#8be2ae', [left, back + radius * 0.18, bottom]],
      ['Z', '#8bbcff', [left, front, top + radius * 0.18]],
    ];
    for (const [label, color, end] of axes) {
      const endpoint = project(end);
      path([project([left, front, bottom]), endpoint]);
      context.strokeStyle = color;
      context.stroke();
      context.fillStyle = color;
      context.fillText(label, endpoint[0] + 3, endpoint[1] - 3);
    }
  }

  const events = new AbortController();
  const options = { signal: events.signal };
  canvas.addEventListener('pointerdown', event => {
    if (drag || event.button !== 0) return;
    drag = { id: event.pointerId, x: event.clientX, y: event.clientY, pan: event.shiftKey };
    canvas.setPointerCapture(event.pointerId);
  }, options);
  canvas.addEventListener('pointermove', event => {
    if (drag?.id !== event.pointerId) return;
    const dx = event.clientX - drag.x;
    const dy = event.clientY - drag.y;
    if (drag.pan) {
      panX += dx * canvas.width / canvas.clientWidth;
      panY += dy * canvas.height / canvas.clientHeight;
    } else {
      yaw += dx * 0.012;
      pitch += dy * 0.012;
    }
    drag.x = event.clientX;
    drag.y = event.clientY;
    draw();
  }, options);
  canvas.addEventListener('lostpointercapture', event => {
    if (drag?.id === event.pointerId) drag = null;
  }, options);
  function adjustZoom(factor) {
    zoom = Math.min(6, Math.max(0.25, zoom * factor));
  }
  canvas.addEventListener('wheel', event => {
    event.preventDefault();
    adjustZoom(Math.exp(-event.deltaY * 0.001));
    draw();
  }, { ...options, passive: false });
  canvas.addEventListener('keydown', event => {
    const commands = {
      ArrowLeft: () => event.shiftKey ? panX -= 12 : yaw -= 0.15,
      ArrowRight: () => event.shiftKey ? panX += 12 : yaw += 0.15,
      ArrowUp: () => event.shiftKey ? panY -= 12 : pitch -= 0.15,
      ArrowDown: () => event.shiftKey ? panY += 12 : pitch += 0.15,
      '+': () => adjustZoom(1.15),
      '-': () => adjustZoom(1 / 1.15),
    };
    if (!Object.hasOwn(commands, event.key)) return;
    event.preventDefault();
    commands[event.key]();
    draw();
  }, options);
  draw();
  return () => events.abort();
}
