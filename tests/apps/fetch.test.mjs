// 核の fetch を殻に通す(apps/shared/shell/fetch.js・#74)。

import { test } from 'node:test';
import assert from 'node:assert/strict';

const sent = [];
let reply = async () => ({ status: 200, headers: { 'content-type': 'application/json' }, body: '{"ok":true,"n":1}' });
globalThis.__native = {
  call: async (method, req) => {
    assert.equal(method, 'fetch');
    sent.push(req);
    return reply(req);
  },
};
const { nativeFetch } = await import('../../apps/shared/shell/fetch.js');

test('method・headers・body を殻へ渡し、返事を Response にする', async () => {
  const r = await nativeFetch('https://reading-scaffold.vercel.app/trivia', {
    method: 'post',
    headers: { 'content-type': 'application/json', 'x-rs-install': 'abc' },
    body: JSON.stringify({ terms: ['猫'] }),
  });
  assert.equal(r.ok, true);
  assert.deepEqual(await r.json(), { ok: true, n: 1 });
  assert.deepEqual(sent.at(-1), {
    url: 'https://reading-scaffold.vercel.app/trivia',
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-rs-install': 'abc' },
    body: '{"terms":["猫"]}',
  });
});

test('429・204 もそのまま返す。殻が断ったら投げる', async () => {
  reply = async () => ({ status: 429, headers: {}, body: '' });
  assert.equal((await nativeFetch('https://reading-scaffold.vercel.app/telemetry', { method: 'POST', body: '{}' })).status, 429);
  reply = async () => ({ status: 204, headers: {}, body: '' });
  assert.equal((await nativeFetch('https://reading-scaffold.vercel.app/telemetry', { method: 'DELETE' })).status, 204);
  reply = async () => {
    throw new Error('よみりんのサーバ以外へは送らない');
  };
  await assert.rejects(nativeFetch('https://example.com/'), /サーバ以外/);
});

test('切れたら AbortError(核のタイムアウト)', async () => {
  reply = () => new Promise(() => {});
  const ctrl = new AbortController();
  const p = nativeFetch('https://reading-scaffold.vercel.app/quiz', { method: 'POST', body: '{}', signal: ctrl.signal });
  ctrl.abort();
  await assert.rejects(p, { name: 'AbortError' });
});
