import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { DatabaseSync } from 'node:sqlite';
import { test } from 'node:test';
import { editWebImage, IMAGE_EDIT_MODEL } from '../../scripts/web/web_image_edit.mjs';

const image = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jN1sAAAAASUVORK5CYII=';

test('requires a photo and free route, forwards the original with instructions, and caps spending attempts', async () => {
  const sqlite = new DatabaseSync(':memory:');
  try {
    sqlite.exec(await readFile(new URL('../../scripts/web/sql/015_web_image_edit_quota.sql', import.meta.url), 'utf8'));
    const db = { prepare: query => ({ first: async () => sqlite.prepare(query).get() }) };
    const request = { image, prompt: 'Rendi il cielo azzurro.' };
    let runs = 0;
    const imageAi = { async run(model, { multipart }) {
      runs++;
      assert.equal(model, IMAGE_EDIT_MODEL);
      const form = await new Response(multipart.body, { headers: { 'Content-Type': multipart.contentType } }).formData();
      assert.ok(form.get('prompt').endsWith(request.prompt));
      assert.equal(Buffer.from(await form.get('input_image_0').arrayBuffer()).toString('base64'), image);
      return { image: '/9j/2Q==' };
    } };
    assert.equal((await editWebImage({ request, db })).reason, 'image_edit_unavailable');
    assert.equal((await editWebImage({ request: { ...request, image: 'AAAA' }, db, imageAi })).reason, 'invalid_request');
    const results = await Promise.all(Array.from({ length: 6 }, () => editWebImage({ request, db, imageAi })));
    assert.equal(results.filter(result => result.ok && result.type === 'image/jpeg').length, 5);
    assert.equal(results.filter(result => result.reason === 'generation_quota_exceeded').length, 1);
    assert.equal(runs, 5);
  } finally { sqlite.close(); }
});
