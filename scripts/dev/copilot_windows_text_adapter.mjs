/** Developer-only seam. The host MUST enforce text-only SDK session policy.
 * This module does not authenticate, network, start a process or enable tools. */
export async function completeWindowsCopilotText({ platform, host, model, text }) {
  if (platform !== 'win32') throw new Error('COPILOT_LOCAL_WINDOWS_ONLY');
  if (typeof model !== 'string' || !model || model.trim() !== model ||
      model.toLowerCase() === 'auto' || model.length > 200 ||
      /[\u0000-\u0020\u007f]/u.test(model)) throw new Error('COPILOT_EXACT_MODEL_REQUIRED');
  if (typeof text !== 'string' || !text.trim() || text.length > 64000)
    throw new Error('COPILOT_TEXT_REQUIRED');
  if (!host || typeof host.listModelIds !== 'function' ||
      typeof host.openTextOnlySession !== 'function') throw new Error('COPILOT_TEXT_HOST_UNAVAILABLE');

  const ids = await host.listModelIds();
  if (!Array.isArray(ids) || !ids.includes(model))
    throw new Error('COPILOT_MODEL_NOT_AVAILABLE');

  const session = await host.openTextOnlySession({ model });
  try {
    const reply = await session.sendText(text);
    if (typeof reply !== 'string' || !reply.trim() || reply.length > 256000)
      throw new Error('COPILOT_TEXT_REPLY_REQUIRED');
    return reply;
  } finally {
    await session.close();
  }
}
