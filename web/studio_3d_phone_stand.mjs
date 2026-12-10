import { extrudePhotoProfile } from './studio_3d_photo.mjs';
import { mountStudioStlPreview } from './studio_3d_preview.mjs';

export function phoneStandDimensions(parameters) {
  const { width, thickness } = parameters ?? {};
  if (Object.keys(parameters ?? {}).length !== 2 ||
      !Number.isFinite(width) || width < 50 || width > 185 ||
      !Number.isFinite(thickness) || thickness < 3 || thickness > 30) {
    throw new RangeError('Invalid phone width or thickness');
  }
  const fitClearance = 1.2;
  const tilt = 12;
  const slot = Number((thickness / Math.cos(tilt * Math.PI / 180) + fitClearance).toFixed(3));
  return { supportWidth: Number((width + 8).toFixed(3)), depth: 86, height: 66, slot, fitClearance, tilt };
}


export function createPhoneStandStl(parameters) {
  const d = phoneStandDimensions(parameters);
  const base = 6, front = 19, overlap = 0.2;
  const slope = Math.tan(d.tilt * Math.PI / 180);
  const seat = front + d.slot;
  const tip = seat + (d.height - base) * slope;
  const rear = d.depth + overlap * (tip - d.depth) / (d.height - base + overlap);
  const frontOutside = front - 4 + overlap * (base * slope) / (base + overlap);
  const ring = [
    [0, 0], [d.depth, 0], [d.depth, base], [rear, base], [tip, d.height],
    [seat, base], [front, base], [front + base * slope, 2 * base],
    [front + base * slope - 4, 2 * base], [frontOutside, base], [0, base],
  ];
  // The shared profile extruder treats input as photo coordinates; rotate the
  // result to the CAD convention (X width, Y depth, Z up). This is a cyclic
  // permutation, so it preserves outward triangle orientation.
  return extrudePhotoProfile(ring.map(([y, z]) => ({ x: y, y: -z })), d.depth, d.supportWidth)
    .replace(/(vertex|normal) (\S+) (\S+) (\S+)/g, '$1 $4 $2 $3')
    .replace('solid sagoma', 'solid supporto')
    .replace('endsolid sagoma', 'endsolid supporto');
}

const labels = {
  it: {
    title: 'Descrivi il tuo oggetto · prova supporto Z Fold',
    start: 'Prepara anteprima', next: 'Continua', confirm: 'Conferma e scarica STL',
    placeholder: 'Crea un supporto per un Samsung Z Fold',
    check: 'Cerco le misure e preparo la bozza…',
    missing: 'Non ho trovato misure ufficiali: inserisci solo quelle mancanti.',
    modelConflict: 'Il modello non coincide con la descrizione. Correggi il testo o scegli il modello scritto.',
    unsupported: 'Questa prova riconosce solo il supporto da scrivania per Galaxy Z Fold.',
    failure: 'Impossibile preparare la bozza. Riprova.',
    model: 'Quale modello Z Fold?', mode: 'Telefono aperto o chiuso?', cover: 'Usi una cover?',
    deviceWidth: 'Larghezza nel punto d’appoggio (mm)', deviceThickness: 'Spessore nel punto d’appoggio (mm)',
    coverWidth: 'Larghezza con cover (mm)', coverThickness: 'Spessore con cover (mm)',
    folded: 'Chiuso', unfolded: 'Aperto', yes: 'Sì', no: 'No', choose: 'Scegli…',
    manufacturer: 'Fonte delle misure', measured: 'Misure inserite da te', fit: 'Ingombro usato',
    live: 'Scheda verificata online', verified_cache: 'Scheda verificata di recente',
    reference_catalog: 'Misure dal catalogo di riferimento, non verificate ora',
    bounds: 'Dimensioni supporto', preview: 'Anteprima del supporto', clearance: 'Gioco nella sede',
  },
  fr: {
    title: 'Décrivez votre objet · essai de support Z Fold',
    start: 'Préparer un aperçu', next: 'Continuer', confirm: 'Confirmer et télécharger le STL',
    placeholder: 'Crée un support pour un Samsung Z Fold',
    check: 'Recherche des dimensions et préparation de l’aperçu…',
    missing: 'Dimensions officielles introuvables : indiquez uniquement les mesures manquantes.',
    modelConflict: 'Le modèle ne correspond pas à la description. Corrigez le texte ou choisissez le modèle indiqué.',
    unsupported: 'Cet essai ne reconnaît que le support de bureau pour Galaxy Z Fold.',
    failure: 'Impossible de préparer l’aperçu. Réessayez.',
    model: 'Quel modèle Z Fold ?', mode: 'Téléphone plié ou déplié ?', cover: 'Utilisez-vous une coque ?',
    deviceWidth: 'Largeur au point d’appui (mm)', deviceThickness: 'Épaisseur au point d’appui (mm)',
    coverWidth: 'Largeur avec coque (mm)', coverThickness: 'Épaisseur avec coque (mm)',
    folded: 'Plié', unfolded: 'Déplié', yes: 'Oui', no: 'Non', choose: 'Choisir…',
    manufacturer: 'Source des dimensions', measured: 'Mesures que vous avez saisies',
    fit: 'Dimensions retenues', live: 'Fiche vérifiée en ligne', verified_cache: 'Fiche vérifiée récemment',
    reference_catalog: 'Dimensions de référence, non vérifiées à cet instant',
    bounds: 'Dimensions du support', preview: 'Aperçu du support', clearance: 'Jeu dans le logement',
  },
};

