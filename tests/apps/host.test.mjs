// 核を動かす所の入口(apps/shared/shell/host.js・#74)。殻の __native.call だけで、前の窓の知らせから記録までが通る。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';

globalThis.fetch = async () => {
  throw new Error('テストではサーバを呼ばない');
};

test('__native.call だけで、前の窓 → 開始 → 鼓動 → 閉じる が記録に残る', async () => {
  const db = new DatabaseSync(':memory:');
  const calls = [];
  const requests = [];
  globalThis.__yomirin = { version: '0.1.0', store: false, userAgent: 'yomirin-mac' };
  globalThis.__native = {
    call: async (method, ...args) => {
      if (method === 'sql') {
        const [statement, params, mode] = args;
        return mode === 'all' ? db.prepare(statement).all(...params) : db.prepare(statement).run(...params);
      }
      calls.push(method);
      if (method === 'fetch') return (requests.push(args[0]), { status: 204, headers: {}, body: '' });
      if (method === 'idleSeconds') return 3;
      if (method === 'windowAlive') return true;
      return null;
    },
  };
  await import('../../apps/shared/shell/host.js');
  const app = globalThis.yomirin;
  assert.deepEqual(await app.boot(), { tickMs: 20_000 });
  const book = { window_id: 7, site: 'kindle', title: '羅生門', key: 'kindle:羅生門' };
  assert.equal((await app.onFront(book)).prompt.title, '羅生門');
  await app.start();
  assert.equal(await app.tick(), true);
  assert.equal((await app.getCurrent()).site, 'kindle');
  await app.onClosed(7);
  const [s] = await app.db.getAllSessions();
  assert.equal(s.read_ms, 20_000);
  assert.deepEqual(calls.filter((m) => m !== 'idleSeconds'), ['overlay.attach', 'watchdog', 'indicator', 'indicator', 'watchdog', 'overlay.send']);

  // 次の起動: 前に届かなかった「サーバの行を消してほしい」を送り直す(#87)
  assert.deepEqual(requests, []);
  db.prepare('INSERT INTO "kv" (k, v) VALUES (?, ?)').run('telemetry_forget', '["old-id"]');
  await app.boot();
  for (let i = 0; i < 100 && db.prepare(`SELECT 1 FROM "kv" WHERE k = 'telemetry_forget'`).get(); i += 1) await new Promise((r) => setTimeout(r, 5));
  assert.deepEqual(requests.map((r) => [r.method, r.headers['x-rs-telemetry']]), [['DELETE', 'old-id']]);
  assert.equal(db.prepare(`SELECT 1 FROM "kv" WHERE k = 'telemetry_forget'`).get(), undefined, '届いたら持ち続けない');
});
