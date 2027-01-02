import { localWallShift, reinforcePhotoStl, thinPhotoWalls, fitPhotoStl, inspectPhotoStlTopology } from '../../web/studio_3d_fdm.mjs';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { createChromiumWebVerifier } from '../../scripts/web/chromium_web_verifier.mjs';
import { test } from 'node:test';
import { createOpenBoxCad, renderOpenBox } from '../../scripts/web/studio_3d_open_box.mjs';

import { mountStudioStlPreview, readStudioStl } from '../../web/studio_3d_preview.mjs';

import { runEncryptedStudioCadJob } from '../../scripts/web/run_encrypted_studio_cad_job.mjs';
import { decodeRunnerBase64, decodeWebAppResult, encodeRunnerBase64, encodeWebAppJob,
  importWebAppAuthorizationKey, runnerPayloadSha256 } from '../../scripts/web/web_application_runner_packet.mjs';

import { samplePhotoPixels, mountStudioPhotoMeasurement, classifyPhotoSet, localPhotoScale, photoDimensions, revolutionProfile, combinePhotoMasks, museumTitle, resolveCatalogTitle, catalogViews, photoMask, projectPhotoInfo, detectPhotoCavity, detectPhotoSilhouette, estimatePhotoDimension, extrudePhotoProfile, isRectangularPhotoSilhouette, nextPhotoView, reconstructPhotoVolume, tracePhotoProfile } from '../../web/studio_3d_photo.mjs';
import { checkOpenBoxFdm } from '../../web/studio_3d_fdm.mjs';

const box = { width: 80, depth: 60, height: 30, wall: 2, floor: 3 };

// French dimension labels must never become unrelated axes.
for (const [description, expected] of [
  ['Hauteur réelle : 12,5 cm ; largeur : 60 mm ; profondeur : 4,8 cm', [60, 48, 125]],
  ['largeur : 6 cm', [60, null, null]],
  ['profondeur : 48 mm', [null, 48, null]],
  ['diamètre : 40 mm', [40, null, null]],
  ['épaisseur : 4 mm', [null, null, null]],
  ['altezza reale: 12,5 cm', [null, null, 125]],
]) {
  test(description, () => assert.deepEqual(photoDimensions(description), expected));
}

// A single Italian width/depth adjective must constrain only its own axis.
test('keeps Italian and French width/depth labels separate in the downloaded photo STL', () => {
  const profiles = {
    front: { w: 50, h: 100, mask: new Uint8Array(5000).fill(1) },
    side: { w: 40, h: 100, mask: new Uint8Array(4000).fill(1) },
  };
  for (const [description, expected] of [
    ['oggetto largo 6 cm', [60, null, null]],
    ['scatola larga 6 cm', [60, null, null]],
    ['oggetto profondo 4,8 cm', [null, 48, null]],
    ['scatola profonda 4,8 cm', [null, 48, null]],
    ['largeur : 6 cm', [60, null, null]],
    ['profondeur : 4,8 cm', [null, 48, null]],
  ]) {
    const measures = photoDimensions(description);
    assert.deepEqual(measures, expected, description);
    const { dimensions } = localPhotoScale(profiles, measures);
    assert.deepEqual(dimensions, [60, 48, 120], description);
    const bytes = reconstructPhotoVolume(profiles, dimensions);
    assert.deepEqual(readStudioStl(bytes, true).bounds, [[0, 60], [0, 48], [0, 120]], description);
  }
  assert.equal(projectPhotoInfo('Getty 84.AB.671 altezza 33,1 cm').height, 331);
});

test('intersects three measured silhouettes into a closed non-extruded volume', () => {
  const outline = coordinates => coordinates.map(([x, y]) => ({ x, y }));
  const square = outline([[0, 0], [8, 0], [8, 8], [0, 8]]);
  const step = outline([[0, 0], [4, 0], [4, 4], [8, 4], [8, 8], [0, 8]]);
  const { faces, bounds } = readStudioStl(reconstructPhotoVolume(
    { front: step, side: step, top: square }, [80, 64, 48]), true);
  assert.deepEqual(bounds, [[0, 80], [0, 64], [0, 48]]);
  assert.ok(faces.flat().every(([x,y,z]) => z < 40 || (x <= 41 && y <= 33)));
  assert.throws(() => reconstructPhotoVolume({ front: step }, [80, 64, 48]), /laterale/);
  const two = reconstructPhotoVolume({front: step, side: square}, [80, 64, 48]);
  assert.deepEqual(readStudioStl(two,true).bounds, bounds);
  assert.throws(() => readStudioStl(two), /size/);
  const edges = new Map();
  for (const face of faces) for (let i = 0; i < 3; i++) {
    const a = face[i].join(','), b = face[(i+1)%3].join(',');
    const reverse = b + '|' + a;
    if (!edges.delete(reverse)) {
      const key = a + '|' + b;
      assert.ok(!edges.has(key));
      edges.set(key, true);
    }
  }
  assert.equal(edges.size, 0);
});

test('traces a non-rectangular silhouette while rejecting a profile with a hole', () => {
  const width = 32, height = 32;
  const data = new Uint8ClampedArray(width * height * 4).fill(255);
  for (let y = 6; y < 26; y++) {
    for (let x = 6; x < (y < 13 ? 26 : 13); x++) {
      data.fill(0, (y * width + x) * 4, (y * width + x) * 4 + 3);
    }
  }
  const image = { width, height, data };
  const contour = tracePhotoProfile(image);
  assert.equal(contour.length, 6);
  assert.deepEqual(readStudioStl(extrudePhotoProfile(contour, 40, 5)).bounds,
    [[0, 40], [0, 40], [0, 5]]);
  data.fill(255, (9 * width + 9) * 4, (9 * width + 9) * 4 + 4);
  assert.equal(tracePhotoProfile(image), null);
});

test('extrudes a concave outline to scale with closed, oriented edges', () => {
  const profile = [[0, 0], [40, 0], [40, 10], [10, 10], [10, 30], [0, 30]]
    .map(([x, y]) => ({ x, y }));
  for (const points of [profile, [...profile].reverse()]) {
    const { bounds, faces } = readStudioStl(extrudePhotoProfile(points, 80, 5));
    assert.deepEqual(bounds, [[0, 80], [0, 60], [0, 5]]);
    assert.equal(faces.length, 20);
    const edgeCounts = new Map();
    const edgeDirections = new Map();
    for (const face of faces) {
      for (let i = 0; i < 3; i++) {
        const start = face[i].join(',');
        const end = face[(i + 1) % 3].join(',');
        const key = [start, end].sort().join('|');
        edgeCounts.set(key, (edgeCounts.get(key) ?? 0) + 1);
        edgeDirections.set(key, (edgeDirections.get(key) ?? 0) + (start < end ? 1 : -1));
      }
    }
    assert.ok([...edgeCounts.values()].every(count => count === 2));
    assert.ok([...edgeDirections.values()].every(direction => direction === 0));
  }
  const crossing = [[0, 0], [20, 20], [20, 0], [0, 20]].map(([x, y]) => ({ x, y }));
  assert.throws(() => extrudePhotoProfile(crossing, 80, 5), /si incrocia/);
  assert.throws(() => extrudePhotoProfile(profile, 80, 0), RangeError);
});

test('accepts numeric dimensions and rejects invalid cavities and source injection', () => {
  assert.match(createOpenBoxCad(box), /width = 80;/);
  const sample = checkOpenBoxFdm(box);
  assert.ok(sample.fitsVolume && sample.wallMeetsMinimum && sample.floorMeetsMinimum);
  const oversize = checkOpenBoxFdm({ ...box, width: 221, wall: 0.4, floor: 0.5 });
  assert.equal(oversize.fitsVolume, false);
  assert.equal(oversize.wallMeetsMinimum, false);
  assert.equal(oversize.floorMeetsMinimum, false);
  assert.throws(() => createOpenBoxCad({ ...box, wall: 30 }), RangeError);
  assert.throws(() => createOpenBoxCad({ ...box, floor: 30 }), RangeError);
  assert.throws(() => createOpenBoxCad({ ...box, width: '80; import("file")' }), RangeError);
});

test('OpenSCAD exports the original and the resized box with an open cavity', async () => {
  for (const width of [80, 90]) {
    const { stl, verification } = await renderOpenBox({ ...box, width });
    assert.deepEqual(verification.dimensionsMm, { width, depth: 60, height: 30 });
    const vertices = [...stl.toString('ascii').matchAll(/\bvertex\s+(\S+)\s+(\S+)\s+(\S+)/g)]
      .map(match => match.slice(1).map(Number));
    assert.equal(verification.triangles, vertices.length / 3);
    assert.deepEqual(verification.cavityMm, { wall: 2, floor: 3 });
    assert.ok(vertices.flat().every(Number.isFinite));
    assert.deepEqual([0, 1, 2].map(axis => {
      const coordinates = vertices.map(vertex => vertex[axis]);
      return [Math.min(...coordinates), Math.max(...coordinates)];
    }), [[0, width], [0, 60], [0, 30]]);
    for (const z of [3, 30]) {
      for (const x of [2, width - 2]) {
        for (const y of [2, 58]) {
          assert.ok(vertices.some(vertex => vertex.join() === [x, y, z].join()));
        }
      }
    }
  }
});

test('renders the real STL and redraws the mesh after keyboard rotation and zoom', async () => {
  const { stl } = await renderOpenBox(box);
  const frames = [];
  const canvas = new EventTarget();
  const context = {
    fillRect: () => frames.push([]),
    moveTo: (x, y) => frames.at(-1).push([x, y]),
    beginPath() {}, lineTo() {}, closePath() {}, stroke() {}, fill() {}, fillText() {},
  };
  Object.assign(canvas, { width: 640, height: 480, getContext: () => context });
  const label = {};
  const dispose = mountStudioStlPreview(canvas, stl.toString('ascii'), label);
  assert.equal(label.textContent, '80 × 60 × 30 mm');
  for (const key of ['ArrowLeft', '+']) {
    const event = Object.assign(new Event('keydown', { cancelable: true }), { key });
    canvas.dispatchEvent(event);
    assert.ok(event.defaultPrevented);
  }
  assert.equal(frames.length, 3);
  assert.notDeepEqual(frames[0], frames[1]);
  assert.notDeepEqual(frames[1], frames[2]);
  dispose();
  canvas.dispatchEvent(Object.assign(new Event('keydown'), { key: 'ArrowLeft' }));
  assert.equal(frames.length, 3);
});

const chromium = process.env.AIVEXUS_WEB_CHROMIUM;

