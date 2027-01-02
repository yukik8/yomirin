// めくるたびの突然クイズの抽選の記録(#60)。実際に使った確率と、0 のときの理由。
//
//   node --test "tests/extension/*.test.mjs"

import { test } from 'node:test';
import assert from 'node:assert/strict';

import { lateTrivia, quizOdds } from '../../extension/src/content/draw.js';
import { EventType, DRAW_WHY, drawDetail } from '../../extension/src/core/events.js';
import { PAGE_EVENTS, RETENTION, THETA_MAX } from '../../extension/src/core/config.js';

const q = PAGE_EVENTS.quiz;
const base = {
  theta: 4,
  busy: false,
  turns: PAGE_EVENTS.minTurns + 1,
  minTurns: PAGE_EVENTS.minTurns,
  stock: true,
  sinceQuizMs: q.minGapMs,
  minGapMs: q.minGapMs,
  maxP: q.maxP,
  scale: 4 / THETA_MAX,
};

test('出せるときの確率は maxP × θ/θmax(デモで 1 を超えても 1 まで)', () => {
  assert.deepEqual(quizOdds(base), { p: q.maxP * (4 / THETA_MAX), why: null });
  assert.deepEqual(quizOdds({ ...base, theta: THETA_MAX, scale: 2 * 8 }), { p: 1, why: null });
});

test('0 になる理由を、θ=0 → ほかの演出中 → めくりが少ない → 問いが無い → 間が無い の順に1つ', () => {
  assert.deepEqual(quizOdds({ ...base, theta: 0, busy: true, stock: false }), { p: 0, why: 'theta0' });
  assert.deepEqual(quizOdds({ ...base, busy: true, turns: 0 }), { p: 0, why: 'busy' });
  assert.deepEqual(quizOdds({ ...base, turns: PAGE_EVENTS.minTurns, stock: false }), { p: 0, why: 'early' });
  assert.deepEqual(quizOdds({ ...base, stock: false, sinceQuizMs: 0 }), { p: 0, why: 'no_stock' });
  assert.deepEqual(quizOdds({ ...base, sinceQuizMs: q.minGapMs - 1 }), { p: 0, why: 'gap' });
  // 理由は記録に残してよい語の中だけ
  for (const s of [{ theta: 0 }, { busy: true }, { turns: 0 }, { stock: false }, { sinceQuizMs: 0 }]) {
    assert.ok(DRAW_WHY.includes(quizOdds({ ...base, ...s }).why));
  }
});

test('記録に残すのは めくりの回数・確率・決まった語の理由・当たったか だけ', () => {
  assert.deepEqual(drawDetail({ turn: 5, p: 0.125, why: null, hit: true }), { turn: 5, p: 0.125, why: null, hit: true });
  assert.deepEqual(drawDetail({ turn: 3, p: 0, why: 'gap', hit: false }), { turn: 3, p: 0, why: 'gap', hit: false });
  assert.deepEqual(drawDetail({ turn: 3, p: 1 / 3, why: 'gap' }).p, 0.3333);
  // 範囲の外・文字列・知らない理由・余計な項目は残さない
  assert.deepEqual(drawDetail({ turn: -1, p: 2, why: '本文の一節', hit: 'yes', text: '本文' }), { turn: null, p: null, why: null, hit: false });
  assert.deepEqual(drawDetail({ turn: 1, p: '0.5' }).p, null);
  assert.deepEqual(drawDetail(undefined), { turn: null, p: null, why: null, hit: false });
});

test('作っている間にめくられたうんちく: 1回なら今のページで出し、2回なら捨てる(#106)', () => {
  const { carryTurns } = PAGE_EVENTS.paced;
  const calm = { carryTurns, item: { bearAt: 1_000, askedAt: 2_000 }, lastBearAt: 1_000, leftAt: 500 };
  assert.equal(lateTrivia({ ...calm, turned: 0, free: true }), 'carry');
  assert.equal(lateTrivia({ ...calm, turned: 1, free: true }), 'show');
  assert.equal(lateTrivia({ ...calm, turned: 1, free: false }), 'drop');
  assert.equal(lateTrivia({ ...calm, turned: 2, free: true }), 'drop');
  // 頼んだあとに、ほかのくま・章や読了の演出が出た/本を離れた
  assert.equal(lateTrivia({ ...calm, turned: 1, free: true, lastBearAt: 2_500 }), 'drop');
  assert.equal(lateTrivia({ ...calm, turned: 1, free: true, leftAt: 2_500 }), 'drop');
});

test('めくるたびの抽選は細かい計測として 180 日で消す', () => {
  assert.equal(EventType.QUIZ_DRAW, 'quiz_draw');
  assert.ok(RETENTION.detailEventTypes.includes(EventType.QUIZ_DRAW));
});
