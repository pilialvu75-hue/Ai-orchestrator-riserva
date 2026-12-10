// Reviewed fixture data for the first CAD path; this is not a live lookup.
export const samsungSpecs = 'https://www.samsung.com/uk/support/mobile-devices/galaxy-z-fold7-vs-galaxy-z-fold6-comparison/';
const dimensions = Object.freeze({
  '6': [[153.5, 68.1, 12.1], [153.5, 132.6, 5.6]],
  '7': [[158.4, 72.8, 8.9], [158.4, 143.2, 4.2]],
});
const isDimension = (n, min, max) => Number.isFinite(n) && n >= min && n <= max;
const clean = value => String(value ?? '').normalize('NFC').trim().toLowerCase();

export function qualifyPhoneStandBrief(description, answers = {}, profiles = dimensions, { allowDiscovery = false } = {}) {
  if (typeof description !== 'string' || description.length > 500) return { state: 'unsupported' };
  const brief = clean(description);
  if (!/\b(?:supporto|porta[ -]?telefono|support|(?:phone )?stand)\b/u.test(brief) ||
      !/\bz\s*fold(?=\b|\d)/u.test(brief)) return { state: 'unsupported' };
  const mentioned = [...new Set([...brief.matchAll(/\bz\s*fold\s*(\d+)(?:\s*([a-z]+))?/gu)]
    .map(([, number, suffix]) => /^(?:ultra|fe|se)$/.test(suffix ?? '') ? number + ' ' + suffix : number))];
  const chosen = clean(answers.model).match(/^(?:samsung\s+)?(?:galaxy\s+)?(?:z\s*fold\s*)?(\d+)$/u)?.[1];
  if (mentioned.length > 1) {
    // When the brief names alternatives, an explicit answer resolves them.
    // Do not turn a suffixed variant such as Fold8 Ultra into a base Fold8.
    const models = mentioned.filter(value => /^[1-9]\d?$/.test(value) &&
        (Object.hasOwn(profiles, value) || allowDiscovery));
    if (!models.length) return { state: 'unsupported_model' };
    if (!chosen || !models.includes(chosen)) return { state: 'clarify', fields: ['model'], models };
  } else if ((answers.model && !chosen) || (chosen && mentioned[0] && chosen !== mentioned[0])) {
    return { state: 'clarify', fields: ['model'], reason: 'model_conflict' };
  }
  const model = chosen ?? mentioned[0];
  // Keep the pilot narrow instead of silently ignoring design constraints.
  if (/\b(?:orizzontale|landscape|horizontal|parete|wall.mounted|voiture|auto|ricarica|charging)\b/u.test(brief)) {
    return { state: 'unsupported' };
  }
  const folded = /(?<![\p{L}\p{M}\p{N}_])(?:chius[oa]|folded|pliée?)(?![\p{L}\p{M}\p{N}_])/u.test(brief);
  const unfolded = /(?<![\p{L}\p{M}\p{N}_])(?:apert[oa]|unfolded|dépliée?)(?![\p{L}\p{M}\p{N}_])/u.test(brief);
  const withoutCover = /\b(?:senza (?:la )?(?:cover|custodia)|sans coque|without (?:a )?case)\b/u.test(brief);
  const withCover = /\b(?:con (?:la )?(?:cover|custodia)|avec (?:une )?coque|with (?:a )?case)\b/u.test(brief);
  const mode = ['folded', 'unfolded'].includes(answers.mode) ? answers.mode :
    (folded === unfolded ? null : folded ? 'folded' : 'unfolded');
  const cover = typeof answers.cover === 'boolean' ? answers.cover :
    (withCover === withoutCover ? null : withCover);
  if (model && !Object.hasOwn(profiles, model) && (!allowDiscovery || !/^[1-9]\d?$/.test(model))) {
    return { state: 'unsupported_model' };
  }
  const fields = [];
  if (!model) fields.push('model');
  if (!mode) fields.push('mode');
  if (cover === null) fields.push('cover');
  if (fields.length) return { state: 'clarify', fields };
  if (!Object.hasOwn(profiles, model)) return { state: 'lookup_required', model, mode, cover };
  const [height, width, thickness] = profiles[model][mode === 'folded' ? 0 : 1];
  if (cover) {
    if (!isDimension(answers.coverWidth, width, 185)) fields.push('coverWidth');
    if (!isDimension(answers.coverThickness, thickness, 30)) fields.push('coverThickness');
  }
  if (fields.length) return { state: 'clarify', fields };
  return {
    state: 'draft', model, title: 'Galaxy Z Fold' + model, mode, cover, source: samsungSpecs,
    phoneMm: { height, width, thickness },
    parameters: { width: cover ? answers.coverWidth : width, thickness: cover ? answers.coverThickness : thickness },
  };
}