test('Chromium slices an imported STL in the local FDM worker',
  { skip: !chromium, timeout: 45000 }, async () => {
    const names = ['studio_3d_preview.mjs', 'studio_3d_brief.mjs', 'studio_3d_preview_element.mjs', 'studio_3d_phone_stand.mjs',
      'studio_3d_fdm.mjs','studio_3d_gcode.mjs','studio_3d_slice.mjs','studio_3d_clipper.mjs', 'studio_3d_photo.mjs'];
    const assets = new Map(await Promise.all(names.map(async name =>
      [name, await readFile(new URL(`../../web/${name}`, import.meta.url), 'utf8')])));
    assets.set('index.html','<!doctype html><button id="slice">STL</button><output id="result"></output><script type="module" src="fixture.mjs"></script>');
    assets.set('fixture.mjs', `
      import './studio_3d_preview_element.mjs';
      const notify=globalThis.fetch.bind(globalThis);
      window.onerror=(message)=>notify('/problem?'+encodeURIComponent(message));
      const NativeWorker=Worker;
      globalThis.Worker=class extends NativeWorker {
        constructor(...args) {
          super(...args);
          this.addEventListener('error',e=>notify('/problem?'+encodeURIComponent(e.message)));
          this.addEventListener('message',e=>{if(e.data.error) notify('/problem?'+e.data.error);});
        }
      };
      globalThis.fetch=async()=>({ok:true,json:async()=>({revisions:[],activeJob:null})});
      const viewer=document.createElement('aivexus-stl-preview');
      viewer.setAttribute('project-id','web-project:1795000000000000');
      viewer.setAttribute('project-description','Bicchiere alto 60 mm, diametro 40 mm, parete 2 mm');
      document.body.append(viewer);
      const root=viewer.shadowRoot;
      root.querySelector('[data-start-text]').click();
      window.onunhandledrejection=e=>notify('/problem?'+encodeURIComponent(e.reason.message));
      const prompt=root.querySelector('[data-brief-panel] textarea');
      prompt.value='Bicchiere alto 60 mm, diametro 40 mm, parete 2 mm';
      const action=root.querySelector('[data-brief-create]');
      const ready=new MutationObserver(async()=>{
        if(action.hidden) return;
        ready.disconnect();
        const base=root.querySelector('[data-brief-fields] input[name=base]');
        if(!action.disabled || !base || base.value!=='') return notify('/problem?dimensions');
        base.value='3';
        base.dispatchEvent(new Event('input',{bubbles:true}));
        action.click();
        const link=root.querySelector('[data-profile-download]');
        if(link.hidden || !link.href.startsWith('blob:')) return notify('/problem?stl-'+encodeURIComponent(root.querySelector('[data-brief-note]').textContent));
        const file=await (await notify(link.href)).arrayBuffer();
        if(new DataView(file).getUint32(80,true)<100) return;
        root.querySelector('[data-start-photo]').click();
        if(!root.querySelector('[data-auto-photo]').open) return notify('/problem?photo');
        document.querySelector('#slice').click();
      });
      ready.observe(action,{attributes:true});
      document.querySelector('#slice').onclick=()=>{
        root.querySelector('[data-source-variant]').value='';
        root.querySelector('[data-path-check]').open=true;
        const pick=new DataTransfer();
        pick.items.add(new File([${JSON.stringify(box().split('\n').slice(3).join('\n'))}],'box.stl'));
        root.querySelector('[data-input-mesh]').files=pick.files;
        const link=root.querySelector('[data-local-download]');
        new MutationObserver(()=>{
          if(!link.hidden && link.href.startsWith('blob:')) {
            notify('/success');
          }
        }).observe(link,{attributes:true});
        root.querySelector('[data-repair-panel]').open=true;
        root.querySelector('[data-close-triangle]').checked=true;
        const fixed=root.querySelector('[data-fixed-file]');
        const observer=new MutationObserver(()=>{
          if(!fixed.hidden && fixed.href.startsWith('blob:')) {
            observer.disconnect();
            root.querySelector('[data-local-slice]').click();
          }
        });
        observer.observe(fixed,{attributes:true});
        root.querySelector('[data-repair-print]').click();
      };
    `);
    function box() {
  const vertices=[[0,0,0],[4,0,0],[4,2,0],[0,2,0],[0,0,1],[4,0,1],[4,2,1],[0,2,1]];
  const faces=[[0,3,2],[0,2,1],[4,5,6],[4,6,7],[0,1,5],[0,5,4],
    [1,2,6],[1,6,5],[3,7,6],[3,6,2],[0,4,7],[0,7,3]];
  return faces.flatMap(face=>face.map(n=>'vertex '+vertices[n].join(' '))).join('\n');
}
    // A real module worker needs its own HTTP requests. The in-memory CDP
    // verifier intercepts only the page, so serve this fixed fixture on loopback.
    const {createServer}=await import('node:http');
    const {spawn}=await import('node:child_process');
    const {mkdtemp,rm}=await import('node:fs/promises');
    const {tmpdir}=await import('node:os');
    const {join}=await import('node:path');
    const dir=await mkdtemp(join(tmpdir(),'studio3d-worker-'));
    let finish;
    const complete=new Promise(resolve=>{finish=resolve;});
    const server=createServer((req,res)=>{
      const key=req.url.slice(1);
      if(key.startsWith('problem')) console.error(decodeURIComponent(key));
      if(key.startsWith('problem')) finish(false);
      if(key==='success') finish(true);
      res.setHeader('Content-Type',key==='index.html'?'text/html':'text/javascript');
      res.writeHead(assets.has(key)||key==='success'?200:404);
      res.end(assets.get(key)||'');
    });
    let child,timer;
    try {
      await new Promise((resolve,reject)=>server.once('error',reject).listen(0,'127.0.0.1',resolve));
      child=spawn(chromium,['--headless','--disable-gpu','--no-first-run','--disable-background-networking',
        '--user-data-dir='+dir,'http://127.0.0.1:'+server.address().port+'/index.html'],{stdio:'ignore',windowsHide:true});
      child.once('error',()=>finish(false));
      child.once('exit',()=>finish(false));
      timer=setTimeout(()=>finish(false),25000);
      assert.equal(await complete,true,'worker did not produce the local G-code preview');
    } finally {
      clearTimeout(timer);
      child?.kill();
      server.closeAllConnections();
      server.close();
      await rm(dir,{recursive:true,force:true,maxRetries:5,retryDelay:200});
    }
  });
test('Chromium turns a photo into a downloadable STL preview',
  { skip: !chromium, timeout: 45000 }, async () => {
    const names = ['studio_3d_preview.mjs', 'studio_3d_brief.mjs', 'studio_3d_preview_element.mjs', 'studio_3d_phone_stand.mjs',
      'studio_3d_fdm.mjs', 'studio_3d_photo.mjs'];
    const assets = new Map(await Promise.all(names.map(async name =>
      [name, await readFile(new URL(`../../web/${name}`, import.meta.url), 'utf8')])));
    assets.set('index.html', '<!doctype html><button id="start">Load photo</button><button id="volume">Generate volume</button><output id="result"></output><script type="module" src="fixture.mjs"></script>');
    assets.set('fixture.mjs', `
      import './studio_3d_preview_element.mjs';
      globalThis.fetch = async () => ({ ok: true, json: async () => ({ revisions: [], activeJob: null }) });
      const viewer = document.createElement('aivexus-stl-preview');
      viewer.setAttribute('project-id', 'web-project:1795000000000000');
      document.body.append(viewer);
      const root = viewer.shadowRoot;
      const panel = root.querySelector('[data-photo]');
      panel.open = true;
      document.querySelector('#volume').onclick = () => {
        const volume = panel.querySelector('[data-photo-volume]');
        volume.open = true;
        volume.querySelector('[data-volume-generate]').click();
        if (!volume.querySelector('output').textContent.includes('laterale')) return;
        const select = volume.querySelector('select');
        for (const view of ['front', 'side', 'top']) {
          select.value = view;
          volume.querySelector('[data-volume-save]').click();
        }
        for (const [i, field] of [...volume.querySelectorAll('input')].entries()) {
          field.value = [80, 60, 50][i];
        }
        volume.querySelector('[data-volume-generate]').click();
        const link = root.querySelector('[data-profile-download]');
        if (!link.hidden && link.download === 'volume-da-foto.stl' && link.href.startsWith('blob:')) {
          document.querySelector('#result').textContent = 'Volume STL pronto';
        }
      };
      document.querySelector('#start').onclick = () => {
        panel.querySelector('[data-photo-profile-mode]').click();
        panel.querySelector('[data-profile-width]').value = 80;
        panel.querySelector('[data-profile-thickness]').value = 5;
        const image = document.createElement('canvas');
        image.width = image.height = 120;
        const ink = image.getContext('2d');
        ink.fillStyle = '#fff';
        ink.fillRect(0, 0, 120, 120);
        ink.fillStyle = '#111';
        ink.fillRect(20, 20, 80, 20);
        ink.fillRect(20, 40, 20, 40);
        const bytes = Uint8Array.from(atob(image.toDataURL().split(',')[1]), ch => ch.charCodeAt(0));
        const file = panel.querySelector('[data-photo-file]');
        const observer = new MutationObserver(() => {
          if (panel.querySelector('canvas').hidden) return;
          observer.disconnect();
          panel.querySelector('[data-profile-detect]').click();
          panel.querySelector('[data-profile-generate]').click();
          const link = root.querySelector('[data-profile-download]');
          const preview = root.querySelector('canvas');
          if (!preview.hidden && !link.hidden && link.download === 'sagoma.stl' &&
              link.href.startsWith('blob:')) {
            document.querySelector('#result').textContent =
              root.querySelector('output:not([data-job])').textContent;
          }
        });
        observer.observe(panel.querySelector('[data-photo-status]'), { childList: true });
        const selection = new DataTransfer();
        selection.items.add(new File([bytes], 'profile.png', { type: 'image/png' }));
        file.files = selection.files;
        file.dispatchEvent(new Event('change'));
      };
    `);
    const result = await createChromiumWebVerifier({ executable: chromium })({
      assets,
      checks: [
        { action: 'click', selector: '#start' },
        { action: 'text', selector: '#result', value: '80 × 60 × 5 mm' },
        { action: 'click', selector: '#volume' },
        { action: 'text', selector: '#result', value: 'Volume STL pronto' },
      ],
    });
    assert.equal(result.status, 'passed', JSON.stringify(result));
  });
test('Chromium draws the OpenSCAD STL and changes canvas pixels after rotation and zoom',
  { skip: !chromium, timeout: 45000 }, async () => {
    const { stl } = await renderOpenBox(box);
    const viewer = await readFile(new URL('../../web/studio_3d_preview.mjs', import.meta.url), 'utf8');
    const verify = createChromiumWebVerifier({ executable: chromium });
    const result = await verify({
      assets: new Map([
        ['index.html', '<!doctype html><canvas width="640" height="480" tabindex="0"></canvas><output id="dimensions"></output><output id="pixels"></output><button id="rotate">Rotate</button><button id="zoom">Zoom</button><script type="module" src="fixture.mjs"></script>'],
        ['viewer.mjs', viewer],
        ['fixture.mjs', `
          import { mountStudioStlPreview } from './viewer.mjs';
          const canvas = document.querySelector('canvas');
          mountStudioStlPreview(canvas, ${JSON.stringify(stl.toString('ascii'))},
            document.querySelector('#dimensions'));
          const pixels = document.querySelector('#pixels');
          const context = canvas.getContext('2d');
          const data = context.getImageData(0, 0, canvas.width, canvas.height).data;
          pixels.textContent = data.some((value, index) => index % 4 === 0 && value > 45)
            ? 'mesh drawn' : 'blank';
          for (const [id, key] of [['rotate', 'ArrowLeft'], ['zoom', '+']]) {
            document.getElementById(id).onclick = () => {
              const before = canvas.toDataURL();
              canvas.dispatchEvent(new KeyboardEvent('keydown', { key, cancelable: true }));
              pixels.textContent = canvas.toDataURL() === before ? 'unchanged' : id;
            };
          }
        `],
      ]),
      checks: [
        { action: 'text', selector: '#dimensions', value: '80 × 60 × 30 mm' },
        { action: 'text', selector: '#pixels', value: 'mesh drawn' },
        { action: 'click', selector: '#rotate' },
        { action: 'text', selector: '#pixels', value: 'rotate' },
        { action: 'click', selector: '#zoom' },
        { action: 'text', selector: '#pixels', value: 'zoom' },
      ],
    });
    assert.equal(result.status, 'passed', JSON.stringify(result));
  });

test('Chromium imports the actual STL through the preview element file input',
  { skip: !chromium, timeout: 45000 }, async () => {
    const { stl } = await renderOpenBox({ ...box, width: 90 });
    const elementFiles = ['studio_3d_preview.mjs', 'studio_3d_brief.mjs', 'studio_3d_preview_element.mjs', 'studio_3d_phone_stand.mjs', 'studio_3d_fdm.mjs', 'studio_3d_photo.mjs'];
    const assets = new Map(await Promise.all(elementFiles.map(async name =>
      [name, await readFile(new URL(`../../web/${name}`, import.meta.url), 'utf8')])));
    assets.set('index.html', '<!doctype html><aivexus-stl-preview></aivexus-stl-preview><output id="result"></output><script type="module" src="fixture.mjs"></script>');
    assets.set('fixture.mjs', `
      import './studio_3d_preview_element.mjs';
      const root = document.querySelector('aivexus-stl-preview').shadowRoot;
      const input = root.querySelector('input[type=file]');
      const canvas = root.querySelector('canvas');
      const status = root.querySelector('output:not([data-job])');
      new MutationObserver(() => {
        document.querySelector('#result').textContent =
          canvas.hidden ? status.textContent : status.textContent + ' rendered';
      }).observe(status, { childList: true });
      const selection = new DataTransfer();
      selection.items.add(new File([${JSON.stringify(stl.toString('ascii'))}], 'box.stl'));
      input.files = selection.files;
      input.dispatchEvent(new Event('change'));
    `);
    const result = await createChromiumWebVerifier({ executable: chromium })({
      assets,
      checks: [
        { action: 'text', selector: '#result', value: '90 × 60 × 30 mm rendered' },
      ],
    });
    assert.equal(result.status, 'passed', JSON.stringify(result));
  });

