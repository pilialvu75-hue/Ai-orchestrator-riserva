import { planStudio3dBrief } from './studio_3d_brief_plan.mjs';
import { createStudio3dPhoneEvidence } from './studio_3d_phone_evidence.mjs';

const model = '@cf/google/gemma-4-26b-a4b-it';
const claim = `INSERT INTO web_cad_natural_owner_attempts (utc_day, attempts)
  VALUES (?1, 1)
  ON CONFLICT(utc_day) DO UPDATE SET attempts = attempts + 1
    WHERE attempts < ?2
  RETURNING attempts`;

// Requires a reviewed, dedicated staging budget and the existing free binding.
// No fallback provider or borrowing of Cantiere/Damien's production counters.
export function createStudio3dOwnerPlanner(env, {
  now = () => new Date(), resolvePhoneEvidence = createStudio3dPhoneEvidence(),
} = {}) {
  const ai = env.AIVEXUS_WEB_BUILDER_AI;
  const db = env.AIVEXUS_WEB_D1;
  const rawCap = env.AIVEXUS_WEB_CAD_NATURAL_OWNER_DAILY_ATTEMPTS;
  const cap = /^[1-9]$|^10$/.test(String(rawCap ?? '')) ? Number(rawCap) : 0;
  if (env.AIVEXUS_WEB_CAD_NATURAL_OWNER_ENABLED !== 'true' ||
      env.AIVEXUS_WEB_CAD_NATURAL_OWNER_FREE_VERIFIED !== 'true' ||
      env.AIVEXUS_WEB_BUILDER_FREE_ENABLED !== 'true' ||
      !cap || typeof ai?.run !== 'function' || typeof db?.prepare !== 'function') return null;

  return async input => {
    let stop = null;
    let usedModel = false;
    const brief = await planStudio3dBrief({
      description: input.description, followUp: input.followUp, locale: input.locale,
      resolvePhoneEvidence,
      async complete(messages) {
        try {
          const day = now().toISOString().slice(0, 10);
          const reserved = await db.prepare(claim).bind(day, cap).first();
          if (!Number.isInteger(reserved?.attempts) || reserved.attempts < 1 || reserved.attempts > cap) {
            stop = 'quota_exhausted';
            return '';
          }
        } catch {
          stop = 'budget_unavailable';
          return '';
        }
        usedModel = true;
        const output = await ai.run(model, {
          messages, temperature: 0, max_tokens: 1000,
          stream: false, store: false,
        });
        const choice = output?.choices?.[0];
        const text = choice?.message?.content;
        if (choice?.finish_reason !== 'stop' || typeof text !== 'string' || text.length > 12500) {
          stop = 'model_unavailable';
          return '';
        }
        return text;
      },
    });
    if (stop) return { state: stop };
    return usedModel && brief.state === 'draft'
      ? { ...brief, inference: { route: 'workers-ai', model } }
      : brief;
  };
}
