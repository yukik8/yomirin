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

test('まとめ書きを戻すのにも失敗したら、次の読み書きの前に戻す。開いたままの transaction に、ほかの書き込みを入れない', async () => {
  for (const next of ['kv', 'commit', '同時']) {
    let broken = false;
    let stuck = 0;
    const { db, kv } = sqlitePorts(
      openSql((s) => {
        if (broken && s.includes('"sessions"')) throw new Error('書けない');
        if (s === 'ROLLBACK' && stuck > 0 && stuck--) throw new Error('戻せない');
      }),
    );
    await db.getState();
    broken = true;
    stuck = 2;
    await assert.rejects(db.commit({ events: [{ session_id: 'a', type: 'x', t: 1 }], sessions: [{ session_id: 'a' }] }), /書けない/);
    await assert.rejects(kv.set({ lost: 1 }), /戻せない/, '戻せない間は、書けたと返さない');
    broken = false;
    if (next === 'kv') await kv.set({ x: 1 });
    if (next === 'commit') await db.commit({ kv: { x: 1 } });
    if (next === '同時') await Promise.all([kv.set({ x: 1 }), db.commit({ kv: { y: 1 } }), kv.set({ z: 1 })]);
    assert.equal((await kv.get('x')).x, 1, next);
    assert.deepEqual(await kv.get('lost'), {});
    assert.deepEqual(await db.getAllEvents(), [], '失敗したまとめ書きの途中までが残った');
    // 残った書き込みは確定している(別のまとめ書きが失敗しても戻らない)
    broken = true;
    await assert.rejects(db.commit({ sessions: [{ session_id: 'b' }] }));
    assert.equal((await kv.get('x')).x, 1, next);
  }
});

test('SQLite が自分で戻していて ROLLBACK が失敗しても、そのまま続けられる', async () => {
  const lite = new DatabaseSync(':memory:');
  let broken = false;
  const { db, kv } = sqlitePorts(async (statement, params, mode) => {
    if (broken && statement.includes('"sessions"')) {
      lite.exec('ROLLBACK'); // 空き容量が尽きたときなど
      throw new Error('書けない');
    }
    return mode === 'all' ? lite.prepare(statement).all(...params) : lite.prepare(statement).run(...params);
  });
  await db.getState();
  broken = true;
  await assert.rejects(db.commit({ kv: { a: 1 }, sessions: [{ session_id: 'a' }] }), /書けない/);
  broken = false;
  await kv.set({ x: 1 });
  await db.commit({ sessions: [{ session_id: 'a' }] });
  assert.deepEqual(await kv.get(['a', 'x']), { x: 1 });
  assert.equal((await db.getAllSessions()).length, 1);
});
