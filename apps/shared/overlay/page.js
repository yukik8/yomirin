// 殻が読んだページ(rs_page: 本文の枠を撮って Vision で読んだ列か行・#75)を、段落・見出し・語数に直す。
// DOM にも殻にも触らない(node でテストできる)。
//
// 縦書き: 列の幅の中央値を1字の大きさとし、列の上の端が1字の 0.6 倍以上下がっていれば字下げ = 段落の始まり。
//         前の列が下の端より 1.5 字以上手前で終わっていれば、次の列から新しい段落。
//         ふつうより 1.3 倍以上太い列は見出しの字(段落を分ける)。
//         段落の番号(p)が付いていれば(EPUB を字のまま取ったとき)、位置では分けずに、それを使う。
// 横書き: 文書読み取りの段落(p)ごと。ふつうより 1.3 倍以上高い行は見出しの字。
// 見出し: ページの最初の2段落のうち、大きい字の 30 字以内の段落(拡張の chapterHeading と同じ目安)。

import { countWords } from '../../../extension/src/content/book-text.js';

const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b);
  if (s.length === 0) return 0;
  const m = Math.floor(s.length / 2);
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};

/**
 * @param {{ vertical: boolean, lines: { t: string, l: number, top: number, r: number, b: number, p?: number }[] }} page
 * @returns {{ vertical: boolean, paragraphs: { text: string, words: number, big: boolean, rect: object }[],
 *   words: number, heading: string, text: string }}
 */
export function parsePage(page) {
  const vertical = page?.vertical === true;
  const lines = (page?.lines ?? []).filter((l) => typeof l?.t === 'string' && l.t.trim() && Number.isFinite(l.l));
  const out = { vertical, paragraphs: [], words: 0, heading: '', text: '' };
  if (lines.length === 0) return out;

  const size = (l) => (vertical ? l.r - l.l : l.b - l.top); // 字の大きさ(縦書きは列の幅・横書きは行の高さ)
  const em = median(lines.map(size));
  const big = (l) => em > 0 && size(l) >= em * 1.3;
  const normal = lines.filter((l) => !big(l));
  const head = Math.min(...(normal.length ? normal : lines).map((l) => (vertical ? l.top : l.l)));
  const foot = Math.max(...(normal.length ? normal : lines).map((l) => (vertical ? l.b : l.r)));

  const groups = [];
  let cur = null;
  let prev = null;
  for (const l of lines) {
    let start;
    if (!cur) start = true;
    else if (big(l) !== big(prev)) start = true;
    else if (Number.isFinite(l.p) && Number.isFinite(prev.p)) start = l.p !== prev.p;
    else if (vertical) start = l.top - head >= em * 0.6 || foot - prev.b >= em * 1.5;
    else start = l.p !== prev.p;
    if (start) {
      cur = { lines: [], big: big(l) };
      groups.push(cur);
    }
    cur.lines.push(l);
    prev = l;
  }

  for (const g of groups) {
    const text = g.lines.map((l) => l.t.trim()).join(vertical ? '' : ' ');
    const rect = {
      left: Math.min(...g.lines.map((l) => l.l)),
      top: Math.min(...g.lines.map((l) => l.top)),
      right: Math.max(...g.lines.map((l) => l.r)),
      bottom: Math.max(...g.lines.map((l) => l.b)),
    };
    out.paragraphs.push({ text, words: countWords(text), big: g.big, rect });
  }
  out.words = out.paragraphs.reduce((a, p) => a + p.words, 0);
  out.text = out.paragraphs.map((p) => p.text).join('\n');
  const h = out.paragraphs.slice(0, 2).find((p) => p.big && p.text.length <= 30);
  out.heading = h?.text ?? '';
  return out;
}
