// 読む速さの標本(page_read)の、1ページ分の語数と滞在時間(#65)。
// めくりの合図(rs_page_turn)が、新しいページより先に届いても後に届いても、読んでいたページの語数を返すか。
//
//   node --test "tests/extension/*.test.mjs"

import { test } from 'node:test';
import assert from 'node:assert/strict';

import { createPageSampler } from '../../extension/src/content/page-sample.js';

function clock(t = 0) {
  const c = { t, now: () => c.t, go: (ms) => (c.t += ms) };
  return c;
}

const A = { words: 300, idxs: [3, 4, 5, 6] }; // 前のページ
const B = { words: 280, idxs: [7, 8, 9] }; // 新しいページ

test('合図が新しいページのあとに届く(前のページはもう見えていない): 前のページの語数を使う(#65 の本物)', () => {
  const c = clock();
  const s = createPageSampler(c.now);
  s.see(A.words, A.idxs);
  c.go(10_000);
  s.see(0, []); // 前のページの段落が見えなくなった
  c.go(150);
  const r = s.cut(); // ここで rs_page_turn。見えている段落は無い
  assert.equal(r.words, A.words);
  assert.deepEqual(r.idxs, A.idxs);
  assert.equal(r.ms, 10_150);
  assert.equal(r.heldMs, 10_000);
  assert.equal(r.interrupted, false);
  // 新しいページの段落は、監視に入ってから(0.4秒後)見える
  c.go(400);
  s.see(B.words, B.idxs);
  c.go(12_000);
  const r2 = s.cut();
  assert.equal(r2.words, B.words);
  assert.equal(r2.ms, 12_400);
});

test('新しいページが先に見えた(初めての段落・seen)あとで合図が届く: 前のページの語数を使う', () => {
  const c = clock();
  const s = createPageSampler(c.now);
  s.see(A.words, A.idxs);
  c.go(10_000);
  s.see(B.words, B.idxs); // 入れ替わった
  c.go(300);
  assert.equal(s.cut().words, A.words);
  // 合図の前の 0.3 秒は前のページの側で数えたが、次のページは合図から数え直す
  c.go(9_000);
  assert.equal(s.cut().words, B.words);
});

test('合図が新しいページより先に届く: 次のページに、前のページの残りを持ち越さない', () => {
  const c = clock();
  const s = createPageSampler(c.now);
  s.see(A.words, A.idxs);
  c.go(10_000);
  assert.equal(s.cut().words, A.words); // まだ前のページが見えている
  c.go(100);
  s.see(B.words, B.idxs);
  c.go(10_000);
  const r = s.cut();
  assert.equal(r.words, B.words);
  assert.equal(r.heldMs, 10_000);
});

test('前後のページが一瞬重なって見えても、その語数(足し合わせ)は使わない', () => {
  const c = clock();
  const s = createPageSampler(c.now);
  s.see(A.words, A.idxs);
  c.go(8_000);
  s.see(A.words + B.words, [...A.idxs, ...B.idxs]);
  c.go(50);
  s.see(B.words, B.idxs);
  c.go(200);
  assert.equal(s.cut().words, A.words);
});

test('同じ段落が見えている間は、途中で変化の知らせが挟まっても時間を合わせて数える', () => {
  const c = clock();
  const s = createPageSampler(c.now);
  s.see(A.words, A.idxs);
  c.go(4_000);
  s.see(290, A.idxs.slice(1)); // 1段落だけ一瞬外れた
  c.go(5_000);
  s.see(A.words, A.idxs); // 作り直された要素が見えた(段落は同じ)
  c.go(4_000);
  const r = s.cut();
  assert.equal(r.words, A.words);
  assert.equal(r.heldMs, 8_000);
});

test('見えた段落が無いページは 0 語(送らない)', () => {
  const c = clock();
  const s = createPageSampler(c.now);
  c.go(5_000);
  const r = s.cut();
  assert.equal(r.words, 0);
  assert.deepEqual(r.idxs, []);
  assert.equal(r.ms, 5_000);
});

test('タブが隠れたページは離脱あり。次のページには持ち越さない', () => {
  const c = clock();
  const s = createPageSampler(c.now);
  s.see(A.words, A.idxs);
  c.go(3_000);
  s.hide();
  c.go(3_000);
  assert.equal(s.cut().interrupted, true);
  c.go(5_000);
  assert.equal(s.cut().interrupted, false);
});

test('ページを開いた時刻はめくりの合図で進む(読む速さに合わせた出し方の起点)', () => {
  const c = clock(1_000);
  const s = createPageSampler(c.now);
  assert.equal(s.startedAt, 1_000);
  c.go(7_000);
  s.cut();
  assert.equal(s.startedAt, 8_000);
});
