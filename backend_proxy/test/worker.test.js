import assert from 'node:assert/strict';
import { afterEach, test } from 'node:test';
import worker from '../src/worker.js';

const env = { GEMINI_API_KEY: 'secret-key', APP_TOKEN: 'app-token', ALLOWED_MODELS: 'gemini-3.8-flash' };
const realFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = realFetch; });
const call = (path, { token = 'app-token', body = '{}', e = env, method = 'POST' } = {}) =>
  worker.fetch(new Request(`https://proxy.test${path}`, { method, headers: { 'x-app-token': token }, body: method === 'GET' ? undefined : body }), e);
const ok = '/v1beta/models/gemini-3.8-flash:streamGenerateContent?alt=sse';

test('adds the key on the server and streams the answer back', async () => {
  let seen;
  globalThis.fetch = async (url, init) => {
    seen = { url, init };
    return new Response('data: {}\n\n', { headers: { 'content-type': 'text/event-stream' } });
  };
  const r = await call(ok, { body: '{"contents":[]}' });
  assert.equal(r.status, 200);
  assert.equal(await r.text(), 'data: {}\n\n');
  assert.equal(seen.init.headers['x-goog-api-key'], 'secret-key');
  assert.equal(seen.init.headers['x-app-token'], undefined);
  assert.ok(!seen.url.includes('secret-key'));
});

test('refuses anything it should not forward', async () => {
  globalThis.fetch = () => assert.fail('must not reach Google');
  assert.equal((await call(ok, { token: 'wrong' })).status, 401);
  assert.equal((await call('/v1beta/models/gemini-9:generateContent')).status, 404);
  assert.equal((await call('/v1beta/files')).status, 404);
  assert.equal((await call(ok, { method: 'GET' })).status, 404);
  assert.equal((await call(ok, { body: 'x'.repeat(200_001) })).status, 413);
  assert.equal((await call(ok, { e: { ...env, APP_TOKEN: '' } })).status, 500);
  assert.equal((await call(ok, { e: { ...env, LIMITER: { limit: async () => ({ success: false }) } } })).status, 429);
});
