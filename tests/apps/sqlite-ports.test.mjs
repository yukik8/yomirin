// アプリの記録の表と設定の置き場(apps/shared/sqlite-ports.js・#74)を、Node の SQLite で確かめる。
// 拡張の IndexedDB(background/store.js)と同じ振る舞い(鍵の振り方・置き換え・索引の引き方・並び順・初期値)と、
// その上で核のセッションが1回まわることを見る。

import { test, describe } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { sqlitePorts, STORES } from '../../apps/shared/sqlite-ports.js';

/** 殻の SQL の口の代わり(Mac・Android はブリッジの向こうの SQLite)。 */
function memorySql() {
  const db = new DatabaseSync(':memory:');
  const sql = async (statement, params, mode) => {
    const st = db.prepare(statement);
    return mode === 'all' ? st.all(...params) : st.run(...params);
  };
  return { db, sql };
}

describe('記録の表(IndexedDB と同じ振る舞い)', () => {
  test('表と索引は IndexedDB v5 の置き場と同じだけある', async () => {
    const { db, sql } = memorySql();
    await sqlitePorts(sql).ready;
    const tables = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name").all();
    assert.deepEqual(tables.map((t) => t.name), [...Object.keys(STORES), 'kv'].sort());
  });

  test('鍵を振る置き場: 1 から振り、読むと鍵の項目が入っている。索引は最初の1行', async () => {
    const { db } = sqlitePorts(memorySql().sql);
    assert.equal(await db.addQuiz({ page_id: 'p', paragraph_hash: 'h1', q: 'a' }), 1);
    assert.equal(await db.addQuiz({ page_id: 'p', paragraph_hash: 'h1', q: 'b' }), 2);
    assert.equal(await db.addQuiz({ page_id: 'p', paragraph_hash: 'h2', q: 'c' }), 3);
    assert.deepEqual((await db.getAllQuizzes()).map((q) => [q.quiz_id, q.q]), [[1, 'a'], [2, 'b'], [3, 'c']]);
    assert.equal((await db.getQuizByHash('h1')).quiz_id, 1);
    assert.equal(await db.getQuizByHash('ない'), null);
    // 書き出しから取り込むときは、行の鍵のまま入る
    assert.equal(await db.addQuiz({ quiz_id: 10, page_id: 'p', paragraph_hash: 'h3', q: 'd' }), 10);
    await assert.rejects(db.addQuiz({ quiz_id: 10, page_id: 'p', q: 'e' }));
  });

  test('鍵を持つ置き場: put は置き換え、get は無ければ null', async () => {
    const { db } = sqlitePorts(memorySql().sql);
    await db.putPage({ page_id: 'b1', title: '一', read_count: 0 });
    await db.putPage({ page_id: 'b1', title: '一', read_count: 1 });
    await db.putPage({ page_id: 'a0', title: '零', read_count: 0 });
    assert.deepEqual((await db.getAllPages()).map((p) => [p.page_id, p.read_count]), [['a0', 0], ['b1', 1]]);
    assert.equal(await db.getPage('ない'), null);
    assert.equal((await db.getMemoryItem('quiz:1')), null);
    await db.putMemoryItem({ item_id: 'quiz:1', due: 5 });
    assert.equal((await db.getMemoryItem('quiz:1')).due, 5);
  });

  test('出来事: セッションごとに古い順。保持期間を過ぎた細かい型だけを消す', async () => {
    const { db } = sqlitePorts(memorySql().sql);
    await db.appendEvent('s1', 'dwell_tick', {}, 100);
    await db.appendEvent('s2', 'dwell_tick', {}, 150);
    await db.appendEvent('s1', 'page_turn', {}, 200);
    await db.appendEvent('s1', 'dwell_tick', {}, 300);
    assert.deepEqual((await db.getEventsBySession('s1')).map((e) => [e.id, e.type, e.t]), [
      [1, 'dwell_tick', 100],
      [3, 'page_turn', 200],
      [4, 'dwell_tick', 300],
    ]);
    await db.pruneEvents(250, ['dwell_tick', 'scroll']);
    assert.deepEqual((await db.getAllEvents()).map((e) => e.id), [3, 4]);
  });

  test('state: 無ければ初期値。書くと鍵と更新時刻が付き、初期値の上に重なる', async () => {
    const { db } = sqlitePorts(memorySql().sql);
    const first = await db.getState();
    assert.equal(first.theta, 8);
    assert.equal(first.key, 'singleton');
    await db.putState({ ...first, theta: 3.5, goal: 'w60' });
    const again = await db.getState();
    assert.equal(again.theta, 3.5);
    assert.equal(again.goal, 'w60');
    assert.equal(typeof again.updated_at, 'number');
    assert.equal(again.success_streak, 0);
  });

  test('設定の置き場: chrome.storage.local と同じ形。全消去は記録も設定も消す', async () => {
    const { db, kv } = sqlitePorts(memorySql().sql);
    await kv.set({ a: 1, b: { x: [1, 2] }, c: undefined });
    assert.deepEqual(await kv.get('a'), { a: 1 });
    assert.deepEqual(await kv.get(['a', 'b', 'ない']), { a: 1, b: { x: [1, 2] } });
    assert.deepEqual(await kv.get(null), { a: 1, b: { x: [1, 2] } });
    await kv.remove('a');
    assert.deepEqual(await kv.get(['a', 'b']), { b: { x: [1, 2] } });
    await db.putSession({ session_id: 's', read_ms: 1 });
    await kv.set({ telemetry_forget: ['id'], telemetry_id: 'id' });
    await db.wipeAll();
    // サーバの行を消してほしい ID だけは残す(無くすと、消しにいけない)
    assert.deepEqual(await kv.get(null), { telemetry_forget: ['id'] });
    assert.deepEqual(await db.getAllSessions(), []);
  });
});

test('記録の表の上で、核のセッションが1回まわる', async () => {
  const { installPorts } = await import('../../extension/src/core/ports.js');
  const { EventType, EndReason } = await import('../../extension/src/core/events.js');
  const { db, kv, ready } = sqlitePorts(memorySql().sql);
  await ready;
  await kv.set({ telemetry_consent: true });
  const sent = [];
  installPorts({
    db,
    kv,
    host: {
      open: async () => ({ key: 'books:本の名前', page_url: 'books:本の名前', title: '本の名前', domain: null, site: 'books', window_id: 1 }),
      attach: async () => {},
      send: async (_t, msg) => void sent.push(msg.type),
      alive: async () => true,
      watchdog: async () => {},
      indicator: async () => {},
    },
    env: { version: () => '0.99.0', userAgent: () => 'yomirin-test' },
  });
  const core = await import('../../extension/src/core/session.js');
  const s = await core.startSession(1);
  await core.onReport(EventType.DWELL_TICK, {}, 1);
  await core.serial(async () => core.inner.pageTurn(await core.inner.getCurrent()))();
  await core.endSession(EndReason.MANUAL);

  const [rec] = await db.getAllSessions();
  assert.equal(rec.session_id, s.session_id);
  assert.equal(rec.read_ms, 20_000);
  assert.equal((await db.getPage(s.page_id)).read_count, 1);
  const types = (await db.getEventsBySession(s.session_id)).map((e) => e.type);
  assert.deepEqual(types.slice(0, 1), [EventType.SESSION_START]);
  assert.ok(types.includes(EventType.PAGE_TURN) && types.includes(EventType.SESSION_END));
  assert.equal((await kv.get('telemetry_outbox')).telemetry_outbox.length, 1);
  assert.equal(await core.getCurrent(), null);
  assert.ok(sent.includes('rs_stop'));
});
