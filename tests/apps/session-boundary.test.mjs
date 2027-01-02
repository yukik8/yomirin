// 計測の境(#74・#75): 同じ窓で本が替わったら前の本に付けない・終わったあとに届いたものを記録も送信もしない。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { createAppShell } from '../../apps/shared/app-shell.js';
import { EventType, EndReason, Msg } from '../../extension/src/core/events.js';

const A = { window_id: 1, site: 'kindle', title: '本A', key: 'kindle:本a' };
const B = { window_id: 1, site: 'kindle', title: '本B', key: 'kindle:本b' };
const TEXT = '作りものの文章。'.repeat(12);
const QUIZ = { question: '作りものの問い', choices: ['ア', 'イ', 'ウ'], answer_index: 0 };

async function setup({ text = true } = {}) {
  const d = new DatabaseSync(':memory:');
  const n = { sid: null, onSql: null, sent: [], calls: [] };
  const app = createAppShell({
    sql: async (s, p, m) => {
      await n.onSql?.(s, p);
      return m === 'all' ? d.prepare(s).all(...p) : d.prepare(s).run(...p);
    },
    overlay: { attach: async (_w, sid) => void (n.sid = sid), send: async (_w, m) => void n.calls.push(m.type) },
    windowAlive: async () => true,
    watchdog: async () => {},
    indicator: async () => {},
    idleSeconds: async () => 1,
    version: () => '0',
    userAgent: () => 't',
  });
  await app.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [0, 0, 0, 0], text, trivia: false, telemetry: false });
  n.reply = async () => ({ ok: true, quiz: QUIZ });
  globalThis.fetch = async (url, init) => {
    n.sent.push([String(url), init.body]);
    const body = await n.reply();
    return { ok: true, status: 200, json: async () => body };
  };
  return { app, n };
}

test('同じ窓で本が替わったら、前の本の計測を終える。前の本には替わる前の分だけが付く', async () => {
  const { app } = await setup();
  await app.onFront(A);
  assert.equal((await app.fromMenu(A)).ok, true);
  assert.equal(await app.tick(), true);
  const r = await app.onFront(B);
  assert.equal(r.prompt.title, '本B', '新しい本は、あらためてたずねる');
  assert.equal(await app.getCurrent(), null);
  assert.equal(await app.tick(), false);
  const [s] = await app.db.getAllSessions();
  assert.equal(s.reason, EndReason.CLOSE);
  assert.equal(s.read_ms, 20_000);
  assert.deepEqual((await app.db.getAllPages()).map((p) => [p.title, p.total_read_ms]), [['本A', 20_000]]);
});

test('ほかのアプリへ行っている間に同じ窓の本が替わっても、前の本の続きにしない', async () => {
  const { app } = await setup();
  await app.fromMenu(A);
  await app.onFront(null);
  await app.onFront(B);
  assert.equal(await app.getCurrent(), null);
  assert.equal((await app.db.getAllSessions()).length, 1);
});

test('何の本に替わったか分からないとき(onBookChanged)も終える。計測中の窓でなければ何もしない', async () => {
  const { app } = await setup();
  await app.fromMenu(A);
  assert.equal(await app.onBookChanged(9), false);
  assert.ok(await app.getCurrent());
  assert.equal(await app.onBookChanged(1), true);
  assert.equal(await app.getCurrent(), null);
});

test('本を確かめられない間は数えず、離脱にもしない。確かめられたら続きから', async () => {
  const { app } = await setup();
  await app.fromMenu(A);
  await app.onUnsure(1);
  assert.equal(await app.tick(), false);
  assert.equal((await app.getCurrent()).state, 'active');
  assert.equal((await app.getCurrent()).escapes, 0);
  await app.onFront(A);
  assert.equal(await app.tick(), true);
  assert.equal((await app.getCurrent()).escapes, 0);
});