test('encrypts the real CAD job and verifies its encrypted result and ticket',
  { skip: !chromium }, async () => {
    const makeKey = () => crypto.subtle.generateKey({
      name: 'RSA-OAEP', modulusLength: 2048, hash: 'SHA-256',
      publicExponent: Uint8Array.of(1, 0, 1),
    }, true, ['encrypt', 'decrypt']);
    const [runner, pages] = await Promise.all([makeKey(), makeKey()]);
    const authorizationKey = await importWebAppAuthorizationKey(
      encodeRunnerBase64(crypto.getRandomValues(new Uint8Array(32))));
    const ticket = crypto.randomUUID();
    const resultPublicKeySpki = encodeRunnerBase64(new Uint8Array(
      await crypto.subtle.exportKey('spki', pages.publicKey)));
    const { input, jobSha256 } = await encodeWebAppJob({
      publicKey: runner.publicKey, authorizationKey, ticket, resultPublicKeySpki,
      source: { kind: 'cad_open_box', parameters: box }, checks: [],
    });
    const runnerRequest = { input, ticket, privateKey: runner.privateKey, authorizationKey };
    await assert.rejects(runEncryptedStudioCadJob({ ...runnerRequest, ticket: crypto.randomUUID() }));
    const packet = await runEncryptedStudioCadJob(runnerRequest);
    const { manifest, stl } = await decodeWebAppResult({
      privateKey: pages.privateKey, authorizationKey, ticket, packet, jobSha256,
    });
    assert.deepEqual(manifest.parameters, box);
    assert.equal(await runnerPayloadSha256(decodeRunnerBase64(stl, 90000)),
      manifest.files.find(file => file.name === 'box.stl').sha256);
  });

test('Chromium submits dimensions and opens the verified CAD revision after refresh',
  { skip: !chromium, timeout: 45000 }, async () => {
    const { stl } = await renderOpenBox({ ...box, width: 90 });
    const names = ['studio_3d_preview.mjs', 'studio_3d_brief.mjs', 'studio_3d_preview_element.mjs', 'studio_3d_phone_stand.mjs', 'studio_3d_fdm.mjs', 'studio_3d_photo.mjs'];
    const assets = new Map(await Promise.all(names.map(async name =>
      [name, await readFile(new URL(`../../web/${name}`, import.meta.url), 'utf8')])));
    assets.set('index.html', '<!doctype html><button id="photo">Load synthetic photo</button><button id="side">Load side photo</button><button id="start">Start</button><button id="confirm">Confirm dimensions</button><button id="refresh">Refresh</button><button id="bed">Smaller bed</button><output id="state"></output><script type="module" src="fixture.mjs"></script>');
    assets.set('fixture.mjs', `
      // Chromium's intercepted test origin is HTTP, so supply a deterministic UUID.
      Object.defineProperty(crypto, 'randomUUID', { value: () => 'a1000000-0000-4000-8000-000000000001' });
      const json = data => ({ ok: true, json: async () => data });
      let revisionId;
      let saved = false;
      const projectId = 'web-project:1795000000000000';
      globalThis.fetch = async (path, options) => {
        const url = new URL(path, location.origin);
        if (url.pathname.endsWith('/job')) {
          const request = JSON.parse(options.body);
          if (request.projectId !== projectId) throw new Error('Bad project');
          if (request.action === 'resume') return json({ activeJob: null });
          if (request.action === 'start') {
            if (request.parameters.width !== 90 || request.parameters.wall !== 2 ||
                request.parameters.depth !== 60 || request.photoEstimates?.join() !== 'width,depth' || request.baseRevisionId !== null || revisionId) throw new Error('Bad job');
            revisionId = request.revisionId;
            return json({ status: 'submitted' });
          }
          if (request.action === 'select') return json({ activeRevisionId: revisionId });
          if (request.action !== 'collect' || request.revisionId !== revisionId) throw new Error('Bad ticket');
          saved = true;
          return json({ status: 'verified' });
        }
        if (url.searchParams.get('file') === 'history') {
          return json({ revisions: saved ? [{ revisionId, revisionNumber: 1, selected: true, parameters: { ...${JSON.stringify(box)}, width: 90 } }] : [] });
        }
        if (saved && url.searchParams.get('file') === 'stl' &&
            url.searchParams.get('revisionId') === revisionId) {
          return new Response(${JSON.stringify(stl.toString('ascii'))});
        }
        throw new Error('Unexpected request');
      };
      import './studio_3d_preview_element.mjs';
      const viewer = document.createElement('aivexus-stl-preview');
      viewer.setAttribute('project-id', projectId);
      document.body.append(viewer);
      const root = viewer.shadowRoot;
      const state = document.querySelector('#state');
      const status = root.querySelectorAll('output:not([data-photo-status])');
      const observer = new MutationObserver(() => {
        state.textContent = status[1].textContent.includes('90 × 60 × 30 mm')
          ? 'revision rendered' : status[0].textContent;
      });
      for (const output of status) observer.observe(output, { childList: true });
      const loadPhoto = (objectWidth, view) => {
        const panel = root.querySelector('[data-photo]');
        panel.open = true;
        const source = document.createElement('canvas');
        source.width = 220;
        source.height = 80;
        const ink = source.getContext('2d');
        ink.fillStyle = '#ddd';
        ink.fillRect(0, 0, 220, 80);
        ink.fillStyle = '#222';
        ink.fillRect(10, 10, 100, 5);
        ink.fillRect(10, 40, objectWidth, 20);
        const bytes = Uint8Array.from(atob(source.toDataURL('image/png').split(',')[1]), char => char.charCodeAt(0));
        const photo = panel.querySelector('[data-photo-file]');
        const marker = panel.querySelector('[data-photo-status]');
        const ready = new MutationObserver(() => {
          const image = panel.querySelector('canvas');
          if (image.hidden) return;
          ready.disconnect();
          const measure = panel.querySelector('[data-photo-reference]');
          measure.value = 50;
          measure.dispatchEvent(new Event('input'));
          image.style.width = '220px';
          const rect = image.getBoundingClientRect();
          for (const [x, y] of [[10, 12], [110, 12]]) {
            image.dispatchEvent(new MouseEvent('click', {
              clientX: rect.left + rect.width * x / image.width,
              clientY: rect.top + rect.height * y / image.height,
            }));
          }
          panel.querySelector('[data-photo-detect]').click();
          panel.querySelector('[data-photo-apply]').click();
          if (view === 'front') {
            const angle = panel.querySelector('[data-photo-view]');
            angle.value = 'side';
            angle.dispatchEvent(new Event('change'));
            if (!image.hidden || !panel.querySelector('[data-photo-apply]').disabled) {
              throw new Error('A front photo cannot supply a side measurement');
            }
          }
          state.textContent = root.querySelector('[data-estimate-note]').textContent;
        });
        ready.observe(marker, { childList: true });
        const selection = new DataTransfer();
        selection.items.add(new File([bytes], 'synthetic-' + view + '.png', { type: 'image/png' }));
        photo.files = selection.files;
        photo.dispatchEvent(new Event('change'));
      };
      document.querySelector('#photo').onclick = () => loadPhoto(180, 'front');
      document.querySelector('#side').onclick = () => loadPhoto(120, 'side');
      document.querySelector('#start').onclick = () => {
        const form = root.querySelector('form');
        if (!form.checkValidity()) throw new Error('Invalid CAD form fixture');
        // The verifier's CSP sandbox blocks native form submission. Exercise
        // the same event handler without permitting navigation or form posts.
        form.dispatchEvent(new SubmitEvent('submit', { cancelable: true }));
      };
      document.querySelector('#confirm').onclick = () => {
        for (const [axis, value] of Object.entries({ height: 30, wall: 2, floor: 3 })) {
          const field = root.querySelector('[name=' + axis + ']');
          field.value = value;
          field.dispatchEvent(new Event('input', { bubbles: true }));
        }
        const checkbox = root.querySelector('[data-photo-confirm]');
        if (checkbox.disabled) throw new Error('Cannot confirm complete photo dimensions');
        checkbox.checked = true;
      };
      document.querySelector('#refresh').onclick = () => root.querySelector('[data-refresh]').click();
      document.querySelector('#bed').onclick = () => {
        const panel = root.querySelector('[data-fdm]');
        if (panel.hidden) throw new Error('Missing printer checks');
        const width = panel.querySelector('[data-bed]');
        width.value = 60;
        width.dispatchEvent(new Event('input', { bubbles: true }));
        document.querySelector('#state').textContent = panel.querySelector('li').textContent;
      };
    `);
    const result = await createChromiumWebVerifier({ executable: chromium })({
      assets,
      checks: [
        { action: 'click', selector: '#photo' },
        { action: 'text', selector: '#state', value: 'larghezza: 90 mm (stima da foto)' },
        { action: 'click', selector: '#side' },
        { action: 'text', selector: '#state', value: 'larghezza: 90 mm (stima da foto) · profondità: 60 mm (stima da foto)' },
        { action: 'click', selector: '#start' },
        { action: 'text', selector: '#state', value: 'Completa e conferma le quote della fotografia.' },
        { action: 'click', selector: '#confirm' },
        { action: 'click', selector: '#start' },
        { action: 'text', selector: '#state', value: 'Generazione CAD in corso. Usa Aggiorna generazione per verificarne l’esito.' },
        { action: 'click', selector: '#refresh' },
        { action: 'text', selector: '#state', value: 'revision rendered' },
        { action: 'click', selector: '#bed' },
        { action: 'text', selector: '#state', value: 'La scatola supera il volume scelto.' },
      ],
    });
    assert.equal(result.status, 'passed', JSON.stringify(result));
  });

test('estimates only a calibrated visible segment from a synthetic photo fixture', () => {
  const points = [{ x: 10, y: 12 }, { x: 110, y: 12 }, { x: 20, y: 40 }, { x: 180, y: 40 }];
  assert.equal(estimatePhotoDimension(points, 50), 80);
  assert.equal(estimatePhotoDimension(points.slice(0, 3), 50), null);
  assert.equal(estimatePhotoDimension([points[0], points[0], ...points.slice(2)], 50), null);
  assert.equal(estimatePhotoDimension(points, 0), null);
});

test('finds the main image silhouette and requests the missing viewing angle', () => {
  const width = 30, height = 20;
  const data = new Uint8ClampedArray(width * height * 4).fill(255);
  for (let y = 6; y <= 15; y++) {
    for (let x = 4; x <= 24; x++) data.fill(20, (y * width + x) * 4, (y * width + x) * 4 + 3);
  }
  assert.deepEqual(detectPhotoSilhouette({ data, width, height }),
    { left: 4, top: 6, right: 24, bottom: 15, size: 210 });
  assert.equal(isRectangularPhotoSilhouette(detectPhotoSilhouette({ data, width, height })), true);
  assert.equal(isRectangularPhotoSilhouette({ left: 92, top: 61, right: 921, bottom: 801, size: 360645 }), false);
  data[0] = 0;
  assert.equal(detectPhotoSilhouette({ data, width, height }), null);
  assert.match(nextPhotoView(new Set(['width', 'height'])), /foto laterale/);
  assert.match(nextPhotoView(new Set(['width', 'height', 'depth'])), /foto superiore/);
});

test('estimates uniform walls only when a rectangular cavity is visible from above', () => {
  const width = 30, height = 30;
  const data = new Uint8ClampedArray(width * height * 4).fill(255);
  const draw = (start, end, color) => {
    for (let y = start; y < end; y++) {
      for (let x = start; x < end; x++) data.fill(color, (y * width + x) * 4, (y * width + x) * 4 + 3);
    }
  };
  draw(5, 25, 30);
  const image = { data, width, height };
  assert.equal(detectPhotoCavity(image, detectPhotoSilhouette(image)), null);
  draw(8, 22, 140);
  assert.deepEqual(detectPhotoCavity(image, detectPhotoSilhouette(image)), { wallPixels: 3 });
});

