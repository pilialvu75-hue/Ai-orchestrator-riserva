// Narrow, source-backed adapter. Unknown models can always use measurements;
// the request planner itself is not restricted to these devices or to phones.
const specs = [
  { model: 'Galaxy S24', pattern: /\b(?:galaxy\s*)?s24\b(?!\s*(?:fe|ultra|plus)\b|\s*\+)/iu,
    url: 'https://www.samsung.com/uk/business/smartphones/galaxy-s/galaxy-s24-sapphire-blue-256gb-online-exclusive-sm-s921blbgeub/',
    vendor: 'samsung', documented: {width:70.6, depth:7.6, height:147} },
  { model: 'iPhone 15', pattern: /\biphone\s*15\b(?!\s*(?:plus|pro|max|mini)\b)/iu,
    url: 'https://support.apple.com/en-us/111831', vendor: 'apple' },
  { model: 'Galaxy S24 FE', pattern: /\b(?:galaxy\s*)?s24\s*fe\b/iu,
    url: 'https://www.samsung.com/uk/business/smartphones/galaxy-s/galaxy-s24-fe-blue-128gb-sm-s721blbdeub/',
    vendor: 'samsung' },
];
const support = /\b(?:supporto|support|socle|stand|holder|mount|soporte)\b[^.!?\n]{0,55}\b(?:telefon[oa]|smartphone|t[eé]l[eé]phone|portable|phone|mobile|m[oó]vil|iphone|galaxy|s24|pixel)\b/iu;
const coverWithout = /\b(?:senza|sans|without|sin)\s+(?:(?:la|una|a|the|une|any)\s+)*(?:cover|custodia|coque|housse|case|funda)\b/giu;
const coverMentions = /\b(?:cover|custodia|coque|housse|case|funda)\b/iu;
const hasModel = /\b(?:iphone|galaxy|pixel|samsung|xiaomi|redmi|motorola|oneplus|honor|oppo|sony|asus|s\d\d)\b[^.!?\n]{0,35}\d|\bs\d\d(?:\s*fe)?\b/iu;
const locales = {
  it: ['Qual è il modello esatto del telefono?', 'Quanto è largo e spesso il telefono, in millimetri, con la custodia se la usi?'],
  fr: ['Quel est le modèle exact du téléphone ?', 'Quelle est la largeur et l’épaisseur du téléphone en millimètres, avec la coque si vous en utilisez une ?'],
  en: ['What is the exact phone model?', 'What are the phone’s width and thickness in millimetres, including the case if you use one?'],
  es: ['¿Cuál es el modelo exact del teléfono?', '¿Qué anchura y grosor tiene el teléfono en milímetros, incluida la funda si la usas?'],
};
const valid = ({ width, depth, height }) =>
  Number.isFinite(width) && width >= 25 && width <= 150 &&
  Number.isFinite(depth) && depth >= 3 && depth <= 50 &&
  (height === undefined || Number.isFinite(height) && height >= 60 && height <= 260);
const mm = value => Number(value?.replace(',', '.'));
const measure = (str, label) =>
  mm(new RegExp('(?:' + label + ')\\s*[:=]?\\s*(\\d+(?:[.,]\\d{1,2})?)\\s*mm\\b', 'iu').exec(str)?.[1]);

function parseSpec(html, spec) {
  const clean = html.replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1>/gi, ' ')
    .replace(/<[^>]+>/g, ' ').replace(/&(?:nbsp|#160);/gi, ' ').replace(/\s+/g, ' ');
  if (!spec.pattern.test(clean)) return null;
  if (spec.vendor === 'samsung') {
    const m = /Dimensions?\s*\(\s*H\s*[x×]\s*W\s*[x×]\s*D\s*,\s*mm\s*\)\s*(\d+(?:\.\d+)?)\s*[x×]\s*(\d+(?:\.\d+)?)\s*[x×]\s*(\d+(?:\.\d+)?)/iu.exec(clean);
    if (!m) return null;
    const candidate = { height: Number(m[1]), width: Number(m[2]), depth: Number(m[3]) };
    return valid(candidate) ? candidate : null;
  }
  const tuple = {};
  for (const [key,label] of [['height','Height'],['width','Width'],['depth','Depth']]) {
    const marker = new RegExp('\\b' + label + '\\s*:', 'igu');
    const values = [...clean.matchAll(marker)].map(m =>
      /(?:^|[^\d.])(\d+(?:\.\d+)?)\s*mm\b/u.exec(clean.slice(m.index + m[0].length, m.index + m[0].length + 38))?.[1])
      .filter(Boolean).map(Number);
    const distinct = new Set(values);
    if (distinct.size !== 1) return null;
    tuple[key] = values[0];
  }
  return valid(tuple) ? tuple : null;
}

async function officialHtml(spec, fetchImpl) {
  const response = await fetchImpl(spec.url, {
    redirect: 'error', signal: AbortSignal.timeout(6000),
    headers: { Accept: 'text/html' },
  });
  if (!response.ok || !response.headers.get('content-type')?.includes('text/html') ||
      Number(response.headers.get('content-length')) > 2400000 || !response.body) return null;
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let total = 0, html = '';
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) return html + decoder.decode();
      total += value.byteLength;
      if (total > 2400000) {
        await reader.cancel();
        return null;
      }
      html += decoder.decode(value, { stream: true });
    }
  } finally { reader.releaseLock(); }
}

export function createStudio3dPhoneEvidence({ fetchImpl = globalThis.fetch } = {}) {
  return async ({ description, followUp, locale = 'it' }) => {
    if (!support.test(description)) return null;
    const text = [description, followUp].filter(Boolean).join(' ');
    const [modelQuestion, measureQuestion] = locales[locale] ?? locales.it;
    const width = measure(text, 'larghezza|largeur|width|anchura|largo');
    const depth = measure(text, 'spessore|[eé]paisseur|depth|thickness|grosor|spesso');
    if (valid({width, depth})) return { state: 'dimensions', width, depth, kind: 'measured' };
    const matches = specs.filter(spec => spec.pattern.test(text));
    if (coverMentions.test(text.replace(coverWithout, ''))) {
      return { state: 'clarify', question: measureQuestion };
    }
    if (matches.length !== 1) return { state: 'clarify', question:
      matches.length > 1 || !hasModel.test(text) ? modelQuestion : measureQuestion };
    const spec = matches[0];
    try {
      const html = await officialHtml(spec, fetchImpl);
      const dimensions = html && parseSpec(html, spec);
      if (dimensions) return {
        state: 'dimensions', ...dimensions, kind: 'manufacturer_bare_device',
        model: spec.model, source: spec.url,
      };
    } catch { /* The source-backed snapshot is used only for the exact documented device. */ }
    if (spec.documented) return { state: 'dimensions', ...spec.documented, kind: 'manufacturer_bare_device',
      model:spec.model, source:spec.url };
    return { state: 'clarify', question: measureQuestion };
  };
}
