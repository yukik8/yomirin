// 前の回から持ち越す式(#6)。書き出した CSV(frames と pages)から、その回の十分統計量を作り直す。
// ブラウザでも node でも動く(DOM・localStorage に触らない。覚えるのは lab.js)

import { FEATURES, vectorOf, sessionStats } from './signals.js';

// 書き出しの csv() の逆(" で囲んだ欄の , と "" を戻す)
export function parseCsv(text) {
  const rows = [];
  let row = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length; i += 1) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') [cell, i] = [cell + '"', i + 1];
      else if (c === '"') quoted = false;
      else cell += c;
    } else if (c === '"') quoted = true;
    else if (c === ',') [row, cell] = [[...row, cell], ''];
    else if (c === '\n' || c === '\r') {
      if (c === '\r' && text[i + 1] === '\n') i += 1;
      rows.push([...row, cell]);
      [row, cell] = [[], ''];
    } else cell += c;
  }
  if (cell || row.length) rows.push([...row, cell]);
  const [head = [], ...body] = rows.filter((r) => r.length > 1 || r[0]);
  return body.map((r) => Object.fromEntries(head.map((k, i) => [k, r[i] ?? ''])));
}

const num = (v) => (v === '' || v == null ? null : Number(v));
const isNum = (v) => /^-?\d+(\.\d+)?(e-?\d+)?$/i.test(v);

// 実験室がページに残すのと同じ形にする: on は「画面にあり・顔があり・まぶたが閉じていない」コマ
export const pagesOfCsv = (framesText, pagesText) => pagesOfRows(parseCsv(framesText), parseCsv(pagesText));

function pagesOfRows(frameRows, pageRows) {
  const frames = frameRows.map((r) => {
    const f = { face: r.face === 'true' };
    for (const [k, v] of Object.entries(r)) if (isNum(v)) f[k] = Number(v);
    const x = Object.fromEntries(Object.entries(FEATURES).map(([set, names]) => [set, vectorOf(f, names)]));
    return { t: num(r.t), on: r.onScreen === 'true' && f.face && r.lidShut !== 'true', away: r.onScreen === 'false', x, truth: num(r.truth) };
  });
  const pages = pageRows.map((r) => ({
    unit: num(r.unit),
    start: num(r.start),
    end: num(r.end),
    guided: r.guided === 'true',
    skip: r.skip === 'true',
    awayMs: num(r.awayMs) ?? 0,
    fill: num(r.fill) ?? 1,
    chars: num(r.chars),
  }));
  for (const p of pages) p.frames = frames.filter((f) => f.t >= p.start && (p.end == null || f.t < p.end));
  return pages;
}

// 書き出した名前 eyes-20261205-1746-frames.csv の 20261205-1746(書き出した時刻)
export const stemOf = (name) => name.match(/(\d{8}-\d{4})-(frames|pages)\.csv$/)?.[1] ?? null;
export function timeOfStem(stem) {
  const m = stem?.match(/^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})/);
  return m ? new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]).getTime() : null;
}

// 1回ぶん { id, at, sets }。id は CSV の session 欄(実験室が書き出す)があればそれ、無ければ名前の時刻。
// 同じ回を二度読んでも、同じ id で置き換わる(足し算が二重にならない)
export function sessionOfCsv(stem, framesText, pagesText, at = timeOfStem(stem)) {
  const frameRows = parseCsv(framesText);
  const pages = pagesOfRows(frameRows, parseCsv(pagesText));
  const id = frameRows[0]?.session || stem;
  const sets = {};
  for (const set of Object.keys(FEATURES)) {
    const s = sessionStats(pages, set);
    if (s) sets[set] = s;
  }
  return { id, at: at ?? 0, sets, from: 'csv' };
}
