// アプリの保存先(SQLite)で、書き込みの失敗を見る(#87。中身は tests/lib/session-writes.mjs)。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { sqlitePorts } from '../../apps/shared/sqlite-ports.js';
import { sessionWriteTests } from '../lib/session-writes.mjs';

const openSql = (before = () => {}) => {
  const lite = new DatabaseSync(':memory:');
  return async (statement, params, mode) => {
    await null;
    before(statement);
    return mode === 'all' ? lite.prepare(statement).all(...params) : lite.prepare(statement).run(...params);
  };
};

sessionWriteTests('アプリ', async () => {
  let at = Infinity;
  let n = 0;
  const ports = sqlitePorts(
    openSql((s) => {
      if (!/^(SELECT|ROLLBACK)/.test(s) && ++n === at) throw new Error('書けない');
    }),
  );
  await ports.ready;
  return { ...ports, atomic: true, fail: (k) => void ((at = k), (n = 0)), writes: () => n };
});

test('まとめて書いている間に来たほかの書き込みは、失敗しても一緒に戻されない(取り込みの間の設定など)', async () => {
  let broken = false;
  let began = () => {};
  const { db, kv, restore } = sqlitePorts(
    openSql((s) => {
      if (s === 'BEGIN') began();
      if (broken && s.includes('"sessions"')) throw new Error('書けない');
    }),
  );
  await db.getState();
  broken = true;
  for (const run of [() => restore({ sessions: [{ session_id: 'a' }] }), () => db.commit({ sessions: [{ session_id: 'a' }], kv: { x: 1 } })]) {
    const inside = new Promise((r) => (began = r));
    const failed = assert.rejects(run());
    await inside; // もう BEGIN を流した(ここから COMMIT までの書き込みは、待たせないと同じ transaction に入る)
    const other = kv.set({ demo_mode: true });
    await Promise.all([failed, other]);
    assert.deepEqual(await kv.get(['demo_mode', 'x']), { demo_mode: true });
    await kv.remove('demo_mode');
  }
});
