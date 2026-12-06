// 前の回から持ち越す式(#6)。書き出した CSV(frames と pages)から、その回の十分統計量を作り直す。
// ブラウザでも node でも動く(DOM・localStorage に触らない。覚えるのは lab.js)

import { FEATURES, vectorOf, sessionStats, pruneSessions } from './signals.js';

// 組み方の種類(横書き・縦書き × 1ページ・見開き)。目の向きと読み進みの関係がまるで違うので、式は種類ごとに分ける。
// 横書きは行が上から下へ進み、縦書きは列が右から左へ進んで列の中で目が上下する。横書きの式を縦書きに使うと、
// 列の中の目の上下を読み進みと取り違え、帯が列をまたいで左右に動く(12/06)。見開きは2ページ目で目が横へ跳ぶ。
// 組み方を覚えていない前の回(12/06 より前)は、どれも横書き・1ページ
export const kindOf = (layout) => `${layout?.vertical ? 'v' : 'h'}${layout?.spread ? 2 : 1}`;
export const KIND_NAME = { h1: '横書き', v1: '縦書き', h2: '横書き・見開き', v2: '縦書き・見開き' };
// 前の回の印: 横書き・1ページはその回の印のまま(前からの形)、ほかは種類を付ける
export const idOf = (session, kind) => (kind === 'h1' ? session : `${session}-${kind}`);
export const sessionOf = (s) => s.session ?? s.id;

// 覚えておく回を、種類ごとに新しい回から keepPages ページぶんまでに切る(keep の印の回は残す)
export function pruneByKind(sessions, P, keep = []) {
  const kinds = [...new Set(sessions.map((s) => kindOf(s.layout)))];
  return kinds.flatMap((k) => {
    const g = sessions.filter((s) => kindOf(s.layout) === k);
    return pruneSessions(g, P, g.find((s) => keep.includes(s.id))?.id ?? null);
  });
}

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
  // 組み方: 新しい書き出しはページごと(pages の vertical・spread)、前の書き出しは書き出したときの設定(frames の欄)
  const meta = frameRows[0] ?? {};
  const flag = (v, fallback) => (v === 'true' || v === 'false' ? v === 'true' : fallback === 'true');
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
    vertical: flag(r.vertical, meta.vertical),
    spread: flag(r.spread, meta.spread),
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

// 1回ぶんを組み方の種類ごとに [{ id, session, at, layout, sets }]。session は CSV の session 欄(実験室が書き出す)が
// あればそれ、無ければ名前の時刻。同じ回を二度読んでも、同じ id で置き換わる(足し算が二重にならない)。
// 使えるページの無い種類は返さない
export function sessionsOfCsv(stem, framesText, pagesText, at = timeOfStem(stem)) {
  const frameRows = parseCsv(framesText);
  const pages = pagesOfRows(frameRows, parseCsv(pagesText));
  const session = frameRows[0]?.session || stem;
  return [...new Set(pages.map(kindOf))]
    .map((kind) => {
      const mine = pages.filter((p) => kindOf(p) === kind);
      const sets = {};
      for (const set of Object.keys(FEATURES)) {
        const s = sessionStats(mine, set);
        if (s) sets[set] = s;
      }
      return { id: idOf(session, kind), session, at: at ?? 0, layout: { vertical: kind[0] === 'v', spread: kind[1] === '2' }, sets, from: 'csv' };
    })
    .filter((s) => Object.keys(s.sets).length);
}