test('「読む」「はい」は、最初の設定の前・本が前に無い・別の本に替わったあとは始めない', async () => {
  const raw = new DatabaseSync(':memory:');
  const fresh = createAppShell({
    sql: async (s, p, m) => (m === 'all' ? raw.prepare(s).all(...p) : raw.prepare(s).run(...p)),
    overlay: { attach: async () => assert.fail('つないだ'), send: async () => {} },
    windowAlive: async () => true, watchdog: async () => {}, indicator: async () => {}, idleSeconds: async () => 1,
    version: () => '0', userAgent: () => 't',
  });
  assert.equal((await fresh.fromMenu(A)).ok, false);
  const { app } = await setup();
  await app.onFront(A);
  await app.onFront(null);
  assert.equal((await app.fromPrompt(1, A.key)).error, 'not-front');
  await app.onFront(B);
  assert.equal((await app.fromPrompt(1, A.key)).error, 'not-front');
  assert.equal(await app.getCurrent(), null);
  assert.equal((await app.fromPrompt(1, B.key)).ok, true);
});

test('ふつうの流れ: 計測中なら、同意があるときだけ本文を送ってクイズを受け取る', async () => {
  const on = await setup();
  await on.app.fromMenu(A);
  const r = await on.app.fromOverlay({ type: Msg.QUIZ_REQUEST, paragraph_text: TEXT }, 1, on.n.sid);
  assert.equal(r.ok, true);
  assert.equal(on.n.sent.length, 1);
  const off = await setup({ text: false });
  await off.app.fromMenu(A);
  assert.equal((await off.app.fromOverlay({ type: Msg.QUIZ_REQUEST, paragraph_text: TEXT }, 1, off.n.sid)).error, 'text-off');
  assert.equal(off.n.sent.length, 0);
});

for (const [name, stop] of [
  ['終える', (app) => app.end()],
  ['同じ窓で別の本', (app) => app.onBookChanged(1)],
]) {
  test(`送る直前に計測が終わったら送らない(${name})`, async () => {
    for (const type of [Msg.QUIZ_REQUEST, Msg.TRIVIA_REQUEST]) {
      const { app, n } = await setup();
      await app.fromMenu(A);
      let ending = null;
      n.onSql = async (_s, p) => {
        if (!ending && p.includes('install_id')) {
          ending = stop(app); // 送る前の最後の読み書きの間に終わる
          await new Promise((r) => setTimeout(r, 20));
        }
      };
      const r = await app.fromOverlay({ type, paragraph_text: `活動写真館と電気ブラン。${TEXT}` }, 1, n.sid);
      await ending;
      assert.ok(ending, `${type}: 送る所まで来ていない`);
      assert.equal(r.ok, false);
      assert.deepEqual(n.sent, [], `${type}: 終わったあとに送った`);
    }
  });

  test(`返事を待つ間に計測が終わったら、作ったものを渡さず・残さない(${name})`, async () => {
    const { app, n } = await setup();
    await app.fromMenu(A);
    const sid = n.sid;
    let go;
    n.reply = () => new Promise((r) => (go = () => r({ ok: true, quiz: QUIZ })));
    const pending = app.fromOverlay({ type: Msg.QUIZ_REQUEST, paragraph_text: TEXT }, 1, sid);
    while (!go) await new Promise((r) => setTimeout(r, 1));
    await stop(app);
    go();
    assert.equal((await pending).ok, false);
    assert.equal((await app.fromOverlay({ type: Msg.QUIZ_SHOWN, quiz: QUIZ, paragraph_text: TEXT }, 1, sid)).ok, false);
    assert.deepEqual(await app.db.getAllQuizzes(), []);
  });
}

