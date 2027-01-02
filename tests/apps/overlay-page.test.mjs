// 殻が読んだページを、段落・見出し・語数に直す(apps/shared/overlay/page.js・#75)。文字は作りもの。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parsePage } from '../../apps/shared/overlay/page.js';

// 縦書きの列: 右から左に並ぶ。幅 20pt(1字)・上の端 100pt・下の端 700pt
const col = (x, t, { top = 100, b = 700, w = 20 } = {}) => ({ t, l: x, top, r: x + w, b });

test('縦書き: 字下げで段落を分け、短く終わった列の次から新しい段落', () => {
  const p = parsePage({
    vertical: true,
    lines: [
      col(900, 'あいうえお'), // 前のページからの続き(字下げなし)
      col(870, 'かきく', { b: 400 }), // 短く終わる → 段落の終わり
      col(840, 'さしすせそ', { top: 120 }), // 字下げ
      col(810, 'たちつてと'),
      col(780, 'なにぬねの', { top: 120 }), // 字下げ
    ],
  });
  assert.deepEqual(p.paragraphs.map((x) => x.text), ['あいうえおかきく', 'さしすせそたちつてと', 'なにぬねの']);
  assert.equal(p.words, 23);
  assert.equal(p.heading, '');
  assert.deepEqual(p.paragraphs[1].rect, { left: 810, top: 100, right: 860, bottom: 700 });
});

test('縦書き: 段落の番号が付いていれば、字下げが無くても・字下げがあっても、番号で分ける', () => {
  const p = parsePage({
    vertical: true,
    lines: [
      { ...col(400, '朝の駅で古い傘をひろった'), p: 0 },
      { ...col(370, '鈴がついていた'), p: 0 },
      { ...col(340, '雨が降りはじめた'), p: 1 }, // 前の列が下まで届いていて、字下げも無い
      { ...col(310, '「では、借ります」', { top: 140 }), p: 1 }, // 引用で下げた行
    ],
  });
  assert.deepEqual(p.paragraphs.map((x) => x.text), ['朝の駅で古い傘をひろった鈴がついていた', '雨が降りはじめた「では、借ります」']);
});

test('縦書き: 太い列(大きい字)はページの初めなら見出し', () => {
  const p = parsePage({
    vertical: true,
    lines: [col(900, '第二章', { w: 32, top: 200, b: 320 }), col(850, 'あいうえお', { top: 120 }), col(820, 'かきくけこ')],
  });
  assert.equal(p.heading, '第二章');
  assert.equal(p.paragraphs.length, 2);
  assert.equal(p.paragraphs[0].big, true);
});

test('横書き: 文書読み取りの段落ごと。高い行は見出し', () => {
  const row = (y, t, p, h = 16) => ({ t, l: 100, top: y, r: 600, b: y + h, p });
  const page = parsePage({
    vertical: false,
    lines: [row(80, 'Chapter 3', 0, 26), row(140, 'It was a bright', 1), row(160, 'cold day.', 1), row(190, 'Then he left.', 2)],
  });
  assert.deepEqual(page.paragraphs.map((x) => x.text), ['Chapter 3', 'It was a bright cold day.', 'Then he left.']);
  assert.equal(page.heading, 'Chapter 3');
});

test('空や壊れた入力でも落ちない', () => {
  assert.deepEqual(parsePage(null), { vertical: false, paragraphs: [], words: 0, heading: '', text: '' });
  assert.equal(parsePage({ vertical: true, lines: [{ t: '' }, { t: 'あ' }] }).words, 0);
});
