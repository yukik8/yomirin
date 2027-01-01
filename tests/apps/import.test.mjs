// 拡張の書き出しの取り込み(apps/shared/import.js・#74)。鍵のまま入り、本棚・クイズの記録・復習がそのまま読める。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { createAppShell } from '../../apps/shared/app-shell.js';
import { buildBookshelf } from '../../extension/src/core/library.js';

globalThis.fetch = async () => {
  throw new Error('テストではサーバを呼ばない');
};

function shell() {
  const db = new DatabaseSync(':memory:');
  return createAppShell({
    sql: async (s, p, m) => (m === 'all' ? db.prepare(s).all(...p) : db.prepare(s).run(...p)),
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

test('計測中は取り込まない', async () => {
  const app = shell();
  await app.onFront({ window_id: 1, site: 'books', title: 'こころ', key: 'books:こころ' });
  await app.start();
  assert.deepEqual(await app.importExport(exported), { ok: false, error: 'measuring' });
  await app.end();
});