test('phone-stand pilot asks only missing Z Fold facts and never substitutes another model', async () => {
  const { qualifyPhoneStandBrief } = await import('../../scripts/web/studio_3d_phone_stand_brief.mjs');
  const brief = 'Crea un supporto per un telefono Samsung Z Fold';
  assert.deepEqual(qualifyPhoneStandBrief(brief), { state: 'clarify', fields: ['model', 'mode', 'cover'] });
  const a = qualifyPhoneStandBrief(brief + '7 chiuso senza cover');
  assert.equal(a.state, 'draft');
  assert.equal(a.mode, 'folded');
  assert.deepEqual(a.parameters, { width: 72.8, thickness: 8.9 });
  assert.match(a.source, /^https:\/\/www\.samsung\.com\//);
  assert.deepEqual(qualifyPhoneStandBrief(brief + '6 aperto con cover'), {
    state: 'clarify', fields: ['coverWidth', 'coverThickness'],
  });
  assert.equal(qualifyPhoneStandBrief(brief + '8 Ultra chiuso senza cover').state, 'unsupported_model');
  assert.equal(qualifyPhoneStandBrief(brief + '7 orizzontale').state, 'unsupported');
  assert.equal(qualifyPhoneStandBrief(brief + '7', { model: '6' }).state, 'clarify');
});

test('same CAD renderer makes measured, closed STLs for different folds and cover dimensions', async () => {
  const { qualifyPhoneStandBrief } = await import('../../scripts/web/studio_3d_phone_stand_brief.mjs');
  const { renderPhoneStand } = await import('../../scripts/web/studio_3d_phone_stand.mjs');
  const base = 'Crea un supporto per un Samsung Z Fold';
  const cases = [
    [base + '7 chiuso senza cover', {}, 80.8, 8.9],
    [base + '6 aperto senza cover', {}, 140.6, 5.6],
    [base + '7 chiuso con cover', { coverWidth: 75.5, coverThickness: 12.2 }, 83.5, 12.2],
  ];
  for (const [brief, answers, expectedWidth, originalThickness] of cases) {
    const draft = qualifyPhoneStandBrief(brief, answers);
    assert.equal(draft.state, 'draft');
    const { stl, verification } = await renderPhoneStand(draft.parameters);
    assert.equal(verification.supportWidth, expectedWidth);
    const { bounds } = readStudioStl(stl.toString('ascii'));
    assert.deepEqual(bounds, [[0, expectedWidth], [0, 86], [0, 66]]);
    assert.ok(verification.slot > originalThickness + 1.2);
  }
  await assert.rejects(() => renderPhoneStand({ width: '72; include <foo.scad>', thickness: 9 }));
});

test('Samsung live lookup matches header order, caches verified measurements and falls back explicitly', async () => {
  const { parseSamsungFoldComparison, createPhoneStandBriefResolver } =
    await import('../../scripts/web/studio_3d_phone_stand_samsung.mjs');
  const html = `<table>
    <tr><th>Specifications</th><th>Galaxy Z Fold6</th><th>Galaxy Z Fold7</th></tr>
    <tr><th>Dimensions when folded <b>(HxWxD)</b></th><td>153.5mm × 68.1mm × 12.1mm</td><td>158.4mm × 72.8mm × 9mm</td></tr>
    <tr><th>Dimensions when unfolded <b>(HxWxD)</b></th><td>153.5mm × 132.6mm × 5.6mm</td><td>158.4mm × 143.2mm × 4.2mm</td></tr>
    </table>`;
  assert.equal(parseSamsungFoldComparison(html)['7'][0][2], 9);
  assert.equal(parseSamsungFoldComparison(html + html), null);
  assert.equal(parseSamsungFoldComparison(html.replace('HxWxD', 'WxHxD')), null);
  assert.equal(parseSamsungFoldComparison(html.replace('72.8mm', '172.8mm')), null);
  let now = 1000000000;
  let calls = 0;
  const resolve = createPhoneStandBriefResolver({ now: () => now, fetchImpl: async (url, options) => {
    if (url === 'https://www.samsungmobilepress.com/media-assets/galaxy-z-fold7?tab=specs') {
      return new Response(null, { status: 404 });
    }
    assert.equal(url, 'https://www.samsung.com/uk/support/mobile-devices/galaxy-z-fold7-vs-galaxy-z-fold6-comparison/');
    assert.equal(options.redirect, 'error');
    assert.equal(options.headers.accept, 'text/html');
    assert.equal(Object.keys(options).sort().join(','), 'headers,redirect,signal');
    const page = ++calls === 1 ? html : '<html>Unavailable</html>';
    return new Response(page, { headers: { 'content-type': 'text/html; charset=utf-8' } });
  } });
  const rawBrief = 'Crea un supporto per un Samsung Z Fold';
  assert.equal((await resolve(rawBrief)).state, 'clarify');
  assert.equal(calls, 0);
  const knownBrief = rawBrief + '7 chiuso senza cover';
  const live = await resolve(knownBrief);
  assert.equal(live.parameters.thickness, 9);
  assert.equal(live.provenance.kind, 'live');
  const cached = await resolve(knownBrief);
  assert.equal(cached.provenance.kind, 'verified_cache');
  assert.equal(cached.provenance.checkedAt, live.provenance.checkedAt);
  assert.equal(calls, 1);
  now += 16 * 60 * 1000;
  const offline = await resolve(knownBrief);
  assert.equal(offline.parameters.thickness, 8.9);
  assert.equal(offline.provenance.kind, 'reference_catalog');
  assert.equal(calls, 2);
});

test('Samsung lookup limits the response body and discards malformed specifications', async () => {
  const { createPhoneStandBriefResolver } = await import('../../scripts/web/studio_3d_phone_stand_samsung.mjs');
  for (const fetchImpl of [
    async () => { throw Error('timeout'); },
    async () => new Response(new Uint8Array(800000), { headers: { 'content-type': 'text/html' } }),
    async () => new Response('hello', { headers: { 'content-type': 'application/json' } }),
  ]) {
    const resolve = createPhoneStandBriefResolver({ fetchImpl });
    assert.equal((await resolve('Supporto Z Fold6 chiuso senza custodia')).provenance.kind, 'reference_catalog');
  }
});

test('CAD discovers the official page for a model absent from its local catalogue', async () => {
  const { createPhoneStandBriefResolver, parseSamsungMobilePressModel } =
    await import('../../scripts/web/studio_3d_phone_stand_samsung.mjs');
  const { renderPhoneStand } = await import('../../scripts/web/studio_3d_phone_stand.mjs');
  const table = '<table><tr><th>Dimension &amp; Weight</th><th>Folded</th><td>67.1 x 154.9 x 13.4mm</td></tr>' +
    '<tr><th>Unfolded</th><td>129.9 x 154.9 x 6.1 mm</td></tr></table>';
  const safeData = JSON.stringify([1, table]).replace(/</g, '\\u003c');
  const html = '<h1>Galaxy Z Fold5</h1><script>self.__next_f.push(' + safeData + ')</script>';
  assert.equal(parseSamsungMobilePressModel(html, '6'), null);
  assert.equal(parseSamsungMobilePressModel(html.replace('Fold5</h1>', 'Fold5 Ultra</h1>'), '5'), null);
  const conflict = html + table.replace('13.4mm', '14.4mm');
  assert.equal(parseSamsungMobilePressModel(conflict, '5'), null);
  const requests = [];
  const resolver = createPhoneStandBriefResolver({ fetchImpl: async (url, opts) => {
    requests.push(url);
    assert.equal(opts.redirect, 'error');
    assert.equal(opts.body, undefined);
    assert.equal(opts.headers.authorization, undefined);
    return new Response(html, { headers: { 'content-type': 'text/html' } });
  } });
  assert.equal((await resolver('Un supporto per un Samsung Z Fold5')).state, 'clarify');
  assert.equal(requests.length, 0);
  const draft = await resolver('Un supporto per un Samsung Z Fold5 chiuso senza cover');
  assert.deepEqual(requests, ['https://www.samsungmobilepress.com/media-assets/galaxy-z-fold5?tab=specs']);
  assert.deepEqual(draft.parameters, { width: 67.1, thickness: 13.4 });
  assert.equal(draft.provenance.kind, 'live');
  const { verification } = await renderPhoneStand(draft.parameters);
  assert.equal(verification.supportWidth, 75.1);
  assert.equal((await resolver('Supporto Z Fold5 Ultra chiuso senza cover')).state, 'unsupported_model');
  const wrongPage = await resolver('Supporto Z Fold8 chiuso senza cover');
  assert.deepEqual(wrongPage, { state: 'clarify', reason: 'specs_unavailable', model: '8', fields: ['deviceWidth', 'deviceThickness'] });
  assert.equal(wrongPage.parameters, undefined);
});

test('no official dimensions: ask only for missing fit measurements and label them as measured', async () => {
  const { createPhoneStandBriefResolver } = await import('../../scripts/web/studio_3d_phone_stand_samsung.mjs');
  const { renderPhoneStand } = await import('../../scripts/web/studio_3d_phone_stand.mjs');
  const resolve = createPhoneStandBriefResolver({ fetchImpl: async () => new Response(null, { status: 404 }) });
  const description = 'Crea un supporto per un Samsung Z Fold5 chiuso senza cover';
  const withCover = 'Crea un supporto per un Samsung Z Fold5 aperto con cover';
  const partial = await resolve(description, { deviceWidth: 68 });
  assert.deepEqual(partial.fields, ['deviceThickness']);
  assert.deepEqual((await resolve(description, { deviceWidth: 1, deviceThickness: 13.4 })).fields, ['deviceWidth']);
  const bare = await resolve(description, { deviceWidth: 68, deviceThickness: 13.4 });
  assert.equal(bare.provenance.kind, 'user_measured');
  assert.equal(bare.mode, 'folded');
  assert.equal(bare.source, null);
  assert.deepEqual(bare.phoneMm, { width: 68, thickness: 13.4 });
  const clad = await resolve(withCover, { coverWidth: 134, deviceThickness: 12 });
  assert.deepEqual(clad.fields, ['coverThickness']);
  const measured = await resolve(withCover, { coverWidth: 134, coverThickness: 12 });
  assert.equal(measured.provenance.kind, 'user_measured');
  assert.equal(measured.mode, 'unfolded');
  assert.equal(measured.phoneMm, null);
  assert.deepEqual(measured.parameters, { width: 134, thickness: 12 });
  assert.equal((await renderPhoneStand(measured.parameters)).verification.supportWidth, 142);
});


test('Studio Fold exports a closed model with the same CAD volume and bounds', async () => {
  const { createPhoneStandStl } = await import('../../web/studio_3d_phone_stand.mjs');
  const { renderPhoneStand } = await import('../../scripts/web/studio_3d_phone_stand.mjs');
  const { verifyClosedCadMesh } = await import('../../scripts/web/studio_3d_open_box.mjs');
  const volume = faces => faces.reduce((sum, [[a,b,c],[d,e,f],[g,h,i]]) =>
    sum + (a*(e*i-f*h) + b*(f*g-d*i) + c*(d*h-e*g)) / 6, 0);
  for (const parameters of [{width:50,thickness:3},{width:72.8,thickness:8.9},{width:185,thickness:30}]) {
    const local = readStudioStl(createPhoneStandStl(parameters));
    const rendered = readStudioStl((await renderPhoneStand(parameters)).stl.toString('ascii'));
    verifyClosedCadMesh(local.faces.flat());
    assert.deepEqual(local.bounds, rendered.bounds);
    assert.ok(volume(local.faces) > 0);
    assert.ok(Math.abs(volume(local.faces) - volume(rendered.faces)) / volume(rendered.faces) < 0.0001);
  }
});

test('Chromium Studio owner pilot asks for missing facts and offers the verified STL',
  { skip: !chromium, timeout: 45000 }, async () => {
    const names = ['studio_3d_preview.mjs', 'studio_3d_brief.mjs', 'studio_3d_preview_element.mjs',
      'studio_3d_fdm.mjs', 'studio_3d_photo.mjs', 'studio_3d_phone_stand.mjs'];
    // Deployment replay uses the completed Flutter output, not source copies.
    // This catches missing .mjs assets or a dropped Flutter↔CAD bridge before upload.
    const buildRoot = process.env.AIVEXUS_CAD_STATIC_DIR;
    if (buildRoot) {
      const index = await readFile(resolve(buildRoot, 'index.html'), 'utf8');
      assert.match(index, /<script\s+type="module"\s+src="studio_3d_preview_element\.mjs"\s*><\/script>/i,
        'Packaged index.html does not load the Studio CAD element');
      const dart = await readFile(resolve(buildRoot, 'main.dart.js'), 'utf8');
      for (const token of ['aivexus-stl-preview', 'project-id', 'project-description']) {
        assert.ok(dart.includes(token), `Packaged Flutter CAD bridge is missing ${token}`);
      }
    }
    const assets = new Map(await Promise.all(names.map(async name => [
      name, await readFile(buildRoot ? resolve(buildRoot, name)
        : new URL(`../../web/${name}`, import.meta.url), 'utf8'),
    ])));
    assets.set('studio_3d_phone_stand_brief.mjs', await readFile(new URL('../../scripts/web/studio_3d_phone_stand_brief.mjs', import.meta.url), 'utf8'));
    assets.set('index.html', '<!doctype html><button id="submit">Start</button><button id="answer">Answer</button><button id="alternate">Alternatives</button><button id="choose-alternate">Choose alternate</button><button id="french">French</button><output id="fr-result"></output><output id="result"></output><script type="module" src="fixture.mjs"></script>');
    assets.set('fixture.mjs', `
      import './studio_3d_preview_element.mjs';
      import { qualifyPhoneStandBrief } from './studio_3d_phone_stand_brief.mjs';
      globalThis.fetch = async (path, opts) => {
        const {action, answers, description} = opts?.body ? JSON.parse(opts.body) : {};
        let json = {revisions: [], activeJob: null};
        if (action === 'phone_stand_capability') json = {enabled: true};
        if (action === 'phone_stand_brief') {
          if (description.includes(' o ') || description.includes('coque')) json = {draft:qualifyPhoneStandBrief(description, answers)};
          else if (!answers.model) json = {draft:{state:'clarify', fields:['model','mode','cover']}};
          else if (answers.model === '7' && answers.mode === 'folded' && answers.cover === false)
            json = {draft:{state:'draft', title:'Galaxy Z Fold7', mode:'folded', parameters:{width:72.8,thickness:8.9},
              provenance:{kind:'live'},source:'https://www.samsungmobilepress.com/media-assets/galaxy-z-fold7?tab=specs'}};
          else throw new Error('Bad question mapping');
        }
        return {ok:true, json:async () => json};
      };
      const viewer = document.createElement('aivexus-stl-preview');
      viewer.setAttribute('project-id', 'web-project:1795000000000000');
      viewer.setAttribute('project-lang', 'it');
      viewer.setAttribute('project-description', 'Crea un supporto per un Samsung Z Fold');
      document.body.append(viewer);
      const panel = viewer.shadowRoot.querySelector('[data-phone-stand-pilot]');
      const out = document.querySelector('#result');
      const submitPilot = () => {
        const form = panel.querySelector('form');
        if (!form.checkValidity()) throw new Error('Invalid Fold form fixture');
        // CSP deliberately blocks native form submission in this verifier.
        // Validate the real form above and require that the handler cancels navigation.
        if (form.dispatchEvent(new SubmitEvent('submit', { cancelable: true }))) {
          throw new Error('Fold submit handler did not cancel navigation');
        }
      };
      document.querySelector('#submit').onclick = submitPilot;
      document.querySelector('#answer').onclick = () => {
        const [model, mode, cover] = panel.querySelectorAll('input, select');
        model.value = '7'; mode.value = 'folded'; cover.value = 'false';
        submitPilot();
      };
      document.querySelector('#alternate').onclick = () => {
        const description = panel.querySelector('textarea');
        description.value = 'Crea un supporto Z Fold6 o Z Fold7, chiuso senza cover';
        description.dispatchEvent(new Event('input'));
        submitPilot();
      };
      document.querySelector('#choose-alternate').onclick = () => {
        const model = panel.querySelector('select');
        if ([...model.options].map(x => x.value).join(',') !== ',6,7')
          throw new Error('Named alternatives were not provided');
        model.value = '6';
        submitPilot();
      };
      const french = document.createElement('aivexus-stl-preview');
      french.setAttribute('project-id', 'web-project:1795000000000001');
      french.setAttribute('project-lang', 'fr');
      french.setAttribute('project-description', 'Crée un support pour Galaxy Z Fold7 déplié, sans coque.');
      document.body.append(french);
      const frPanel = french.shadowRoot.querySelector('[data-phone-stand-pilot]');
      document.querySelector('#french').onclick = () => {
        const form = frPanel.querySelector('form');
        if (!form.checkValidity() || form.dispatchEvent(new SubmitEvent('submit', { cancelable: true })))
          throw new Error('French project form is not initialized');
      };
      new MutationObserver(() => {
        if (frPanel.querySelector('a[download]') && frPanel.querySelector('canvas') &&
            !frPanel.querySelector('input, select') && frPanel.textContent.includes('Déplié') &&
            frPanel.textContent.includes('143.2 × 4.2 mm')) {
          document.querySelector('#fr-result').textContent = 'French Fold7 produced STL without questions';
        }
      }).observe(frPanel, {childList:true, subtree:true});
      new MutationObserver(() => {
        if (panel.querySelectorAll('select').length === 1 && !panel.querySelector('input'))
          out.textContent = 'Asked which model only';
        if (!out.textContent && panel.querySelector('form')) out.textContent = 'Pilot enabled';
        if (panel.querySelector('input') && panel.querySelectorAll('select').length === 2) out.textContent = 'Asked 3 facts';
        const download = panel.querySelector('a[download]');
        const source = panel.querySelector('a[target="_blank"]');
        if (download && source && panel.querySelector('canvas') && panel.textContent.includes('80.8 × 86 × 66 mm')) {
          out.textContent = 'Fold preview and STL ready';
        }
        if (download && panel.textContent.includes('76.1 × 86 × 66 mm'))
          out.textContent = 'Explicit Fold6 choice produced STL';
      }).observe(panel, {childList:true, subtree:true});
    `);
    const result = await createChromiumWebVerifier({ executable: chromium })({
      assets,
      checks: [
        { action: 'text', selector: '#result', value: 'Pilot enabled' },
        { action: 'click', selector: '#submit' },
        { action: 'text', selector: '#result', value: 'Asked 3 facts' },
        { action: 'click', selector: '#answer' },
        { action: 'text', selector: '#result', value: 'Fold preview and STL ready' },
        { action: 'click', selector: '#alternate' },
        { action: 'text', selector: '#result', value: 'Asked which model only' },
        { action: 'click', selector: '#choose-alternate' },
        { action: 'text', selector: '#result', value: 'Explicit Fold6 choice produced STL' },
        { action: 'click', selector: '#french' },
        { action: 'text', selector: '#fr-result', value: 'French Fold7 produced STL without questions' },
      ],
    });
    assert.equal(result.status, 'passed', JSON.stringify(result));
  });

test('Fold alternatives resolve to the explicitly selected model', async () => {
  const { qualifyPhoneStandBrief } = await import('../../scripts/web/studio_3d_phone_stand_brief.mjs');
  const description = 'Crea un supporto Z Fold6 o Z Fold7, chiuso senza cover';
  const ask = { state: 'clarify', fields: ['model'], models: ['6', '7'] };
  assert.deepEqual(qualifyPhoneStandBrief(description), ask);
  assert.deepEqual(qualifyPhoneStandBrief(description, { model: '8' }), ask);
  const six = qualifyPhoneStandBrief(description, { model: '6' });
  assert.equal(six.state, 'draft');
  assert.deepEqual(six.parameters, { width: 68.1, thickness: 12.1 });
  const seven = qualifyPhoneStandBrief(description, { model: 'Z Fold7' });
  assert.equal(seven.state, 'draft');
  assert.deepEqual(seven.parameters, { width: 72.8, thickness: 8.9 });
  assert.deepEqual(qualifyPhoneStandBrief('Supporto Z Fold7 o Z Fold8 Ultra chiuso senza cover'),
    { state: 'clarify', fields: ['model'], models: ['7'] });
  assert.equal(qualifyPhoneStandBrief('Supporto Z Fold7 chiuso senza cover',
    { model: '6' }).reason, 'model_conflict');
});

test('Fold brief understands French words ending in an accented letter', async () => {
  const { qualifyPhoneStandBrief } = await import('../../scripts/web/studio_3d_phone_stand_brief.mjs');
  const folded = qualifyPhoneStandBrief('Crée un support pour Galaxy Z Fold7 plié, sans coque.');
  assert.equal(folded.mode, 'folded');
  assert.deepEqual(folded.parameters, { width: 72.8, thickness: 8.9 });
  const unfolded = qualifyPhoneStandBrief('Un support Galaxy Z Fold7 sans coque, en mode déplié'.normalize('NFD'));
  assert.equal(unfolded.mode, 'unfolded');
  assert.deepEqual(unfolded.parameters, { width: 143.2, thickness: 4.2 });
  const withCover = qualifyPhoneStandBrief('Support pour Galaxy Z Fold7, en position dépliée, avec une coque');
  assert.deepEqual(withCover, { state: 'clarify', fields: ['coverWidth', 'coverThickness'] });
  for (const word of ['plié ou déplié', 'replié', 'dépliéX']) {
    assert.deepEqual(qualifyPhoneStandBrief(`Support Galaxy Z Fold7 ${word}, sans coque`),
      { state: 'clarify', fields: ['mode'] });
  }
});

test('Chromium Studio owner pilot menus follow the site language instead of the browser',
  { skip: !chromium, timeout: 45000 }, async () => {
    const names = ['studio_3d_preview.mjs', 'studio_3d_brief.mjs', 'studio_3d_preview_element.mjs',
      'studio_3d_phone_stand.mjs', 'studio_3d_fdm.mjs', 'studio_3d_photo.mjs'];
    const assets = new Map(await Promise.all(names.map(async name =>
      [name, await readFile(new URL(`../../web/${name}`, import.meta.url), 'utf8')])));
    assets.set('index.html', '<!doctype html><html lang="it"><output id="result"></output><script type="module" src="locale.mjs"></script>');
    assets.set('locale.mjs', `
      import './studio_3d_preview_element.mjs';
      globalThis.fetch = async () => ({ ok: true, json: async () => ({ revisions: [], activeJob: null }) });
      for (const language of ['fr', 'it']) {
        const viewer = document.createElement('aivexus-stl-preview');
        viewer.setAttribute('project-id', 'web-project:1795000000000000');
        viewer.setAttribute('project-lang', language);
        document.body.append(viewer);
        const root = viewer.shadowRoot;
        const expectations = language === 'fr'
          ? ['Boîte ouverte · dimensions en mm', 'Mesure d’après une photographie', 'Tracer un contour et lui donner de l’épaisseur', 'Contrôles d’impression FDM', 'Utilisez une photo de face pour la largeur et la hauteur.']
          : ['Scatola aperta · misure in mm', 'Stima da fotografia', 'Traccia ed estrudi una sagoma', 'Controlli di stampa FDM', 'Usa una foto frontale per larghezza e altezza.'];
        if (root.querySelector('section').lang !== language) throw Error('Language was not propagated');
        const content = root.querySelector('section').textContent;
        for (const text of expectations) {
          if (!content.includes(text)) throw Error('Missing essential localized text: ' + text);
        }
        if (language === 'fr' && root.querySelector('canvas').getAttribute('aria-label') !== 'Aperçu 3D') {
          throw Error('Viewer accessibility text remains Italian');
        }
        viewer.remove();
      }
      document.querySelector('#result').textContent = 'FR and IT menus passed';
    `);
    const result = await createChromiumWebVerifier({ executable: chromium })({
      assets,
      checks: [{ action: 'text', selector: '#result', value: 'FR and IT menus passed' }],
    });
    assert.equal(result.status, 'passed', JSON.stringify(result));
  });
test('uses catalog data only for matching inventory numbers and isolates uneven backgrounds', () => {
  const {accession,height} = projectPhotoInfo('Getty 84.AB.671 altezza 33,1 cm');
  assert.equal(accession, '84.AB.671');
  assert.equal(height, 331);
  const page = (view,code,cm) => ({
    title: 'File:Figure, ' + view + ' - Museum (' + code + ').jpg',
    imageinfo:[{thumburl:'https://upload.wikimedia.org/wikipedia/commons/' + view,
      metadata:[{name:'ImageDescription', value:'Bronze; ' + cm + ' cm; Museum'}]}],
  });
  const result = catalogViews([page('front',accession,33.1),page('right side','88.B.8',42)], accession);
  assert.equal(result.height,331);
  assert.equal(result.side,undefined);
  assert.equal(catalogViews([page('front',accession,33.1),page('right side',accession,42)],accession).height,null);
  const data = new Uint8ClampedArray(64*64*4);
  for (let y=0;y<64;y++) for (let x=0;x<64;x++) {
    const v = x>=20 && x<44 && y>=5 && y<59 ? 10 : 120+x+y;
    data.set([v,v,v,255], (64*y+x)*4);
  }
  const front = photoMask({width:64,height:64,data});
  assert.equal(front.w,24);
  assert.equal(front.h,54);
  const stl = reconstructPhotoVolume({front,side:front},[24,24,54]);
  const original = stl.slice(0);
  assert.equal(thinPhotoWalls(stl,0.4).thin,0);
  assert.equal(reinforcePhotoStl(stl,0.4).copy,undefined);
  assert.ok(thinPhotoWalls(stl,0.4,0.01).thin>0);
  assert.deepEqual(stl,original);
  assert.deepEqual(readStudioStl(stl,true).bounds,[[0,24],[0,24],[0,54]]);
});

test('adding a missing side preserves the first upload and refuses conflicting labels', () => {
  const front = {name:'roma-front.jpg'}, right = {name:'roma-right_side.jpg'};
  const first = classifyPhotoSet([front]);
  assert.deepEqual(classifyPhotoSet([right], first), {front, right});
  assert.deepEqual(classifyPhotoSet([{name:'IMG_02.jpg'}], first), {front, side:{name:'IMG_02.jpg'}});
  assert.throws(() => classifyPhotoSet([front], first), /stessa vista/);
  assert.deepEqual(first, {front});
});

test('recognizes a public museum title, rejects ambiguity and avoids treating width as height', () => {
  const title = museumTitle('Riproduci la statuetta da fotografia del Getty Museum, Roma o Virtus, altezza originale 331 mm.');
  assert.equal(title, 'Roma or Virtus');
  assert.equal(museumTitle('riproduci il mio ritratto'), '');
  assert.equal(projectPhotoInfo('larghezza 150 mm').height, null);
  const object = id => ({title:'File:Statuette of Roma or Virtus, front - Getty Museum (' + id + ').jpg'});
  assert.equal(resolveCatalogTitle([object('84.AB.671')],title),'84.AB.671');
  assert.throws(() => resolveCatalogTitle([object('84.AB.671'),object('85.AB.672')],title), /Più opere/);
});


// A neutral tetrahedron with outward oriented faces. Omitting its ground
// face leaves the positive volume integral unchanged, proving the old fit
// report alone did not establish a closed surface.
function topologyFixture(faces) {
  const source = new ArrayBuffer(84 + 50*faces.length), view = new DataView(source);
  view.setUint32(80, faces.length, true);
  faces.forEach((face,i) => face.flat().forEach((value,k) => view.setFloat32(96+50*i+4*k,value,true)));
  return source;
}
const tetraA = [0,0,0], tetraB = [1,0,0], tetraC = [0,1,0], tetraD = [0,0,1];
const tetraFaces = [[tetraA,tetraC,tetraB],[tetraA,tetraB,tetraD],
  [tetraA,tetraD,tetraC],[tetraB,tetraC,tetraD]];

test('local binary topology: closed oriented tetrahedron, original bytes unchanged', () => {
  const source = topologyFixture(tetraFaces), before = new Uint8Array(source.slice(0));
  assert.deepEqual(inspectPhotoStlTopology(source), {
    triangles:4, openEdges:0, nonManifoldEdges:0, inconsistentEdges:0,
    degenerateFaces:0, edgeCheckPassed:true,
  });
  assert.deepEqual(new Uint8Array(source),before);
});

test('positive volume is not a closed surface: missing base detected independently', () => {
  const source = topologyFixture(tetraFaces.slice(1));
  assert.ok(fitPhotoStl(source,[10,10,10]).volume>0);
  const report = inspectPhotoStlTopology(source);
  assert.equal(report.openEdges,3);
  assert.equal(report.edgeCheckPassed,false);
});

test('local binary topology detects non-manifold edge, inconsistent winding and degenerate faces', () => {
  const duplicate = inspectPhotoStlTopology(topologyFixture([...tetraFaces,tetraFaces[0]]));
  assert.equal(duplicate.nonManifoldEdges,3);
  assert.equal(duplicate.edgeCheckPassed,false);
  const reversed = inspectPhotoStlTopology(topologyFixture([
    [...tetraFaces[0]].reverse(), ...tetraFaces.slice(1),
  ]));
  assert.equal(reversed.inconsistentEdges,3);
  assert.equal(reversed.edgeCheckPassed,false);
  const degenerate = inspectPhotoStlTopology(topologyFixture([
    ...tetraFaces, [tetraA,tetraB,[2,0,0]],
  ]));
  assert.equal(degenerate.degenerateFaces,1);
  assert.equal(degenerate.edgeCheckPassed,false);
});

test('local binary topology rejects malformed size and nonfinite coordinates', () => {
  const source = topologyFixture(tetraFaces);
  assert.throws(() => inspectPhotoStlTopology(source.slice(0,-1)), /STL/);
  assert.throws(() => inspectPhotoStlTopology(new ArrayBuffer(12)), /STL/);
  assert.throws(() => inspectPhotoStlTopology(topologyFixture([])), /STL/);
  const excessive = new ArrayBuffer(84);
  new DataView(excessive).setUint32(80,300001,true);
  assert.throws(() => inspectPhotoStlTopology(excessive), /STL/);
  new DataView(source).setFloat32(96,Infinity,true);
  assert.throws(() => inspectPhotoStlTopology(source), /Vertice/);
});

test('rejects a soft grey cast shadow, cross-checks the opposite view and preserves the original STL', () => {
  const data = new Uint8ClampedArray(80*100*4);
  for (let y=0;y<100;y++) for (let x=0;x<80;x++) {
    const v = x>5 && x<65 && y>65 && y<90 ? 110 : 180;
    data.set(x>=20 && x<60 && y>=10 && y<80 ? [156,125,70,255] : [v,v,v,255], (80*y+x)*4);
  }
  const front = photoMask({width:80,height:100,data});
  assert.equal(front.w,40);
  assert.equal(front.h,70);
  const side = combinePhotoMasks(front,front);
  const stl = reconstructPhotoVolume({front,side,rounded:true},[40,40,70]);
  const fit = fitPhotoStl(stl,[120,120,50]);
  assert.ok(fit.volume > 0);
  assert.equal(inspectPhotoStlTopology(stl).edgeCheckPassed,true);
  const based = reconstructPhotoVolume({front,side,rounded:true,plinth:true},[40,40,70]);
  const withBase = fitPhotoStl(based,[120,120,50]);
  assert.ok(withBase.contact > 0);
  assert.equal(withBase.size[2],70);
  assert.equal(readStudioStl(fit.copy,true).bounds[2][1],49);
  assert.equal(readStudioStl(stl,true).bounds[2][1],70);
  assert.equal(fitPhotoStl(stl,[120,120,120]).copy,null);
});

test('personal photo batch uses view labels and calibrates from one actual dimension', () => {
  const files = ['retro.jpg','frontale.png','sinistra.webp','alto.jpg','destra.jpg'].map(name => ({name}));
  const views = classifyPhotoSet(files);
  assert.equal(views.front,files[1]);
  assert.equal(views.top,files[3]);
  assert.equal(views.back,files[0]);
  assert.equal(views.right,files[4]);
  assert.equal(views.left,files[2]);
  assert.throws(() => classifyPhotoSet([files[0], files[0]]), /stessa vista/);
  const two = classifyPhotoSet([{name:'IMG_01.jpg'},{name:'IMG_02.jpg'}]);
  assert.equal(two.side.name,'IMG_02.jpg');
  const profiles = {front:{mask:[],w:50,h:100},side:{mask:[],w:40,h:100}};
  assert.deepEqual(localPhotoScale(profiles,photoDimensions('larghezza 6 cm')).dimensions,[60,48,120]);
  assert.deepEqual(localPhotoScale(profiles,photoDimensions('oggetto da foto')),{dimensions:[50,40,100],nominal:true});
  assert.deepEqual(photoDimensions('8 × 6 × 4 cm'),[80,60,40]);
  const top = {w:5,h:4,mask:new Uint8Array(20).fill(1)};
  const front = {w:5,h:10,mask:new Uint8Array(50).fill(1)};
  const pair = {front,top};
  assert.deepEqual(localPhotoScale(pair,[null,null,120]).dimensions,[60,48,120]);
  assert.deepEqual(readStudioStl(reconstructPhotoVolume(pair,[60,48,120]),true).bounds,[[0,60],[0,48],[0,120]]);
  const centered = revolutionProfile({w:5,h:2,mask:Uint8Array.of(1,1,1,0,0,0,1,1,1,1)});
  assert.deepEqual([...centered.mask],[0,1,1,1,0,1,1,1,1,0]);
});

test('Chromium Studio owner pilot prepares private local photos and creates STL only after explicit confirmation',
  { skip: !chromium, timeout: 45000 }, async () => {
    const names = ['studio_3d_preview.mjs','studio_3d_preview_element.mjs','studio_3d_phone_stand.mjs',
      'studio_3d_fdm.mjs','studio_3d_photo.mjs'];
    const buildRoot = process.env.AIVEXUS_CAD_STATIC_DIR;
    if (buildRoot) {
      const dart = await readFile(resolve(buildRoot, 'main.dart.js'), 'utf8');
      for (const token of ['web_cad_from_description','web_cad_from_photo']) {
        assert.ok(dart.includes(token), 'Missing packaged 3D source choice: ' + token);
      }
    }
    const assets = new Map(await Promise.all(names.map(async name =>
      [name,await readFile(buildRoot ? resolve(buildRoot,name)
        : new URL('../../web/'+name,import.meta.url),'utf8')])));
    assets.set('index.html','<!doctype html><button id="pick-one">Fronte</button><button id="pick-both">Due foto</button><button id="measure">Misura</button><button id="generate">Conferma</button><output id="result"></output><script type="module" src="fixture.mjs"></script>');
    assets.set('fixture.mjs',`
      import { supportArchive } from './studio_3d_preview_element.mjs';
      import { readStudioStl } from './studio_3d_preview.mjs';
      let external = 0, phonePilot = 0;
      globalThis.fetch = async (url, opts) => {
        if (!String(url).startsWith('/api/cantiere/cad/')) external++;
        if (opts?.body && JSON.parse(opts.body).action === 'phone_stand_capability') phonePilot++;
        return Response.json({revisions:[],activeJob:null});
      };
      const blobs = new Map();
      const createUrl = URL.createObjectURL.bind(URL);
      URL.createObjectURL = blob => {
        const url = createUrl(blob);
        blobs.set(url,blob);
        return url;
      };
      const viewer = document.createElement('aivexus-stl-preview');
      viewer.setAttribute('project-id','web-project:1795000000000000');
      viewer.setAttribute('project-description','Da foto: oggetto personale');
      viewer.setAttribute('project-lang','it');
      document.body.append(viewer);
      const root=viewer.shadowRoot, pick=root.querySelector('[data-batch]');
      const preset=root.querySelector('[data-support-preset]');
      const ini=await blobs.get(preset.href).text();
      // The large mesh fallback must package the model and the same profile.
      const probe=new Uint8Array([0,1,2,254,255]);
      const zip=new Uint8Array(await supportArchive(probe.buffer).arrayBuffer());
      const view=new DataView(zip.buffer);
      const end=zip.length-22;
      const directory=view.getUint32(end+16,true);
      const entry=directory+46+view.getUint16(directory+28,true);
      const offset=view.getUint32(entry+42,true);
      const start=offset+30+view.getUint16(offset+26,true);
      if(view.getUint16(end+10,true)!==2 || view.getUint32(entry,true)!==0x02014b50 ||
          new TextDecoder().decode(zip.slice(offset+30,start))!=='studio-3d.stl' ||
          !probe.every((byte,j)=>zip[start+j]===byte) || start+probe.length!==directory)
        throw Error('Incomplete STL and profile bundle');
      if (!preset.download.endsWith('.zip') || !ini.startsWith('PK') || !ini.includes('supporti-automatici.ini') || !ini.includes('support_material = 1\\n') ||
          !ini.includes('support_material_auto = 1\\n')) throw Error('Missing automatic supports profile');
      const generate=root.querySelector('[data-auto-generate]');
      const link=root.querySelector('[data-profile-download]');
      const out=document.querySelector('#result');
      if (!root.querySelector('[data-photo]').open ||
          !root.querySelector('[data-auto-photo]').open ||
          !root.querySelector('[data-phone-stand-pilot]').hidden ||
          !generate.disabled || !link.hidden) throw new Error('Photo entry is not ready');
      const files = [];
      for (const [name,w] of [['fronte.png',60],['lato.png',40]]) {
        const c = document.createElement('canvas');
        c.width=120;c.height=160;
        const ctx=c.getContext('2d');
        ctx.fillStyle='white';ctx.fillRect(0,0,120,160);
        ctx.fillStyle='black';ctx.fillRect(20,20,w,120);
        ctx.fillStyle='white';ctx.fillRect(20,20,10,30);
        const bytes=Uint8Array.from(atob(c.toDataURL().split(',')[1]),ch=>ch.charCodeAt(0));
        files.push(new File([bytes],name,{type:'image/png'}));
      }
      function select(count) {
        const selection = new DataTransfer();
        selection.items.add(files[count-1]);
        const field = count===1 ? pick : root.querySelector('[data-add-views]');
        field.files=selection.files;
        field.dispatchEvent(new Event('change'));
      }
      const status = root.querySelector('[data-auto-status]');
      new MutationObserver(async ()=>{
        if (external || phonePilot) throw Error('Private photo entered an external or Fold route');
        const text = status.textContent;
        if (text.includes('foto laterale') && generate.disabled && link.hidden)
          out.textContent='Other view requested, no STL';
        if (text.includes('almeno una misura reale') && generate.disabled && link.hidden)
          out.textContent='Real scale requested, no STL';
        if (text.includes('60 × 40 × 120 mm') && text.includes('conferma') && !generate.disabled && link.hidden)
          out.textContent='Review 60 x 40 x 120, no STL';
        if (text.includes('STL pronto') && !link.hidden && link.download === 'volume-da-foto.stl') {
          const blob = blobs.get(link.href);
          if (!blob) throw Error('Missing downloadable STL bytes');
          const {bounds,faces}=readStudioStl(await blob.arrayBuffer(),true);
          if (JSON.stringify(bounds)!=='[[0,60],[0,40],[0,120]]') throw Error('Wrong actual STL bounds');
          const edges=new Map();
          for (const face of faces) for (let i=0;i<3;i++) {
            const a=face[i].join(','),b=face[(i+1)%3].join(',');
            const reverse=b+'|'+a;
            if (!edges.delete(reverse)) {
              const key=a+'|'+b;
              if (edges.has(key)) throw Error('Repeated STL edge');
              edges.set(key,true);
            }
          }
          if (edges.size) throw Error('Open STL surface');
          const report=root.querySelector('[data-fdm] ul').textContent;
          if (!report.includes('Controllo dei bordi superato') || !report.includes('0 bordi aperti') ||
              !report.includes('Spessori minimi, vertici non-manifold e autointersezioni non verificati'))
            throw Error('Print report missing exact topology and limitations');
          const height=root.querySelector('[data-height]');
          height.value='119';
          height.dispatchEvent(new Event('input'));
          if (!generate.disabled || !link.hidden || link.hasAttribute('href') ||
              !root.querySelector('[data-fdm]').hidden) throw Error('Stale STL after scale change');
          out.textContent='Closed STL ready, no external request';
        }
      }).observe(status,{childList:true});
      document.querySelector('#pick-one').onclick=()=>select(1);
      document.querySelector('#pick-both').onclick=()=>select(2);
      document.querySelector('#measure').onclick=()=>{
        const width=root.querySelector('[data-width]');
        width.value=60;
        width.dispatchEvent(new Event('input'));
        width.dispatchEvent(new Event('change'));
      };
      document.querySelector('#generate').onclick=()=>generate.click();
    `);
    const result = await createChromiumWebVerifier({executable:chromium})({assets,checks:[
      {action:'click',selector:'#pick-one'},
      ...Array(12).fill({action:'text',selector:'#pick-one',value:'Fronte'}),
      {action:'text',selector:'#result',value:'Other view requested, no STL'},
      {action:'click',selector:'#pick-both'},
      ...Array(12).fill({action:'text',selector:'#pick-both',value:'Due foto'}),
      {action:'text',selector:'#result',value:'Real scale requested, no STL'},
      {action:'click',selector:'#measure'},
      ...Array(12).fill({action:'text',selector:'#measure',value:'Misura'}),
      {action:'text',selector:'#result',value:'Review 60 x 40 x 120, no STL'},
      {action:'click',selector:'#generate'},
      ...Array(20).fill({action:'text',selector:'#generate',value:'Conferma'}),
      {action:'text',selector:'#result',value:'Closed STL ready, no external request'},
    ]});
    assert.equal(result.status,'passed',JSON.stringify(result));
  });

test('Chromium Studio owner pilot looks up only a confirmed public inventory and lets the user edit its height',
  { skip: !chromium, timeout: 45000 }, async () => {
    const names = ['studio_3d_preview.mjs','studio_3d_preview_element.mjs','studio_3d_phone_stand.mjs',
      'studio_3d_fdm.mjs','studio_3d_photo.mjs'];
    const buildRoot = process.env.AIVEXUS_CAD_STATIC_DIR;
    const assets = new Map(await Promise.all(names.map(async name =>
      [name,await readFile(buildRoot ? resolve(buildRoot,name)
        : new URL('../../web/'+name,import.meta.url),'utf8')])));
    assets.set('index.html','<!doctype html><button id="before">Control</button><button id="search">Search</button><button id="edit">Edit height</button><button id="generate">Confirm</button><output id="result"></output><script type="module" src="fixture.mjs"></script>');
    assets.set('fixture.mjs',`
      import './studio_3d_preview_element.mjs';
      const inventory='84.AB.671', calls=[];
      const images = new Map();
      const pages = [];
      for (const [view,w] of [['front',60],['right side',40]]) {
        const c = document.createElement('canvas');
        c.width=120;c.height=160;
        const ctx=c.getContext('2d');
        ctx.fillStyle='white';ctx.fillRect(0,0,120,160);
        ctx.fillStyle='black';ctx.fillRect(20,20,w,120);
        const bytes=Uint8Array.from(atob(c.toDataURL().split(',')[1]),ch=>ch.charCodeAt(0));
        const address='https://upload.wikimedia.org/wikipedia/commons/'+view.replace(' ','-')+'.png';
        images.set(address,bytes);
        pages.push({title:'File:Public object, '+view+' - Getty Museum ('+inventory+').jpg',
          imageinfo:[{thumburl:address,metadata:[{name:'ImageDescription',value:'Bronze; 33.1 cm; Museum'}]}]});
      }
      globalThis.fetch = async (url, opts) => {
        if (String(url).startsWith('/api/cantiere/cad/')) return Response.json({revisions:[],activeJob:null});
        const parsed=new URL(url);
        if (opts.credentials!=='omit' || opts.referrerPolicy!=='no-referrer' ||
            opts.body || String(url).includes('PRIVATE_DETAIL_NOT_SENT'))
          throw Error('Public lookup transferred private data');
        calls.push(String(url));
        if (parsed.hostname==='commons.wikimedia.org') {
          if (parsed.searchParams.get('gsrsearch')!=='intitle:"'+inventory+'"')
            throw Error('Unexpected public lookup query');
          return Response.json({query:{pages}});
        }
        if (images.has(String(url)))
          return new Response(images.get(String(url)),{headers:{'content-type':'image/png'}});
        throw Error('Unexpected lookup host');
      };
      const viewer=document.createElement('aivexus-stl-preview');
      viewer.setAttribute('project-id','web-project:1795000000000000');
      viewer.setAttribute('project-description','Da foto: Getty Museum '+inventory+' PRIVATE_DETAIL_NOT_SENT');
      document.body.append(viewer);
      const root=viewer.shadowRoot, run=root.querySelector('[data-auto-analyze]');
      const generate=root.querySelector('[data-auto-generate]');
      const height=root.querySelector('[data-height]');
      const link=root.querySelector('[data-profile-download]');
      const status=root.querySelector('[data-auto-status]');
      const out=document.querySelector('#result');
      document.querySelector('#before').onclick=()=>{
        if (calls.length || !generate.disabled || !link.hidden) throw Error('Lookup started without confirmation');
        out.textContent='No lookup or STL on opening';
      };
      document.querySelector('#search').onclick=()=>run.click();
      document.querySelector('#edit').onclick=()=>{
        height.value=330;
        height.dispatchEvent(new Event('input'));
        height.dispatchEvent(new Event('change'));
        if (!generate.disabled || !link.hidden) throw Error('Changed measure retained approval');
        out.textContent='Edited height needs new review';
      };
      document.querySelector('#generate').onclick=()=>generate.click();
      new MutationObserver(()=>{
        const message=status.textContent;
        if (calls.length===3 && height.valueAsNumber===331 && !generate.disabled &&
            link.hidden && message.includes('331 mm da metadati'))
          out.textContent='Sourced editable height 331, awaiting confirmation';
        if (calls.length===6 && height.valueAsNumber===330 && !generate.disabled &&
            link.hidden && message.includes('330 mm') && !message.includes('da metadati'))
          out.textContent='Revised 330 mm, awaiting confirmation';
        if (!link.hidden && message.includes('STL pronto') && message.includes('330 mm') &&
            link.download==='volume-da-foto.stl' && calls.length===6)
          out.textContent='Explicit STL from revised public measurements';
      }).observe(status,{childList:true});
    `);
    const result = await createChromiumWebVerifier({executable:chromium})({assets,checks:[
      ...Array(8).fill({action:'text',selector:'#before',value:'Control'}),
      {action:'click',selector:'#before'},
      {action:'text',selector:'#result',value:'No lookup or STL on opening'},
      {action:'click',selector:'#search'},
      ...Array(14).fill({action:'text',selector:'#search',value:'Search'}),
      {action:'text',selector:'#result',value:'Sourced editable height 331, awaiting confirmation'},
      {action:'click',selector:'#edit'},
      {action:'text',selector:'#result',value:'Edited height needs new review'},
      {action:'click',selector:'#search'},
      ...Array(14).fill({action:'text',selector:'#search',value:'Search'}),
      {action:'text',selector:'#result',value:'Revised 330 mm, awaiting confirmation'},
      {action:'click',selector:'#generate'},
      ...Array(20).fill({action:'text',selector:'#generate',value:'Confirm'}),
      {action:'text',selector:'#result',value:'Explicit STL from revised public measurements'},
    ]});
    assert.equal(result.status,'passed',JSON.stringify(result));
  });
test('figure mode limits false depths on a raised arm and respects a measured top', () => {
  const view = predicate => ({
    w:96,h:96,mask:Uint8Array.from({length:96*96},(_,i)=>Number(predicate(i%96,Math.floor(i/96)))),
  });
  const front = view((x,r) => x<36 || (r<30 && x>=81) || (r>=30 && r<40));
  const side = view((y,r) => (y>=20 && y<55) || (r<40 && y>=55));
  const volume = reconstructPhotoVolume({front,side,figure:true,rounded:true},[96,96,96]);
  assert.ok(inspectPhotoStlTopology(volume).edgeCheckPassed);
  const mid = readStudioStl(volume,true).faces.flat().filter(([x,y,z]) => z>76 && z<81);
  assert.ok(mid.some(([x,y])=>x>80 && y>80));
  assert.ok(mid.some(([x,y])=>x<36 && y<35));
  assert.ok(!mid.some(([x,y])=>(x<36 && y>76) || (x>80 && y<40)));
  const top = view(()=>true);
  const measured = {front,side,top,rounded:true};
  assert.deepEqual(reconstructPhotoVolume({...measured,figure:true},[96,96,96]),
    reconstructPhotoVolume(measured,[96,96,96]));
});

// Exercise the real automatic-photo event handlers with a deliberately
// suspended image decode. No public catalog or user photo is involved.
test('clearing local views invalidates pending success and failure completions', async () => {
  const descriptor = key => Object.getOwnPropertyDescriptor(globalThis,key);
  const old = Object.fromEntries(['createImageBitmap','document','fetch'].map(key=>[key,descriptor(key)]));
  const field = () => {
    let value='', files=[];
    return {
      events:{}, disabled:false, checked:false, validity:{valid:true}, textContent:'',
      addEventListener(name,fn){ this.events[name]=fn; },
      fire(name){ return this.events[name](); },
      get value(){ return value; }, set value(next){ value=String(next); if(next==='') files=[]; },
      get valueAsNumber(){ return value==='' ? NaN : Number(value); },
      get files(){ return files; }, set files(next){ files=next; },
    };
  };
  const views = ['[data-batch]','[data-add-views]','[data-front]','[data-side]'];
  try {
    globalThis.fetch = () => { throw new Error('Unexpected public lookup'); };
    globalThis.document = {createElement:()=>({getContext:()=>({
      translate(){},scale(){},drawImage(){},
      getImageData(){
        const width=48,height=48,data=new Uint8ClampedArray(width*height*4);
        for(let y=0;y<height;y++) for(let x=0;x<width;x++){
          const i=4*(y*width+x),v=(x>=10&&x<38&&y>=8&&y<40)?0:255;
          data[i]=data[i+1]=data[i+2]=v; data[i+3]=255;
        }
        return {width,height,data};
      },
    })})};
    for (const [clear,fail,queued] of [[false,false,false],[false,true,false],
      [true,false,false],[true,true,false],[true,false,true]]) {
      const fields=new Map(), get=key=>{
        if(!fields.has(key)) fields.set(key,field());
        return fields.get(key);
      };
      const automatic={querySelector:get,querySelectorAll(selector){
        return (selector==='input[type=file]' ? views :
          ['[data-front]','[data-side]','[data-rotation]','[data-relief]']).map(get);
      }};
      const other=new Map(),panel={querySelector(key){
        if(key==='[data-auto-photo]')return automatic;
        // The unused manual photo canvas is deliberately unavailable.
        if(key==='canvas')return {getContext:()=>null};
        if(!other.has(key))other.set(key,field());
        return other.get(key);
      }};
      let resume, reject, calls=0;
      const deferred=new Promise((yes,no)=>{resume=yes; reject=no;});
      globalThis.createImageBitmap=async()=>{
        if(++calls===1)await deferred;
        return {width:48,height:48,close(){}};
      };
      const signal=new AbortController().signal;
      let generated=0;
      mountStudioPhotoMeasurement(panel,()=>{},signal,()=>{},()=>{generated++;},
        value=>value,'40 x 30 x 50 mm',()=>0);
      const batch=get('[data-batch]'), add=get('[data-add-views]'), run=get('[data-auto-analyze]'),
        generate=get('[data-auto-generate]'), count=get('[data-view-count]'), status=get('output');
      const photo=name=>({name,size:50,type:'image/png'});
      batch.files=[photo('fixture-front.png'),photo('fixture-side.png')];
      batch.fire('change');
      assert.equal(run.disabled,true);
      assert.equal(calls,1);
      if(queued){add.files=[photo('fixture-top.png')];add.fire('change');}
      if(clear){
        get('[data-clear-views]').fire('click');
        assert.equal(generate.disabled,true);
        assert.equal(count.textContent,'Foto locali selezionate: 0');
      }
      if(fail)reject(new RangeError('Fixture decode failure'));else resume();
      for(let tick=0;tick<10&&run.disabled;tick++)await new Promise(resolve=>setTimeout(resolve,0));
      assert.equal(run.disabled,false);
      assert.equal(generate.disabled,clear||fail,JSON.stringify({clear,fail,queued}));
      assert.equal(generated,0);
      if(clear){
        assert.equal(status.textContent,'Foto locali rimosse.');
        assert.equal(calls,1,'must not continue decoding stale photos');
      }else if(fail){
        assert.match(status.textContent,/Fixture decode failure/);
      }else{
        assert.match(status.textContent,/Controlla le quote/);
        assert.equal(calls,2);
      }
    }
  } finally {
    for(const [key,value] of Object.entries(old)){
      if(value)Object.defineProperty(globalThis,key,value);else delete globalThis[key];
    }
  }
});

// A narrow waist between two wider ends, with fixed outer dimensions.
function reinforcementWaistFixture() {
  const faces=[];
  const ring=x=>[[x,0.2,0],[x,1,0],[x,1,1],[x,0.2,1]];
  const left=ring(0), mid=ring(3), right=ring(6);
  for (const p of mid) p[1]=p[1]<0.8 ? 0.42 : 0.78;
  for (const [a,b] of [[left,mid],[mid,right]]) {
    for(let i=0;i<4;i++) {
      const j=(i+1)%4;
      faces.push([a[i],a[j],b[j]],[a[i],b[j],b[i]]);
    }
  }
  faces.push([left[0],left[2],left[1]],[left[0],left[3],left[2]],
    [right[0],right[1],right[2]],[right[0],right[2],right[3]]);
  const source=topologyFixture(faces);
  const view=new DataView(source);
  faces.forEach(([a,b,c],f)=>{
    const normal=[0,1,2].map(i=>{
      const j=(i+1)%3,k=(i+2)%3;
      return (b[j]-a[j])*(c[k]-a[k])-(b[k]-a[k])*(c[j]-a[j]);
    });
    normal.forEach((v,i)=>view.setFloat32(84+50*f+4*i,v/Math.hypot(...normal),true));
  });
  return source;
}
test('local reinforcement thickens a waist without changing the source or bounding box', () => {
  const source=reinforcementWaistFixture();
  const original=source.slice(0);
  const result=reinforcePhotoStl(source,0.4);
  assert.ok(result.before.thin>0);
  assert.equal(result.after.thin,0);
  assert.ok(inspectPhotoStlTopology(result.copy).edgeCheckPassed);
  assert.deepEqual(source,original);
  assert.deepEqual(fitPhotoStl(result.copy,[8,8,8]).size,fitPhotoStl(source,[8,8,8]).size);
});

// Real custom-element/form/Blob lifecycle; inject only the already verified
// synthetic mesh at the photo callback, never a provider or user image.
test('Chromium Studio owner pilot restores original STL on invalid profile and analysis errors',
  { skip: !chromium, timeout: 45000 }, async () => {
    const names=['studio_3d_preview.mjs','studio_3d_preview_element.mjs',
      'studio_3d_phone_stand.mjs','studio_3d_fdm.mjs'];
    const buildRoot=process.env.AIVEXUS_CAD_STATIC_DIR;
    const assets=new Map(await Promise.all(names.map(async name =>
      [name,await readFile(buildRoot ? resolve(buildRoot,name)
        : new URL('../../web/'+name,import.meta.url),'utf8')])));
    const source=reinforcementWaistFixture();
    const expected=reinforcePhotoStl(source,0.4).copy;
    assert.ok(expected);
    assets.set('real-fdm.mjs',assets.get('studio_3d_fdm.mjs'));
    assets.set('studio_3d_fdm.mjs',`
      export * from './real-fdm.mjs';
      import * as real from './real-fdm.mjs';
      export function fitPhotoStl(...args) {
        if(globalThis.fixtureFitError) throw Error('Fixture geometry error');
        return real.fitPhotoStl(...args);
      }
      export function reinforcePhotoStl(...args) {
        if(globalThis.fixtureReinforceError) throw Error('Fixture reinforcement error');
        return real.reinforcePhotoStl(...args);
      }
    `);
    assets.set('studio_3d_photo.mjs',`
      export function extrudePhotoProfile(){throw Error('Unexpected Fold path');}
      export function mountStudioPhotoMeasurement(panel,measure,signal,review,download) {
        globalThis.fixtureEmitPhoto=()=>download(
          Uint8Array.from(${JSON.stringify([...new Uint8Array(source)])}).buffer,'volume-da-foto.stl');
        return ()=>{};
      }
    `);
    assets.set('index.html','<!doctype html><button id="check">Check</button><output id="result">Loading</output><script type="module" src="fixture.mjs"></script>');
    assets.set('fixture.mjs',`
      import './studio_3d_preview_element.mjs';
      let external=0;
      globalThis.fetch=async (url,opts)=>{
        if(!String(url).startsWith('/api/cantiere/cad/')) external++;
        return Response.json({revisions:[],activeJob:null});
      };
      const raw=${JSON.stringify([...new Uint8Array(source)])};
      const reinforced=${JSON.stringify([...new Uint8Array(expected)])};
      const blobs=new Map(),revoked=new Set();
      const create=URL.createObjectURL.bind(URL),revoke=URL.revokeObjectURL.bind(URL);
      URL.createObjectURL=blob=>{const url=create(blob);blobs.set(url,blob);return url;};
      URL.revokeObjectURL=url=>{revoked.add(url);revoke(url);};
      const viewer=document.createElement('aivexus-stl-preview');
      viewer.setAttribute('project-id','web-project:1795000000000000');
      viewer.setAttribute('project-description','Da foto: oggetto personale');
      viewer.setAttribute('project-lang','it');
      document.body.append(viewer);
      const root=viewer.shadowRoot, out=document.querySelector('#result');
      const link=root.querySelector('[data-profile-download]'), rawLink=root.querySelector('[data-thin]');
      const nozzle=root.querySelector('[data-nozzle]');
      const require=(ok,label)=>{if(!ok)throw Error(label);};
      async function bytes(anchor,expected,label) {
        require(!anchor.hidden && anchor.href && !revoked.has(anchor.href),label+' live URL');
        const blob=blobs.get(anchor.href);
        require(blob,label+' blob');
        require(JSON.stringify([...new Uint8Array(await blob.arrayBuffer())])===JSON.stringify(expected),label+' exact bytes');
      }
      function change(value){nozzle.value=value;nozzle.dispatchEvent(new Event('input',{bubbles:true}));}
      document.querySelector('#check').onclick=async()=>{
        try {
          require(typeof fixtureEmitPhoto==='function','fixture photo callback');
          fixtureEmitPhoto();
          await bytes(link,reinforced,'valid reinforced');
          await bytes(rawLink,raw,'valid original');
          const stale=link.href,oldRaw=rawLink.href;
          change('');
          require(!nozzle.form.checkValidity(),'invalid profile');
          await bytes(link,raw,'invalid original');
          require(revoked.has(stale)&&revoked.has(oldRaw)&&rawLink.hidden&&!rawLink.hasAttribute('href'),'invalid revoke');
          change('0.4');
          await bytes(link,reinforced,'revalidated reinforced');
          await bytes(rawLink,raw,'revalidated original');
          const stale2=link.href;
          globalThis.fixtureFitError=true;change('0.4');
          await bytes(link,raw,'geometry error original');
          require(revoked.has(stale2)&&rawLink.hidden,'geometry error revokes stale');
          globalThis.fixtureFitError=false;change('0.4');
          await bytes(link,reinforced,'geometry recovered');
          const stale3=link.href;
          globalThis.fixtureReinforceError=true;change('0.4');
          await bytes(link,raw,'reinforcement error original');
          require(revoked.has(stale3)&&rawLink.hidden,'reinforcement error revokes stale');
          globalThis.fixtureReinforceError=false;change('0.4');
          await bytes(link,reinforced,'reinforcement recovered');
          await bytes(rawLink,raw,'source unchanged');
          const finalLink=link.href,finalRaw=rawLink.href;
          viewer.remove();
          require(revoked.has(finalLink)&&revoked.has(finalRaw),'disconnect revokes');
          require(external===0,'no external traffic');
          out.textContent='Original retained across validation and analysis errors';
        } catch(error) {out.textContent='Failure: '+error.message;}
      };
    `);
    const result=await createChromiumWebVerifier({executable:chromium})({assets,checks:[
      ...Array(12).fill({action:'text',selector:'#check',value:'Check'}),
      {action:'click',selector:'#check'},
      ...Array(10).fill({action:'text',selector:'#check',value:'Check'}),
      {action:'text',selector:'#result',value:'Original retained across validation and analysis errors'},
    ]});
    assert.equal(result.status,'passed',JSON.stringify(result));
  });

test('photo sampling is independent of canvas scaling, mirrors after averaging and preserves alpha',()=>{
  const data = new Uint8ClampedArray(1281*4);
  data.set([100,50,0,255,0,80,40,255]);
  data.set([255,0,0,0,20,40,60,255,20,40,60,255],1278*4);
  const input={width:1281,height:1,data};
  const normal=samplePhotoPixels(input);
  const reversed=samplePhotoPixels(input,true);
  assert.equal(normal.width,640);
  assert.equal(normal.height,1);
  assert.deepEqual([...normal.data.slice(0,4)],[50,65,20,255]);
  assert.deepEqual([...normal.data.slice(-4)],[20,40,60,170]);
  assert.deepEqual(reversed.data.slice(0,4),normal.data.slice(-4));
  assert.deepEqual(reversed.data.slice(-4),normal.data.slice(0,4));
  assert.equal(data[0],100);
});

test('local repair keeps the outward direction of the same layer on a sloping tip',()=>{
  const current={axis:1,lo:1.28,hi:1.46,x:1.7,z:2.3};
  const below={axis:1,lo:1.10,hi:1.34,x:1.5,z:2.1};
  const point=[1.446,1.326,2.326];
  const shift=localWallShift(point,0.4,[below,current],0.39);
  assert.ok(shift[1]<0 && shift[1]>=-0.4*0.39);
  assert.deepEqual(shift,localWallShift(point,0.4,[current,below],0.39));
  assert.deepEqual(localWallShift([10,1,2],0.4,[current],0.39),[0,0,0]);
});
