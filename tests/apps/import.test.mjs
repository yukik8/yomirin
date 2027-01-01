// 拡張の書き出しの取り込み(apps/shared/import.js・#74)。鍵のまま入り、本棚・クイズの記録・復習がそのまま読める。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createAppShell } from '../../apps/shared/app-shell.js';
import { buildBookshelf } from '../../extension/src/core/library.js';

globalThis.fetch = async () => {
  throw new Error('テストではサーバを呼ばない');
};

/** failAt: 書き込みの何本目で失敗させるか({ n } を途中で書き換えられる) */
function shell(db = new DatabaseSync(':memory:'), failAt = { n: 0 }, hold = async () => {}) {
  return createAppShell({
    sql: async (s, p, m) => {
      if (/^(INSERT|COMMIT)/.test(s) && failAt.n > 0 && --failAt.n === 0) throw new Error('書き込めない');
      await hold(s);
      return m === 'all' ? db.prepare(s).all(...p) : db.prepare(s).run(...p);
    },
    overlay: { attach: async () => {}, send: async () => {} },
    windowAlive: async () => true,
    watchdog: async () => {},
    indicator: async () => {},
    idleSeconds: async () => 1,
    version: () => '0.1.0',
    userAgent: () => 'test',
  });
}

const URL_ = 'https://play.google.com/books/reader?id=abc';
const PAGE = 'p'.repeat(64);
const exported = {
  format: 'reading-scaffold-export',
  version: '0.32.3',
  state: { key: 'singleton', theta: 5.5, theta0: 7, goal: 'level2', onboarded_at: 1_700_000_000_000, updated_at: 1 },
  sessions: [{ session_id: 's1', page_id: PAGE, started_at: 1_700_000_100_000, ended_at: 1_700_000_700_000, read_ms: 600_000, reason: 'manual', escapes: 0 }],
  events: [
    { id: 7, session_id: 's1', t: 1_700_000_100_000, type: 'session_start', payload: {} },
    { id: 9, session_id: 's1', t: 1_700_000_700_000, type: 'session_end', payload: {} },
  ],
  pages: [{ page_id: PAGE, url: URL_, title: '吾輩は猫である', first_read_at: 1_700_000_100_000, last_read_at: 1_700_000_100_000, read_count: 1, total_read_ms: 600_000, best_completion_pct: 12 }],
  readings: [],
  quizzes: [{ quiz_id: 3, page_id: PAGE, paragraph_hash: 'h', question: 'q', choices: ['a', 'b'], answer_index: 0, created_at: 1_700_000_200_000 }],
  quiz_attempts: [{ attempt_id: 4, quiz_id: 3, page_id: PAGE, correct: true, answered_at: 1_700_000_210_000 }],
  questions: [],
  marks: [],
  memory_items: [],
  recalls: [],
};

test('鍵のまま入り、本棚に出る。θ と目標も引き継ぐ。もう一度は断る', async () => {
  const app = shell();
  const r = await app.importExport(exported);
  assert.equal(r.ok, true);
  assert.deepEqual(r.counts, { sessions: 1, events: 2, pages: 1, readings: 0, quizzes: 1, quiz_attempts: 1, questions: 0, marks: 0, memory_items: 0, recalls: 0 });
  assert.deepEqual((await app.db.getAllEvents()).map((e) => e.id), [7, 9]);
  assert.equal((await app.db.getQuizByHash('h')).quiz_id, 3);
  assert.equal((await app.db.getAllQuizAttempts())[0].quiz_id, 3);
  const state = await app.db.getState();
  assert.equal(state.theta, 5.5);
  assert.equal(state.goal, 'level2');
  assert.deepEqual((await buildBookshelf()).map((b) => b.title), ['吾輩は猫である']);
  // 次に足す行の鍵は、入れた鍵の続き
  assert.equal(await app.db.appendEvent('s2', 'x', {}), 10);
  assert.deepEqual(await app.importExport(exported), { ok: false, error: 'not-empty' });
});

test('書き出しでないもの・壊れた行は入れない(何も書かない)', async () => {
  const app = shell();
  assert.deepEqual(await app.importExport({ format: 'other' }), { ok: false, error: 'not-export' });
  assert.deepEqual(await app.importExport({ ...exported, sessions: [{ no_key: 1 }] }), { ok: false, error: 'bad-sessions' });
  assert.deepEqual(await app.db.getAllPages(), []);
});

const rows = (db) =>
  Object.fromEntries(
    ['sessions', 'events', 'pages', 'quizzes', 'quiz_attempts', 'state'].map((t) => [t, db.prepare(`SELECT COUNT(*) AS n FROM "${t}"`).get().n]),
  );

test('取り込みがどこで失敗しても何も残らず、もう一度取り込める', async () => {
  let failed = 0;
  for (let n = 1; n < 100; n += 1) {
    const db = new DatabaseSync(':memory:');
    const failAt = { n: 0 };
    const app = shell(db, failAt);
    await app.db.getAllSessions(); // 表を作る
    const before = rows(db);
    failAt.n = n;
    const done = await app.importExport(exported).then(() => true, () => false);
    if (done) break; // 書き込みは n 本より少ない
    failed += 1;
    assert.deepEqual(rows(db), before, `${n} 本目で失敗`);
    assert.equal((await app.importExport(exported)).ok, true, `${n} 本目で失敗したあとのやり直し`);
    assert.equal((await app.db.getState()).theta, 5.5);
  }
  assert.ok(failed >= 8, `${failed} 通り`); // 行 7・状態 1・COMMIT
});

test('取り込みの途中でアプリが落ちても、次に開いたときは空のままで、やり直せる', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'yomirin-import-'));
  const file = join(dir, 'a.sqlite');
  try {
    const db = new DatabaseSync(file);
    let holding = () => {};
    const app = shell(db, undefined, (s) => (s.includes('INTO "state"') ? holding() : undefined));
    await app.db.getAllSessions();
    // θ を入れる手前で落ちる(核の列は1つのプロセスに1本なので、閉じたあとに待ちをほどいて次へ進める)
    let reached;
    const there = new Promise((r) => (reached = r));
    let release;
    holding = () => new Promise((_, reject) => ((release = () => reject(new Error('落ちた'))), reached()));
    const dying = app.importExport(exported).catch(() => {});
    await there;
    db.close();
    release();
    await dying;
    const again = new DatabaseSync(file);
    const next = shell(again);
    assert.deepEqual(await next.db.getAllSessions(), []);
    assert.equal((await next.importExport(exported)).ok, true);
    again.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('計測中は取り込まない', async () => {
  const app = shell();
  await app.onFront({ window_id: 1, site: 'books', title: 'こころ', key: 'books:こころ' });
  await app.start();
  assert.deepEqual(await app.importExport(exported), { ok: false, error: 'measuring' });
  await app.end();
});