test('返事を待つ間に終わったら、うんちくも問いの答えも渡さず、問いを残さない', async () => {
  for (const [type, extra, reply] of [
    [Msg.TRIVIA_REQUEST, { paragraph_text: `活動写真館と電気ブラン。${TEXT}` }, (n) => ({ ok: true, trivia: { term: JSON.parse(n.sent[0][1]).terms[0], text: '作りもののうんちく。', sure: true } })],
    [Msg.ASK_REQUEST, { question: '作りものの問い', selection: '作りもの' }, () => ({ ok: true, answer: '作りものの答え' })],
  ]) {
    for (const stop of [null, (app) => app.end()]) {
      const { app, n } = await setup();
      await app.fromMenu(A);
      let go;
      n.reply = () => new Promise((r) => (go = () => r(reply(n))));
      const pending = app.fromOverlay({ type, ...extra }, 1, n.sid);
      while (!go) await new Promise((r) => setTimeout(r, 1));
      await stop?.(app);
      go();
      assert.equal((await pending).ok, !stop, `${type} ${stop ? '終わったあと' : '計測中'}`);
      assert.equal((await app.db.getAllQuestions()).length, !stop && type === Msg.ASK_REQUEST ? 1 : 0);
    }
  }
});

test('問いも、送る直前に終わったら送らない', async () => {
  const { app, n } = await setup();
  await app.fromMenu(A);
  let ending = null;
  n.onSql = async (_s, p) => {
    if (!ending && p.includes('install_id')) {
      ending = app.end();
      await new Promise((r) => setTimeout(r, 20));
    }
  };
  const r = await app.fromOverlay({ type: Msg.ASK_REQUEST, question: '作りものの問い', selection: '作りもの' }, 1, n.sid);
  await ending;
  assert.ok(ending, '送る所まで来ていない');
  assert.equal(r.ok, false);
  assert.deepEqual(n.sent, []);
});

test('本を確かめられないまま 3 分たったら、無操作と同じに閉じる(いつまでも計測中にしない)', async (t) => {
  const { app } = await setup();
  await app.fromMenu(A);
  await app.tick();
  await app.onUnsure(1);
  const real = Date.now;
  t.after(() => void (Date.now = real));
  Date.now = () => real() + 2 * 60_000;
  assert.equal(await app.tick(), false);
  await app.onWatchdog();
  assert.ok(await app.getCurrent());
  Date.now = () => real() + 3 * 60_000 + 1_000;
  await app.onWatchdog();
  assert.equal(await app.getCurrent(), null);
  const [s] = await app.db.getAllSessions();
  assert.deepEqual([s.reason, s.read_ms, s.escapes], [EndReason.IDLE, 20_000, 0]);
});

test('同じ窓で始め直したあとに、前の絵から届いた報告・頼みは受けない', async () => {
  const { app, n } = await setup();
  await app.fromMenu(A);
  const old = n.sid;
  await app.onBookChanged(1);
  await app.fromMenu(B);
  assert.notEqual(n.sid, old);
  const page = { type: Msg.REPORT, event: EventType.PAGE_READ, payload: { words: 500, ms: 30_000, d: 0.5, turn: 1 } };
  await app.fromOverlay(page, 1, old);
  await app.fromOverlay({ type: Msg.REPORT, event: EventType.HINT_SHOWN, payload: { hint_id: 'x' } }, 1, old);
  for (const type of [Msg.QUIZ_REQUEST, Msg.TRIVIA_REQUEST, Msg.QUIZ_SHOWN]) {
    assert.equal((await app.fromOverlay({ type, paragraph_text: TEXT, quiz: QUIZ }, 1, old)).ok, false, type);
  }
  const s = await app.getCurrent();
  assert.deepEqual([s.page_url, s.pace_samples.length, s.hints_shown], [B.key, 0, 0]);
  assert.deepEqual(n.sent, []);
  await app.fromOverlay(page, 1, n.sid); // いまの絵からなら受ける
  assert.equal((await app.getCurrent()).pace_samples.length, 1);
});

test('めくり: 本を確かめられない間・前のセッションのものは数えない', async () => {
  const { app, n } = await setup();
  await app.fromMenu(A);
  const old = n.sid;
  assert.equal(await app.onTurn(1, old), true);
  await app.onUnsure(1);
  assert.equal(await app.onTurn(1, old), false);
  await app.onFront(A);
  assert.equal(await app.onTurn(1, old), true);
  await app.onBookChanged(1);
  await app.fromMenu(B);
  assert.equal(await app.onTurn(1, old), false);
  assert.equal(await app.onTurn(1, n.sid), true);
});
