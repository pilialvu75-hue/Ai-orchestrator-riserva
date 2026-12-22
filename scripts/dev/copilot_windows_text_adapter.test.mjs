import test from 'node:test';
import assert from 'node:assert/strict';
import { completeWindowsCopilotText } from './copilot_windows_text_adapter.mjs';
function fixture(reply = 'test response') {
  const calls = [];
  const host = {async listModelIds() { calls.push('list'); return ['explicit-id']; },
    async openTextOnlySession({ model }) { calls.push(model);
      return {async sendText(text) {calls.push(text); return reply;},
        async close() {calls.push('close');}};}};
  return {calls, host};
}
test('exact explicit model, text, close without credentials', async () => {
  const {calls,host} = fixture();
  assert.equal(await completeWindowsCopilotText({platform:'win32',host,model:'explicit-id',text:'hello'}),'test response');
  assert.deepEqual(calls, ['list','explicit-id','hello','close']);
});
test('reject unsupported platform and unavailable model before session', async () => {
  const {calls,host} = fixture();
  await assert.rejects(completeWindowsCopilotText({platform:'android',host,model:'explicit-id',text:'hello'}),/WINDOWS_ONLY/);
  await assert.rejects(completeWindowsCopilotText({platform:'win32',host,model:'auto',text:'hello'}),/EXACT_MODEL/);
  assert.deepEqual(calls,[]);
  await assert.rejects(completeWindowsCopilotText({platform:'win32',host,model:'not-listed',text:'hello'}),/MODEL_NOT_AVAILABLE/);
  assert.deepEqual(calls,['list']);
});
test('nontext reply still closes session', async () => {
  const {calls,host} = fixture({tool:'not permitted'});
  await assert.rejects(completeWindowsCopilotText({platform:'win32',host,model:'explicit-id',text:'hello'}),/TEXT_REPLY/);
  assert.deepEqual(calls,['list','explicit-id','hello','close']);
});