const fieldsForPilot = new Set(['model', 'mode', 'cover', 'deviceWidth', 'deviceThickness', 'coverWidth', 'coverThickness']);

export async function mountPhoneStandPilot(panel, projectDescription, language, signal, request = globalThis.fetch) {
  const t = labels[language] ?? labels.it;
  const build = (tag, content) => {
    const node = document.createElement(tag);
    if (content) node.textContent = content;
    return node;
  };
  const action = async (name, args = {}) => {
    const response = await request('/api/cantiere/cad/job', {
      method: 'POST', credentials: 'same-origin', redirect: 'error', signal,
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ action: name, ...args }),
    });
    if (!response.ok) throw new Error('Pilot unavailable');
    return response.json();
  };
  try {
    if ((await action('phone_stand_capability')).enabled !== true || signal.aborted) return;
  } catch { return; }
  const heading = build('h2', t.title);
  const form = build('form');
  const desc = build('textarea');
  desc.setAttribute('aria-label', t.title);
  desc.placeholder = t.placeholder;
  desc.value = projectDescription ?? '';
  desc.required = true;
  desc.maxLength = 500;
  desc.rows = 3;
  const questions = build('div');
  const submit = build('button', t.start);
  const status = build('p');
  status.setAttribute('role', 'status');
  const result = build('div');
  form.append(desc, questions, submit);
  panel.append(heading, form, status, result);
  panel.hidden = false;
  const answers = {};
  let inputs = [];
  let dispose;
  let liveUrl;
  function resetResult() {
    dispose?.();
    dispose = undefined;
    if (liveUrl) URL.revokeObjectURL(liveUrl);
    liveUrl = undefined;
    result.replaceChildren();
  }
  signal.addEventListener('abort', resetResult, { once: true });
  function resetAnswers() {
    inputs = [];
    for (const key of Object.keys(answers)) delete answers[key];
    questions.replaceChildren();
    submit.textContent = t.start;
    status.textContent = '';
    resetResult();
  }
  desc.addEventListener('input', resetAnswers, { signal });
  function ask(keys, models = []) {
    const modelOptions = Array.isArray(models) ? models.filter(model => typeof model === 'string' && /^[1-9]\d?$/.test(model)) : [];
    inputs = keys.filter(key => fieldsForPilot.has(key)).map(key => {
      const field = build('label', t[key]);
      let control;
      if (key === 'mode' || key === 'cover' || (key === 'model' && modelOptions.length)) {
        control = build('select');
        const options = key === 'mode' ? [['folded', t.folded], ['unfolded', t.unfolded]]
          : key === 'cover' ? [['true', t.yes], ['false', t.no]]
            : modelOptions.map(model => [model, 'Galaxy Z Fold' + model]);
        for (const [value, name] of [['', t.choose], ...options]) {
          const option = build('option', name);
          option.value = value;
          control.append(option);
        }
        control.value = answers[key] === undefined ? '' : String(answers[key]);
      } else {
        control = build('input');
        control.type = key === 'model' ? 'text' : 'number';
        if (key === 'model') {
          control.maxLength = 40;
          control.placeholder = 'Z Fold7';
        } else {
          control.step = 'any';
          control.min = key.endsWith('Width') ? '50' : '3';
          control.max = key.endsWith('Width') ? '185' : '30';
        }
        control.value = answers[key] ?? '';
      }
      control.required = true;
      field.append(control);
      questions.append(field);
      return [key, control];
    });
    submit.textContent = t.next;
    inputs[0]?.[1].focus();
  }
  function showDraft(draft) {
    const mesh = createPhoneStandStl(draft.parameters);
    const dimensions = phoneStandDimensions(draft.parameters);
    const provenance = draft.provenance?.kind;
    result.append(build('p', `${draft.title} · ${t[draft.mode] ?? draft.mode}`),
      build('p', `${t.fit}: ${draft.parameters.width} × ${draft.parameters.thickness} mm · ${t.clearance}: ${dimensions.fitClearance} mm`));
    const source = build('p', t[provenance] ?? t.measured);
    try {
      const url = new URL(draft.source);
      if (url.protocol === 'https:' && ['www.samsung.com', 'www.samsungmobilepress.com'].includes(url.hostname)) {
        const a = build('a', t.manufacturer);
        a.href = url.href;
        a.target = '_blank';
        a.rel = 'noopener noreferrer';
        source.append(' · ', a);
      }
    } catch { /* No external source when the user measured it. */ }
    const canvas = build('canvas');
    canvas.width = 800;
    canvas.height = 460;
    canvas.tabIndex = 0;
    canvas.setAttribute('aria-label', t.preview);
    const dims = build('p');
    const dl = build('a', t.confirm);
    liveUrl = URL.createObjectURL(new Blob([mesh], { type: 'model/stl' }));
    dl.href = liveUrl;
    dl.download = 'supporto-aivexus.stl';
    result.append(source, canvas, dims, dl);
    dispose = mountStudioStlPreview(canvas, mesh, dims);
    dims.prepend(t.bounds + ': ');
  }
  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (submit.disabled || !form.reportValidity()) return;
    for (const [key, control] of inputs) {
      answers[key] = key === 'cover' ? control.value === 'true'
        : key === 'mode' || key === 'model' ? control.value.trim() : control.valueAsNumber;
    }
    resetResult();
    const snapshot = desc.value;
    status.textContent = t.check;
    submit.disabled = desc.disabled = true;
    try {
      const { draft } = await action('phone_stand_brief', { description: snapshot, answers });
      if (signal.aborted || desc.value !== snapshot) return;
      inputs = [];
      questions.replaceChildren();
      if (draft.state === 'clarify') {
        status.textContent = draft.reason === 'specs_unavailable' ? t.missing
          : draft.reason === 'model_conflict' ? t.modelConflict : '';
        ask(draft.fields, draft.models);
      } else if (draft.state === 'draft') {
        showDraft(draft);
        status.textContent = '';
      } else {
        status.textContent = t.unsupported;
      }
    } catch { if (!signal.aborted) status.textContent = t.failure; }
    finally { submit.disabled = desc.disabled = false; }
  }, { signal });
}
