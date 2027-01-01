// 核を1つのスクリプトにまとめたもの(tools/apps/bundle.mjs)を、JSContext と同じ素の場所(node:vm。Web の機能が何も無い)で、
// 前置き(apps/shared/shell/jsc-prelude.js)と小さな __host だけで動かす(#74)。殻の Swift が置くものと同じ形。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createHash, randomUUID } from 'node:crypto';
import vm from 'node:vm';
import { DatabaseSync } from 'node:sqlite';
import { bundle } from '../../tools/apps/bundle.mjs';

const ENTRY = new URL('../../apps/shared/shell/host.js', import.meta.url).pathname;
const PRELUDE = readFileSync(new URL('../../apps/shared/shell/jsc-prelude.js', import.meta.url), 'utf8');

function bareContext({ calls, idle = 2 }) {
  const db = new DatabaseSync(':memory:');
  const timers = new Map();
  let ctx;
  const host = {
    setTimer: (id, ms) => timers.set(id, setTimeout(() => (timers.delete(id), ctx.__fireTimer(id)), ms)),
    clearTimer: (id) => (clearTimeout(timers.get(id)), timers.delete(id)),
    uuid: () => randomUUID(),
    sha256: (bytes) => [...createHash('sha256').update(Buffer.from(bytes)).digest()],
    call: (method, argsJson, resolve, reject) => {
      const args = JSON.parse(argsJson);
      Promise.resolve()
        .then(() => {
          calls.push(method);
          if (method === 'sql') {
            const [statement, params, mode] = args;
            const st = db.prepare(statement);
            return mode === 'all' ? st.all(...params) : { changes: Number(st.run(...params).changes) };
          }
          if (method === 'idleSeconds') return idle;
          if (method === 'windowAlive') return true;
          if (method === 'fetch') throw new Error('テストではサーバを呼ばない');
          return null;
        })
        .then((v) => resolve(JSON.stringify(v ?? null)), (e) => reject(String(e.message)));
    },
  };
  // 素の場所: globalThis にあるのは JS の言語の分(Promise・Map・JSON …)と console だけ。__host と __yomirin は殻が置く
  ctx = vm.createContext({ console, __host: host, __yomirin: { version: '0.1.0', store: false, userAgent: 'yomirin-mac' } });
  for (const name of ['fetch', 'setTimeout', 'crypto', 'TextEncoder', 'AbortController', 'structuredClone', 'Response']) {
    assert.equal(vm.runInContext(`typeof ${name}`, ctx), 'undefined', `${name} が最初からある`);
  }
  return ctx;
}

const invoke = (ctx, fn, ...args) =>
  new Promise((resolve, reject) =>
    ctx.__invoke(fn, JSON.stringify(args), (err, json) => (err ? reject(new Error(err)) : resolve(JSON.parse(json)))),
  );

test('まとめた核が、素の場所で前置きと __host だけで動き、セッションを記録する', async () => {
  const { code, modules } = bundle(ENTRY);
  assert.ok(modules.includes('extension/src/core/session.js'));
  assert.ok(modules.includes('apps/shared/app-shell.js'));
  assert.ok(!modules.some((m) => m.includes('/shell/ports.js') || m.includes('background/')), '拡張の殻を入れた');
  const calls = [];
  const ctx = bareContext({ calls });
  vm.runInContext(PRELUDE, ctx, { filename: 'jsc-prelude.js' });
  vm.runInContext(code, ctx, { filename: 'core-bundle.js' });

  assert.deepEqual(await invoke(ctx, 'boot'), { tickMs: 20_000 });
  const book = { window_id: 5, site: 'books', title: 'こころ', key: 'books:こころ' };
  assert.equal((await invoke(ctx, 'onFront', book)).prompt.title, 'こころ');
  const done = await invoke(ctx, 'fromPage', { type: 'complete_onboarding', answers: [1, 1, 1, 1], telemetry: false, text: false, trivia: false });
  assert.equal(done.ok, true);
  assert.deepEqual(await invoke(ctx, 'fromPrompt', 5), { ok: true });
  assert.equal(await invoke(ctx, 'tick'), true);
  await invoke(ctx, 'onFront', null);
  await invoke(ctx, 'onFront', book);
  assert.equal(await invoke(ctx, 'tick'), true);
  const ended = await invoke(ctx, 'fromPage', { type: 'end_session', reason: 'manual' });
  assert.equal(ended.ok, true);
  assert.equal(ended.session.read_ms, 40_000);
  assert.equal(ended.session.escapes, 1);

  // 本の鍵(page_id)は Node の SHA-256 と同じ。UUID の形
  const want = createHash('sha256').update('books:こころ').digest('hex');
  const pages = await vm.runInContext('yomirin.db.getAllPages()', ctx);
  assert.deepEqual([...pages.map((p) => p.page_id)], [want]);
  const lib = await invoke(ctx, 'fromPage', { type: 'get_library' });
  assert.equal(lib.library[0].title, 'こころ');
  assert.match(ended.session.session_id, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  assert.ok(!calls.includes('fetch'), 'サーバを呼んだ');
});

test('前置きの TextEncoder・AbortController が標準と同じに振る舞う', async () => {
  const ctx = bareContext({ calls: [] });
  vm.runInContext(PRELUDE, ctx);
  for (const s of ['abc', 'こころ', '𠮷野家', 'é́', '']) {
    assert.deepEqual([...vm.runInContext(`new TextEncoder().encode(${JSON.stringify(s)})`, ctx)], [...new TextEncoder().encode(s)], s);
  }
  const hex = await vm.runInContext(
    `crypto.subtle.digest('SHA-256', new TextEncoder().encode('よみりん').subarray(3)).then((b) => Array.from(new Uint8Array(b)).map((x) => x.toString(16).padStart(2, '0')).join(''))`,
    ctx,
  );
  assert.equal(hex, createHash('sha256').update(Buffer.from(new TextEncoder().encode('よみりん').subarray(3))).digest('hex'));
  const r = vm.runInContext(
    `(() => { const c = new AbortController(); const seen = []; c.signal.addEventListener('abort', () => seen.push(1)); c.abort(); c.abort(); return { a: c.signal.aborted, n: seen.length, name: c.signal.reason.name }; })()`,
    ctx,
  );
  assert.deepEqual({ ...r }, { a: true, n: 1, name: 'AbortError' });
  const fired = await vm.runInContext(`new Promise((res) => { const t = setTimeout(() => res('no'), 5); clearTimeout(t); setTimeout((v) => res(v), 10, 'yes'); })`, ctx);
  assert.equal(fired, 'yes');
});
