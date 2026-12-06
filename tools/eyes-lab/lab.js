// 目の実験室(#6)の画面。カメラ → Face Landmarker → signals.js → 表示・ラベル・判定・書き出し。
// 映像はこのページの中で数字にするだけで、保存も送信もしない(書き出すのは数字の CSV だけ)。

import { EYES, frameOf, createTracker, FEATURES, vectorOf, fitProgress, gateOf, evaluate, predict, median, speedOf, createFollower, usable, createReturns, tuneSample, tuneReturns, createLineTracker, sessionStats, pastOf } from './signals.js';
import { sessionsOfCsv, stemOf, kindOf, KIND_NAME, idOf, sessionOf, pruneByKind } from './learned.js';
import { paginate, pageOfPlace, bookOfText, widthOf } from './layout.js';
import { createGaze } from './gaze.js';

const MP = 'https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@1.2.3';
const MODEL = 'https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task';

const LABELS = [
  ['1', 'top', '上の行'],
  ['2', 'bottom', '下の行'],
  ['3', 'left', '左ページ'],
  ['4', 'right', '右ページ'],
  ['5', 'off', '画面の外'],
  ['6', 'sleepy', '眠いふり'],
  ['7', 'yawn', 'あくび'],
];
const NAME = Object.fromEntries(LABELS.map(([, k, n]) => [k, n]));
const READING = new Set(['', 'top', 'bottom', 'left', 'right']);
const SETS = ['eyes', 'base', 'plus', 'gaze', 'eyes_gaze'];
const perSet = (v) => Object.fromEntries(SETS.map((k) => [k, typeof v === 'function' ? v() : v]));

const $ = (id) => document.getElementById(id);
const clamp = (v, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, v));
const pct = (v) => (v == null ? '—' : `${Math.round(v * 100)}%`);
const num = (v, d = 2) => (v == null || !Number.isFinite(v) ? '—' : v.toFixed(d));

// ---- 設定(このブラウザに覚える) ------------------------------------------

const opt = {
  book: 'ginga',
  vertical: false,
  spread: false,
  fs: 20,
  fps: 6,
  res: 640,
  show: true,
  guided: false,
  speed: 0, // なぞる速さ(字/秒)。0 は、ふつうに読んだページから測った速さ
  set: 'eyes_gaze',
  band: 'lines', // 帯の出し方: lines は行で追う(戻りと行の字数)、both は時間と目(リッジ)を合わせた推定
  gaze: true, //  視線のモデル BlazeGaze を回す(組 gaze・eyes_gaze)
  flip: false,
  note: '',
  places: {}, // 本ごとに、読んでいた所(開き直すと、そこから)
  ...JSON.parse(localStorage.getItem('eyes-lab') || '{}'),
};
// 版3: 帯を「行で追う」に、目の数字の既定を eyes_gaze にした(12/05 の結果。前に覚えたものを引き継がない)
if (opt.v !== 3) Object.assign(opt, { v: 3, set: 'eyes_gaze', band: 'lines' });
const save = () => localStorage.setItem('eyes-lab', JSON.stringify(opt));

// 書き出す名前と、この回の印に使う時刻(20261206-1530)
const p2 = (n) => String(n).padStart(2, '0');
const stampOf = (d) => `${d.getFullYear()}${p2(d.getMonth() + 1)}${p2(d.getDate())}-${p2(d.getHours())}${p2(d.getMinutes())}`;

// 前の回から持ち越す式: 回ごとの十分統計量(目の数字の和と積の和。コマも映像も持たない)をこのブラウザに覚える。
// 同じ場所・同じカメラなら、この回の1ページ目から「目だけ」の式が使える(signals.js の pastOf)
const LEARNED = 'eyes-lab-learned';
const learnedSaved = () => JSON.parse(localStorage.getItem(LEARNED) || 'null')?.sessions ?? [];
function learnedSave(sessions) {
  try {
    localStorage.setItem(LEARNED, JSON.stringify({ v: 1, sessions }));
    return true;
  } catch {
    return false;
  }
}

// ---- 状態 -----------------------------------------------------------------

const S = {
  running: false,
  landmarker: null,
  delegate: '',
  stream: null,
  t0: performance.now(),
  due: 0, //       次のコマを処理する時刻
  lastT: null,
  tracker: createTracker(EYES),
  frames: [],
  seconds: [],
  events: [],
  pages: [], //    ページ(見開きなら2ページ)ごとの記録。signals.js の page の形
  log: null, //    いま開いているページの記録
  visited: new Set(),
  label: '',
  changeT: 0, //   ラベルを変えた・めくった時刻(直後の1秒は判定に入れない)
  eps: [], //      ラベルの区間 { label, start, end }
  models: perSet(null),
  gates: perSet(null),
  evals: perSet(null),
  recent: perSet(() => []),
  est: perSet(null), //       目だけの推定(直近1秒の中央値)
  both: createFollower(), //  時間と目を合わせた推定(帯に出すのはこれ)
  time: createFollower(), //  時間だけ(比べるため)
  pace: null, //              ふだんの速さ(ページ/秒)
  ret: createReturns(), //    行末の戻り(しきい値の倍率は、ふつうに読んでめくるたびに合わせ直す)
  tuneRatios: [], //          合わせ直しの材料(前に動かしてからの、戻り ÷ 行)
  lt: null, //                行で追う(ページごと)
  ltV: null, //               そのいまの値 { x, line, sd }
  infer: [],
  gaze: createGaze(), //      視線のモデル(gaze.js)
  gazeMs: [],
  gazeNote: 'カメラを始めると読む',
  procT: [],
  saved: true,
  session: { id: `${stampOf(new Date())}-${p2(new Date().getSeconds())}`, at: Date.now() }, // この回の印
  past: perSet(null), //      前の回から持ち越した統計量(pastOf の返り)
  guide: null,
  now: null,
  f: null,
  res: null,
};
const now = () => performance.now() - S.t0;

let books = [];
let book = null;
let L = null; //       組み方 { perLine, perPage, slots, ... }
let pages = [];
let units = [];
let unit = 0;
let lineEls = []; //   [ページ][行] の要素

// ---- 本と組み方 -------------------------------------------------------------

// 自分の文章: 貼った文章はこのブラウザ(localStorage)にだけ置く。CSV には本の名前 mine と字数しか出さない
const MINE = 'eyes-lab-mine';
const mineSaved = () => JSON.parse(localStorage.getItem(MINE) || 'null');
function mineBook(text = mineSaved()?.text, title = mineSaved()?.title) {
  const b = bookOfText(text, title);
  if (!b.chapters[0].paras.length) {
    b.title = '自分の文章';
    b.empty = true;
    b.chapters[0].paras = ['右の設定の「本」で「自分の文章」を選んだまま、下の欄に読みたい文章を貼るか、ファイルを開いてください。'];
  }
  return b;
}

// 題は貼った文章から取るので、HTML として入れない
function bookOptions() {
  const sel = $('bookSel');
  sel.replaceChildren(
    ...books.map((b) => new Option(b.id !== 'mine' ? `${b.title}(${b.author})` : b.empty ? '自分の文章' : `自分の文章(${b.title})`, b.id)),
  );
  sel.value = opt.book;
}

async function loadBooks() {
  const res = await fetch('./books.json');
  books = [...(await res.json()).books, mineBook()];
  if (!books.some((b) => b.id === opt.book)) opt.book = books[0].id;
  bookOptions();
  book = books.find((b) => b.id === opt.book);
}

function placeOfUnit() {
  const p = units[unit]?.[0];
  const first = p?.find((l) => l.para >= 0) ?? p?.[0];
  return first ? { chapter: first.chapter, para: first.para, at: first.at } : null;
}

// place: その所を含むページを開く(既定はいまのページ。null は本の頭)
function relayout(place = placeOfUnit()) {
  const stage = $('stage').getBoundingClientRect();
  const slots = opt.spread ? 2 : 1;
  const gap = 18;
  const pad = 44;
  const fs = opt.fs;
  const lh = Math.round(fs * 1.9);
  const pageH = Math.floor(stage.height - 36);
  const pageW = Math.floor(Math.min((stage.width - 36 - gap * (slots - 1)) / slots, pageH * 0.72));
  const cw = pageW - pad * 2;
  const ch = pageH - pad * 2 - 14;
  const perLine = Math.max(8, Math.floor((opt.vertical ? ch : cw) / fs));
  const perPage = Math.max(4, Math.floor((opt.vertical ? cw : ch) / lh));
  L = { slots, gap, pad, fs, lh, pageW, pageH, perLine, perPage };
  pages = paginate(book, perLine, perPage);
  units = [];
  for (let i = 0; i < pages.length; i += slots) units.push(pages.slice(i, i + slots));
  unit = place ? Math.min(units.length - 1, Math.floor(pageOfPlace(pages, place) / slots)) : 0;
  render();
}

function render() {
  const el = $('book');
  el.className = `${opt.vertical ? 'v' : 'h'}${opt.spread ? ' spread' : ''}${opt.guided ? ' guiding' : ''}`;
  el.style.setProperty('--fs', `${L.fs}px`);
  el.style.setProperty('--lh', `${L.lh}px`);
  el.style.setProperty('--pad', `${L.pad}px`);
  el.style.gap = `${L.gap}px`;
  el.innerHTML = '';
  lineEls = [];
  for (let s = 0; s < L.slots; s += 1) {
    const lines = units[unit]?.[s] ?? [];
    const page = document.createElement('div');
    page.className = 'page';
    page.style.width = `${L.pageW}px`;
    page.style.height = `${L.pageH}px`;
    const body = document.createElement('div');
    body.className = 'body';
    const els = lines.map((l) => {
      const d = document.createElement('div');
      d.className = `line${l.title ? ' title' : ''}`;
      d.textContent = l.text;
      body.append(d);
      return d;
    });
    lineEls.push(els);
    page.append(body);
    const foot = document.createElement('div');
    foot.className = 'foot';
    const n = unit * L.slots + s + 1;
    foot.textContent = lines.length ? `${n} / ${pages.length}` : '';
    page.append(foot);
    el.append(page);
  }
  opt.places = { ...opt.places, [opt.book]: placeOfUnit() };
  save();
  $('where').textContent = `${book.title} ・ ${opt.vertical ? '縦書き' : '横書き'}${opt.spread ? '・見開き' : ''} ・ 1行 ${L.perLine} 字 × ${L.perPage} 行`;
}

// ページのうち字がある所の割合(0〜1。見開きは2ページで1)
function fillOf() {
  let f = 0;
  for (let s = 0; s < L.slots; s += 1) f += (units[unit]?.[s]?.length ?? 0) / L.perPage;
  return clamp(f / L.slots);
}

// 字数(半角は 0.5 字。なぞる速さ・ふだんの速さは、この字数で測る)
const charsOf = () => (units[unit] ?? []).flat().reduce((a, l) => a + widthOf(l.text), 0);

// 行ごとの字の幅(空行・字の無い行は 0。見開きは2ページぶんを並べる)。行で追うのに使う
function widthsOf() {
  const out = [];
  for (let s = 0; s < L.slots; s += 1) for (let i = 0; i < L.perPage; i += 1) out.push(widthOf(units[unit]?.[s]?.[i]?.text ?? ''));
  return out;
}

// ---- めくりとページの記録 ---------------------------------------------------

function openLog(skip) {
  if (!S.running) return;
  const widths = widthsOf();
  S.textIdx = widths.flatMap((w, i) => (w > 0 ? [i] : [])); // 字のある行の位置(戻りを数える帯)
  S.log = { unit, start: now(), end: null, guided: opt.guided, skip: skip || S.visited.has(unit), awayMs: 0, fill: fillOf(), chars: charsOf(), lines: L.slots * L.perPage, textLines: widths.filter((w) => w > 0).length, returns: 0, geo: geometryOf(), frames: [] };
  // 行で追う: 横書きだけ(縦書きの戻りは下から上への跳びになるはずで、まだ確かめていない)
  S.ret.reset();
  S.lt = opt.vertical ? null : createLineTracker(widths, { perLine: L.perLine, speed: readSpeed(), t0: S.log.start });
  S.ltV = S.lt?.value ?? null;
  S.visited.add(unit);
  S.pages.push(S.log);
  S.changeT = S.log.start;
  S.pace = speedOf(S.pages.filter(sameKind));
  if (S.pace) {
    S.both.open(S.log.start, { speed: S.pace, fill: S.log.fill });
    S.time.open(S.log.start, { speed: S.pace, fill: S.log.fill });
  }
  if (opt.guided) startGuide();
}

// ページが画面のどこにあるか(目の向き → 行を幾何で出すときの材料・#6)。CSS px。画面の上での高さは
// winY + (outerH − innerH) + lineTop(画面が1枚で、ブラウザの帯が上にあるとき)。画面を2枚つなぐと winY は全部の
// 画面を並べた座標になるので、その画面の上の端を引く(scrTop はその画面で使える所の上の端。macOS ではメニューバーの下)。
// 1 CSS px の実寸は分からないので、人・機械ごとの倍率に含めて合わせる。縦書きは行が縦の列になる(lineLeft・lineW が列)
const GEO = ['fs', 'lh', 'perLine', 'perPage', 'spread', 'vertical', 'pageTop', 'pageLeft', 'pageW', 'pageH', 'lineTop', 'lineLeft', 'lineW', 'line2Left', 'innerW', 'innerH', 'outerW', 'outerH', 'winX', 'winY', 'scrW', 'scrH', 'scrTop', 'scrLeft', 'multi', 'dpr', 'zoom', 'camW', 'camH', 'flip'];
function geometryOf() {
  const rect = (el) => el?.getBoundingClientRect() ?? null;
  const n = (v) => (v == null ? null : Math.round(v));
  const first = rect(lineEls[0]?.[0]);
  const page = rect(document.querySelector('#book .page'));
  const video = $('video');
  return {
    fs: L.fs,
    lh: L.lh,
    perLine: L.perLine,
    perPage: L.perPage,
    spread: opt.spread,
    vertical: opt.vertical,
    pageTop: n(page?.top),
    pageLeft: n(page?.left),
    pageW: L.pageW,
    pageH: L.pageH,
    lineTop: n(first?.top),
    lineLeft: n(first?.left),
    lineW: n(opt.vertical ? first?.height : first?.width),
    line2Left: n(rect(lineEls[1]?.[0])?.left),
    innerW: innerWidth,
    innerH: innerHeight,
    outerW: outerWidth,
    outerH: outerHeight,
    winX: screenX,
    winY: screenY,
    scrW: screen.width,
    scrH: screen.height,
    scrTop: screen.availTop ?? null,
    scrLeft: screen.availLeft ?? null,
    multi: screen.isExtended ?? null, // 画面を2枚以上つないでいる(カメラのある画面で読んでいるとは限らない)
    dpr: devicePixelRatio,
    zoom: visualViewport?.scale ?? 1,
    camW: video?.videoWidth || null,
    camH: video?.videoHeight || null,
    flip: opt.flip, // 「pitch の向きを逆に」(入れ違えると、頭の上下が逆に記録される)
  };
}

// めくる直前(最後の1秒)に、帯がページの終わり(字のある所の終わり)まであと何行の所にいたか。
// 最後の行の途中なら 0.5 ほど。正解の要らない、ふつうに読んだページの物差し(key: ln は行で追う、eye は目だけ・位置)
function leftAtTurn(p, key) {
  const per = p.lines ?? L.slots * L.perPage;
  const end = p.frames.filter((f) => f.t >= p.end - 1000 && f[key] != null).map((f) => f[key] * per);
  return end.length ? p.fill * per - median(end) : null;
}

function closeLog(back = false) {
  stopGuide();
  if (!S.log) return;
  const usual = readCharsPerSec(); // このページを入れる前の、ふだんの速さ
  S.log.end = now();
  if (back) S.log.skip = true;
  Object.assign(S.log, { leftLn: leftAtTurn(S.log, 'ln'), leftEye: leftAtTurn(S.log, 'eye'), eyeSet: opt.set });
  // ふつうに読み切ったページで、拾った戻りが字のある行の数とそろうように、しきい値を合わせ直す。
  // 材料にするのは、ふだんの速さで読み、戻りが行の半分以上あったページだけ(眺めているだけ・うとうとのページで下げない)
  if (S.lt && usable(S.log)) {
    const r = tuneSample({ found: S.log.returns, lines: S.log.textLines, chars: S.log.chars, secs: (S.log.end - S.log.start) / 1000, usual });
    S.log.tuned = r != null;
    if (r != null) ({ scale: S.ret.scale, ratios: S.tuneRatios } = tuneReturns(S.ret.scale, [...S.tuneRatios, r]));
  }
  S.log = null;
  refit();
}

function turn(step) {
  const to = unit + step;
  if (to < 0 || to >= units.length) return;
  closeLog(step < 0);
  if (S.running) event({ t: now(), type: step > 0 ? 'turn' : 'back', detail: to });
  unit = to;
  render();
  openLog(step < 0);
}

// ---- なぞる(本当の位置が分かるページ) --------------------------------------

function speed() {
  return opt.speed > 0 ? opt.speed : readSpeed();
}

// ふつうに読んだページの速さ(字/秒)。ページごとの速さの中央値(合計 ÷ 合計にすると、眺めていたページの長い時間が
// ふだんを遅い側へ引き、そのページがしきい値の材料の「ふだんの 0.5〜2 倍」を通りやすくなる)。まだ 20 秒ぶん無ければ null
function readCharsPerSec() {
  const use = S.pages.filter((p) => !p.guided && !p.skip && p.end != null && p.end - p.start > 3000);
  const ms = use.reduce((a, p) => a + (p.end - p.start), 0);
  if (ms <= 20_000) return null;
  return clamp(median(use.map((p) => (p.chars / (p.end - p.start)) * 1000)), 3, 30);
}

// 行で追うに渡す速さ。分からないうちは仮の値
function readSpeed() {
  return readCharsPerSec() ?? EYES.lines.speed;
}

// なぞる速さはページごとに揺らし、途中で一度止める。一定の速さだと「時間だけ」でも当たってしまい、
// 目が効いているかを確かめられない(正解が時間に比例しないページで比べる)
const FACTORS = [0.6, 0.8, 1, 1.25, 1.5];
function startGuide() {
  stopGuide();
  const factor = FACTORS[Math.floor(Math.random() * FACTORS.length)];
  const sp = speed() * factor;
  const steps = lineEls.flatMap((els, s) => els.map((el, i) => ({ s, i, el })));
  const pauseAt = Math.floor(steps.length * (0.3 + Math.random() * 0.4));
  const pauseMs = 2500;
  const plan = [];
  let t = 0;
  steps.forEach((st, k) => {
    if (k === pauseAt) {
      plan.push({ ...st, from: t, to: t + pauseMs, pause: true });
      t += pauseMs;
    }
    const n = widthOf(st.el.textContent);
    const d = n ? (n / sp) * 1000 : 250;
    plan.push({ ...st, from: t, to: t + d });
    t += d;
  });
  S.guide = { t0: now(), plan, total: t, speed: sp, factor };
  if (S.log) Object.assign(S.log, { factor, pauseLine: pauseAt });
  const tick = () => {
    const g = S.guide;
    if (!g) return;
    const t = now() - g.t0;
    for (const st of g.plan) {
      const on = t >= st.from && t < st.to;
      st.el.classList.toggle('guide', on);
      if (on) st.el.style.setProperty('--g', st.pause ? '0%' : `${((t - st.from) / (st.to - st.from)) * 100}%`);
    }
    if (t > g.total + 600) {
      turn(1);
      return;
    }
    g.raf = requestAnimationFrame(tick);
  };
  S.guide.raf = requestAnimationFrame(tick);
}

function stopGuide() {
  if (S.guide?.raf) cancelAnimationFrame(S.guide.raf);
  for (const st of S.guide?.plan ?? []) st.el.classList.remove('guide');
  S.guide = null;
}

// なぞっている位置(ページの上から 0〜1。見開きは2ページで1)
function truthAt(t) {
  const g = S.guide;
  if (!g) return null;
  const tt = t - g.t0;
  const st = g.plan.find((p) => tt >= p.from && tt < p.to) ?? (tt >= g.total ? g.plan.at(-1) : g.plan[0]);
  if (!st) return null;
  const frac = st.pause ? 0 : clamp((tt - st.from) / Math.max(1, st.to - st.from));
  return clamp((st.s + (st.i + frac) / L.perPage) / L.slots);
}

// ---- 読み進みの推定 -----------------------------------------------------------

// 式は組み方の種類ごと(learned.js の kindOf)。この回でも、いまの種類のページだけで当てはめる
const kindNow = () => kindOf(opt);
const sameKind = (p) => kindOf(p.geo) === kindNow();

function refit() {
  const mine = S.pages.filter(sameKind);
  for (const set of SETS) {
    S.models[set] = fitProgress(mine, set, EYES.progress, S.past[set]);
    S.gates[set] = gateOf(S.models[set], mine, set);
    S.evals[set] = evaluate(mine, set);
    S.recent[set] = [];
  }
  keepLearned();
  showJudge();
}

// 前の回の統計量を読み直す(この回は数えない。いまの組み方の種類の回だけ)
function loadPast() {
  const sessions = learnedSaved().filter((s) => sessionOf(s) !== S.session.id && kindOf(s.layout) === kindNow());
  for (const set of SETS) S.past[set] = pastOf(sessions, set, EYES.progress);
  showLearned();
}

// 組み方を変えたら、その種類の前の回と、この回のその種類のページで当てはめ直す
function relearn() {
  loadPast();
  refit();
}

// この回の統計量を、組み方の種類ごとに覚える(めくるたびに置き換える)。この回の式には使わず、次の回から使う
function keepLearned() {
  const own = [];
  for (const kind of new Set(S.pages.map((p) => kindOf(p.geo)))) {
    const pages = S.pages.filter((p) => kindOf(p.geo) === kind);
    const sets = {};
    for (const set of SETS) {
      const s = sessionStats(pages, set);
      if (s) sets[set] = s;
    }
    if (Object.keys(sets).length) own.push({ id: idOf(S.session.id, kind), session: S.session.id, at: S.session.at, layout: pages.at(-1).geo, sets });
  }
  if (!own.length) return;
  const ids = own.map((s) => s.id);
  const kept = pruneByKind([...learnedSaved().filter((s) => !ids.includes(s.id)), ...own], EYES.progress, ids);
  if (!learnedSave(kept)) status('前の回の式を、このブラウザに覚えられませんでした(いっぱい)');
  showLearned(kept);
}

function showLearned(sessions = learnedSaved()) {
  const el = $('learnedNote');
  if (!el) return;
  const past = sessions.filter((s) => sessionOf(s) !== S.session.id);
  const same = past.filter((s) => kindOf(s.layout) === kindNow());
  const p = S.past[opt.set];
  const name = KIND_NAME[kindNow()];
  el.textContent = !past.length
    ? '前の回はまだありません。読み終えたページは、めくるたびにこのブラウザに覚えます'
    : same.length
      ? `覚えている前の回 ${past.length}(いまの「${name}」は ${same.length}。${opt.set} の式に使うのは新しい回から ${p?.sessions ?? 0} 回・${p?.pages ?? 0} ページ)`
      : `覚えている前の回 ${past.length}(いまの「${name}」の回はまだ無い。この回のふつうのページを1ページ読むと帯が出る)`;
}

// 書き出した CSV(frames と pages の組)から前の回を作る。同じ回は置き換える
async function importLearned(files) {
  const by = {};
  for (const f of files) {
    const stem = stemOf(f.name);
    const kind = f.name.endsWith('-frames.csv') ? 'frames' : f.name.endsWith('-pages.csv') ? 'pages' : null;
    if (stem && kind) (by[stem] ??= {})[kind] = f;
  }
  const pairs = Object.entries(by).filter(([, v]) => v.frames && v.pages);
  if (!pairs.length) return status('frames と pages の CSV を組で選んでください(eyes-日付-時刻-frames.csv と -pages.csv)');
  status(`前の記録を読んでいます(${pairs.length} 回)`);
  let sessions = learnedSaved();
  const got = [];
  for (const [stem, v] of pairs) {
    for (const s of sessionsOfCsv(stem, await v.frames.text(), await v.pages.text())) {
      if (sessionOf(s) === S.session.id) continue;
      sessions = [...sessions.filter((x) => x.id !== s.id), s];
      got.push(`${stem} ${KIND_NAME[kindOf(s.layout)]}(${s.sets.eyes?.pages ?? 0} ページ)`);
    }
  }
  sessions = pruneByKind(sessions, EYES.progress, learnedSaved().filter((s) => sessionOf(s) === S.session.id).map((s) => s.id));
  if (!learnedSave(sessions)) return status('このブラウザに覚えられませんでした(いっぱい)');
  relearn();
  status(got.length ? `前の記録を読みました: ${got.join('・')}` : '使えるページのある記録がありませんでした');
}

function bindLearned() {
  $('learnedFiles').addEventListener('change', async (e) => {
    const files = [...(e.target.files ?? [])];
    e.target.value = '';
    if (files.length) await importLearned(files);
  });
  $('learnedClear').addEventListener('click', () => {
    localStorage.removeItem(LEARNED);
    relearn();
    status('前の回の式を消しました(この回のページは、めくるとまた覚えます)');
  });
}

function estimate(set, t, x) {
  const m = S.models[set];
  if (!m || !x) return null;
  const buf = S.recent[set];
  buf.push({ t, v: clamp(predict(m, x)) });
  while (buf.length && buf[0].t < t - EYES.progress.smoothMs) buf.shift();
  return median(buf.map((b) => b.v));
}

// 帯: 時間と目を合わせた位置を真ん中に3行を濃く(「このあたりを読んでいる」)、確からしさ
// (sd × bandScale。片側5行まで)の範囲の行を薄く。自信があるときは3行だけになる
let bandEls = [];
function lineAt(pos) {
  const k = Math.max(0, Math.min(L.slots * L.perPage - 1, Math.floor(pos * L.slots * L.perPage)));
  const s = Math.floor(k / L.perPage);
  return lineEls[s]?.[k - s * L.perPage] ?? null;
}
// 帯の真ん中と幅。gated: 目の式の門(最近のページの終わりで当たっていたか)を帯の色に出す方式
//   lines   行で追う(戻り+行の字数+時間)
//   eyes    目だけ・位置: 目の数字から式で当てた位置(直近1秒の中央値)。時間は使わない。
//           式はめくりの時刻を教師に学ぶので、前の回の式が無ければ、使えるページが minPages(1)たまるまでは出ない
//   returns 目だけ・戻り: このページで拾った行末の戻りの数だけ進める。時間は使わない(横書きだけ)
//   both    時間と目を合わせる(式と速さがそろってから)
function bandValue(per) {
  if (opt.band === 'lines') return S.ltV ? { x: S.ltV.x, sd: S.ltV.sd * per, gated: false } : null;
  if (opt.band === 'eyes') {
    const m = S.models[opt.set], x = S.est[opt.set];
    return m && x != null ? { x, sd: Math.sqrt(m.r2), gated: true } : null;
  }
  if (opt.band === 'returns') {
    if (!S.lt || !S.textIdx?.length) return null;
    const k = S.textIdx[Math.min(S.log.returns, S.textIdx.length - 1)];
    return { x: (k + 0.5) * per, sd: per / EYES.follow.bandScale, gated: false };
  }
  return S.models[opt.set] && S.pace ? { ...S.both.value, gated: true } : null;
}

function showBand() {
  for (const el of bandEls) el.classList.remove('est', 'near', 'closed');
  bandEls = [];
  if (!opt.show || !S.running || !S.log) return;
  const per = 1 / (L.slots * L.perPage);
  const b = bandValue(per);
  if (!b) return;
  const dark = [...new Set([lineAt(b.x - per), lineAt(b.x), lineAt(b.x + per)])].filter(Boolean);
  const span = Math.min(5 * per, b.sd * EYES.follow.bandScale);
  const light = [];
  for (let pos = Math.max(0, b.x - span); pos <= Math.min(1, b.x + span) + 1e-9; pos += per) {
    const el = lineAt(pos);
    if (el && !dark.includes(el) && !light.includes(el)) light.push(el);
  }
  for (const el of dark) el.classList.add('est');
  for (const el of light) el.classList.add('near');
  bandEls = [...dark, ...light];
  // 門で閉じた色にするのは、この回のページで確かめて外れていたときだけ(前の回の式で、まだ1ページも読んでいないときは確かめようがない)
  const g = S.gates[opt.set];
  if (b.gated && g?.of > 0 && !g.open) for (const el of bandEls) el.classList.add('closed');
}

// ---- カメラと1コマ ----------------------------------------------------------

async function createLandmarker() {
  const { FaceLandmarker, FilesetResolver } = await import(`${MP}/vision_bundle.mjs`);
  const files = await FilesetResolver.forVisionTasks(`${MP}/wasm`);
  const make = (delegate) =>
    FaceLandmarker.createFromOptions(files, {
      baseOptions: { modelAssetPath: MODEL, delegate },
      runningMode: 'VIDEO',
      numFaces: 1,
      outputFaceBlendshapes: true,
      outputFacialTransformationMatrixes: true,
    });
  try {
    const lm = await make('GPU');
    S.delegate = 'GPU';
    return lm;
  } catch (e) {
    console.warn('GPU が使えないので CPU にする', e);
    S.delegate = 'CPU';
    return make('CPU');
  }
}

async function start() {
  const btn = $('start');
  if (S.running) return stop();
  btn.disabled = true;
  try {
    status('カメラを開いています…');
    const [w, h] = opt.res === 320 ? [320, 240] : [640, 480];
    S.stream = await navigator.mediaDevices.getUserMedia({ video: { width: { ideal: w }, height: { ideal: h }, facingMode: 'user' }, audio: false });
    const video = $('video');
    video.srcObject = S.stream;
    await video.play();
    if (!S.landmarker) {
      status('顔のモデルを読み込んでいます…(はじめは 20MB ほど)');
      S.landmarker = await createLandmarker();
    }
    await loadGaze();
    S.gaze.reset();
    S.running = true;
    S.lastT = null;
    openLog(true);
    video.requestVideoFrameCallback(loop);
    status(`動いています(${S.delegate}・${video.videoWidth}×${video.videoHeight})`);
    btn.textContent = 'カメラを止める';
    $('export').disabled = false;
  } catch (e) {
    console.error(e);
    status(`使えませんでした: ${e.message}`);
    S.stream?.getTracks().forEach((t) => t.stop());
  } finally {
    btn.disabled = false;
  }
}

// 視線のモデル(TF.js 1.4MB ほど + 重み 0.6MB)。読めなくても、ほかの組は動かす
async function loadGaze() {
  if (!opt.gaze) {
    S.gazeNote = '使わない(設定で入れる)';
    return;
  }
  if (S.gaze.ready) return;
  try {
    status('視線のモデル(BlazeGaze)を読み込んでいます…');
    await S.gaze.load();
    S.gazeNote = `読み込んだ(${S.gaze.backend})`;
  } catch (e) {
    console.warn('視線のモデルが読めない', e);
    S.gazeNote = `読めなかった: ${e.message}`;
  }
}

function stop() {
  closeLog(true);
  S.running = false;
  S.stream?.getTracks().forEach((t) => t.stop());
  S.stream = null;
  $('video').srcObject = null;
  $('start').textContent = 'カメラを始める';
  status('止めました(数字は残っています。書き出せます)');
  showBand();
}

const lumaCanvas = document.createElement('canvas');
lumaCanvas.width = 32;
lumaCanvas.height = 24;
const lumaCtx = lumaCanvas.getContext('2d', { willReadFrequently: true });
function lumaOf(video) {
  lumaCtx.drawImage(video, 0, 0, 32, 24);
  const d = lumaCtx.getImageData(0, 0, 32, 24).data;
  let sum = 0;
  for (let i = 0; i < d.length; i += 4) sum += 0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2];
  return sum / (d.length / 4);
}

function loop(when) {
  if (!S.running) return;
  const video = $('video');
  video.requestVideoFrameCallback(loop);
  // 1秒に fps コマに間引く(カメラのコマの間隔の端数を持ち越して、平均がちょうど fps になるように)
  const iv = 1000 / opt.fps;
  if (when + 8 < S.due) return;
  S.due = S.due + iv < when ? when + iv : S.due + iv;
  const a = performance.now();
  let res;
  try {
    res = S.landmarker.detectForVideo(video, when);
  } catch (e) {
    console.warn(e);
    return;
  }
  const ms = performance.now() - a;
  const t = when - S.t0;
  const f = frameOf(res, { width: video.videoWidth, height: video.videoHeight, luma: lumaOf(video), pitchSign: opt.flip ? -1 : 1 });
  // 視線のモデル: 画面の上の点(較正しない。リッジ回帰の数字の一つにする)
  const g = opt.gaze && S.gaze.ready && f.face ? S.gaze.run(video, res) : null;
  if (g) {
    f.pogX = g.pogX;
    f.pogY = g.pogY;
    S.gazeMs.push(g.ms);
    if (S.gazeMs.length > 120) S.gazeMs.shift();
  }
  const x = Object.fromEntries(SETS.map((set) => [set, vectorOf(f, FEATURES[set])]));
  const out = S.tracker.push(t, f, { progress: S.gates[opt.set]?.open ? S.est[opt.set] : null });
  // まばたき中のコマは虹彩の位置が狂うので、読み進みには使わない
  const seeing = out.now.onScreen && f.face && !out.now.lidShut;
  for (const set of SETS) S.est[set] = seeing ? estimate(set, t, x[set]) : S.est[set];
  const m = S.models[opt.set];
  const z = m && seeing && x[opt.set] ? predict(m, x[opt.set]) : null;
  const both = S.pace ? S.both.step(t, z, m?.r2, !out.now.onScreen) : null;
  const time = S.pace ? S.time.step(t, null, m?.r2, !out.now.onScreen) : null;
  // 行で追う: 虹彩の横を画面の向きにそろえ(右を見ると増える)、行の終わりの左への跳びを拾う
  const hit = S.lt && seeing ? S.ret.push(t, -(f.irisRX + f.irisLX) / 2) : null;
  if (hit != null && S.log) S.log.returns += 1;
  if (S.lt) S.ltV = S.lt.push(t, hit != null, !out.now.onScreen);
  const dt = S.lastT == null ? 0 : Math.min(500, t - S.lastT);
  S.lastT = t;
  const truth = S.guide ? truthAt(t) : null;
  if (S.log) {
    S.log.frames.push({ t, on: seeing, away: !out.now.onScreen, x, truth, ln: S.lt ? S.ltV.x : null, eye: S.est[opt.set] });
    if (!out.now.onScreen) S.log.awayMs += dt;
  }
  const mode = opt.guided ? 'guided' : 'natural';
  S.frames.push({
    t: Math.round(t),
    unit,
    mode,
    label: S.label,
    settle: t - S.changeT >= 1000,
    ...pick(f),
    closedNorm: out.now.closedNorm,
    closed: out.now.closed,
    onRaw: out.now.onRaw,
    onScreen: out.now.onScreen,
    perclos: out.now.perclos,
    drowsy: out.now.drowsy,
    conf: out.now.conf,
    lidRatio: out.now.lidRatio,
    lidShut: out.now.lidShut,
    est_eyes: S.est.eyes,
    est_base: S.est.base,
    est_plus: S.est.plus,
    est_gaze: S.est.gaze,
    est_eyes_gaze: S.est.eyes_gaze,
    est_time: time?.x ?? null,
    est_both: both?.x ?? null,
    both_sd: both?.sd ?? null,
    gated: both?.gated ?? null,
    est_lines: S.lt ? S.ltV.x : null,
    lines_sd: S.lt ? S.ltV.sd : null,
    ret: hit != null,
    truth,
    infer_ms: ms,
    gaze_ms: g?.ms ?? null,
  });
  for (const r of out.rows) S.seconds.push({ ...r, unit, mode, label: S.label, note: opt.note });
  for (const e of out.events) event({ t: e.t, type: e.type, detail: e.why ?? e.ms ?? '' });
  S.infer.push(ms);
  S.procT.push(when);
  if (S.infer.length > 120) S.infer.shift();
  while (S.procT.length && S.procT[0] < when - 3000) S.procT.shift();
  S.saved = false;
  S.now = out.now;
  S.f = f;
  S.res = res;
}

const FIELDS = ['face', 'blink', 'lookDown', 'lookUp', 'gazeX', 'jaw', 'yaw', 'pitch', 'roll', 'irisRX', 'irisRY', 'irisLX', 'irisLY', 'openR', 'openL', 'lookDownR', 'lookDownL', 'lookUpR', 'lookUpL', 'lookInR', 'lookInL', 'lookOutR', 'lookOutL', 'faceWidth', 'luma', 'pogX', 'pogY', 'headX', 'headY', 'headZ', 'irisD', 'eyeX', 'eyeY'];
const pick = (f) => Object.fromEntries(FIELDS.map((k) => [k, f[k] ?? null]));

function event(e) {
  S.events.push({ ...e, unit, label: S.label, note: opt.note });
  if (e.type === 'drowsy_on' || e.type === 'drowsy_off') showJudge();
}

// ---- ラベル -----------------------------------------------------------------

function setLabel(key) {
  const t = now();
  const next = S.label === key ? '' : key;
  const open = S.eps.at(-1);
  if (open && open.end == null) open.end = t;
  S.label = next;
  S.changeT = t;
  if (next) S.eps.push({ label: next, start: t, end: null });
  if (S.running) event({ t, type: 'label', detail: next || 'none' });
  for (const b of document.querySelectorAll('#labels button')) b.classList.toggle('on', b.dataset.key === next);
}

// ---- 表示 -------------------------------------------------------------------

function status(s) {
  $('status').textContent = s;
}

function draw() {
  const c = $('overlay');
  const v = $('video');
  const ctx = c.getContext('2d');
  c.width = v.clientWidth;
  c.height = v.clientHeight;
  ctx.clearRect(0, 0, c.width, c.height);
  const lm = S.res?.faceLandmarks?.[0];
  if (!lm || lm.length < 478) return;
  const dot = (i, r, color) => {
    ctx.fillStyle = color;
    ctx.beginPath();
    ctx.arc(lm[i].x * c.width, lm[i].y * c.height, r, 0, Math.PI * 2);
    ctx.fill();
  };
  for (const i of [33, 133, 362, 263, 159, 145, 386, 374]) dot(i, 1.6, 'rgba(255,255,255,.9)');
  for (const i of [468, 473]) dot(i, 2.6, S.now?.closed ? '#e3a596' : '#94a888');
}

function showNow() {
  const n = S.now;
  const f = S.f;
  const fps = S.procT.length > 1 ? (S.procT.length - 1) / ((S.procT.at(-1) - S.procT[0]) / 1000) : 0;
  const rows = [
    ['顔', f?.face ? 'ある' : 'ない'],
    ['画面に', n ? `${n.onScreen ? '向いている' : '外れている'}(このコマ ${n.onRaw ? '○' : '×'})` : '—'],
    ['まぶたの開き', n?.lidRatio == null ? '—' : `ふだんの ${num(n.lidRatio)}(${EYES.closedLid} 未満で閉じ)${n.closed ? ' 閉' : ''}・eyeBlink ${num(f.blink)}`],
    ['下を見る', num(f?.lookDown)],
    ['頭', f?.face ? `yaw ${num(f.yaw, 0)}°・pitch ${num(f.pitch, 0)}°・roll ${num(f.roll, 0)}°` : '—'],
    ['左右の視線', num(f?.gazeX)],
    ['視線の点(BlazeGaze)', f?.pogX != null ? `x ${num(f.pogX)}・y ${num(f.pogY)}・${num(median(S.gazeMs), 0)}ms(${S.gazeNote})` : S.gazeNote],
    ['perclos(60秒)', n ? `${pct(n.perclos)}・長い閉じ ${n.longs} 回・まばたき ${n.blinks}` : '—'],
    ['あご', num(f?.jaw)],
    ['うとうと', n?.drowsy ? 'on' : 'off'],
    ['信頼度', n ? `${num(n.conf)}(明るさ ${num(f?.luma, 0)}・顔の幅 ${num(f?.faceWidth)})` : '—'],
    ['読み進み', progressText()],
    ['処理', `1コマ ${num(median(S.infer), 0)}ms・${num(fps, 1)} fps・${S.delegate || '—'}`],
  ];
  $('now').innerHTML = rows.map(([k, v]) => `<dt>${k}</dt><dd>${v}</dd>`).join('');
  draw();
  showBand();
}

function progressText() {
  const lt = S.ltV ? `行で追う ${num(S.ltV.line + 1, 1)} 行目 ±${num(S.ltV.sd * EYES.follow.bandScale, 1)}行(戻り ${S.log?.returns ?? 0}/${S.log?.textLines ?? 0} 行・しきい値 ×${num(S.ret.scale)})<br>` : opt.vertical ? '行で追う: 縦書きはまだ<br>' : '';
  const ret = S.ltV ? `目だけ・戻り ${Math.min(S.log?.returns ?? 0, (S.log?.textLines ?? 1) - 1) + 1} 行目(拾った戻りの数だけ進める)<br>` : '';
  return lt + ret + eyesText() + bothText();
}

function eyesText() {
  const m = S.models[opt.set];
  const own = S.evals[opt.set]?.pages ?? 0;
  if (!m) return `目だけ・位置: まだ(この回の使えるページ ${own} / ${EYES.progress.minPages}・前の回の式なし)<br>`;
  const lines = L.slots * L.perPage;
  const x = S.est[opt.set];
  return `目だけ・位置 ${x == null ? '—' : num(x * lines + 1, 1)} 行目 ±${num(Math.sqrt(m.r2) * EYES.follow.bandScale * lines, 1)}行(式: 前の回 ${m.past} ページ+この回 ${own} ページ)<br>`;
}

function bothText() {
  const g = S.gates[opt.set];
  const usable = S.evals[opt.set]?.pages ?? 0;
  if (!S.models[opt.set]) return `時間と目: まだ(使えるページ ${usable} / ${EYES.progress.minPages})`;
  if (!S.pace) return '時間と目: まだ(ふだんの速さを測るページがまだ)';
  const b = S.both.value;
  const guide = S.guide ? `<br>なぞり ${num(truthAt(now()))}(×${S.guide.factor})` : '';
  const lines = L.slots * L.perPage;
  return `合わせた ${num(b.x)} ±${num(b.sd * EYES.follow.bandScale * lines, 1)}行(目だけ ${num(S.est[opt.set])}・時間だけ ${num(S.time.value.x)})${b.gated ? '・目を捨てた' : ''}・門 ${g?.open ? '開' : '閉'}(${g?.pass}/${g?.of})${guide}`;
}

const mark = (ok) => (ok == null ? '' : ok ? ' <b class="ok">○</b>' : ' <b class="ng">×</b>');

function showJudge() {
  const F = S.frames;
  let offN = 0;
  let offOk = 0;
  let onN = 0;
  let onOk = 0;
  for (const fr of F) {
    if (!fr.settle) continue;
    if (fr.label === 'off') {
      offN += 1;
      if (!fr.onScreen) offOk += 1;
    } else if (READING.has(fr.label)) {
      onN += 1;
      if (fr.onScreen) onOk += 1;
    }
  }
  const acc = offN + onN ? (offOk + onOk) / (offN + onN) : null;
  const t = now();
  const offEps = S.eps.filter((e) => e.label === 'off' && (e.end ?? t) - e.start >= 1000);
  const caught = offEps.filter((e) => S.events.some((v) => v.type === 'away' && v.t >= e.start - 200 && v.t <= (e.end ?? t) + 500)).length;
  const falseOn = S.events.filter((v) => v.type === 'drowsy_on' && READING.has(v.label));
  const falseDown = falseOn.filter((v) => v.label === 'bottom').length;
  const sleepy = S.eps
    .filter((e) => e.label === 'sleepy')
    .map((e) => {
      const before = S.frames.findLast((fr) => fr.t <= e.start);
      if (before?.drowsy) return 'はじめから on';
      const on = S.events.find((v) => v.type === 'drowsy_on' && v.t >= e.start);
      if (on) return `${Math.round((on.t - e.start) / 1000)}秒${mark(on.t - e.start <= 60_000)}`;
      return e.end == null ? `待っている(${Math.round((t - e.start) / 1000)}秒)` : `出ず${mark(false)}`;
    });
  const pass = (r) => mark(r?.acc == null ? null : r.acc >= 0.8);
  // 行で見たずれ(中央・8割はこの中)と、3行の帯(±1行)に入った割合
  const ln = (l) => (l?.n ? `中央 ${num(l.med, 1)}行・8割 ${num(l.p80, 1)}行・3行に ${pct(l.in3)}` : '');
  const ev = (set) => {
    const e = S.evals[set];
    if (!e) return '—';
    const l = e.lopo;
    const g = e.guided;
    const lopo = `抜いて当てる ${pct(l.acc)}${pass(l)}(${ln(l.lines) || `ずれ ${num(l.mae)}`})`;
    return g.pages ? `${lopo}<br>なぞり ${pct(g.acc)}${pass(g)}(${ln(g.lines)})` : lopo;
  };
  const g = S.evals[opt.set]?.guided;
  const vs = g?.pages
    ? `目だけ ${pct(g.acc)}・${ln(g.lines)}<br>時間だけ ${pct(g.time.acc)}・${ln(g.time.lines)}<br><b>合わせた ${pct(g.both.acc)}・${ln(g.both.lines)}</b><br>薄い帯に正解が入る ${pct(g.cover)}(68% なら正直)・よそ見と捨てた目 ${pct(g.gated)}`
    : 'G でなぞると出る(速さを揺らし、途中で止まる)';
  const dropped = S.evals[opt.set]?.dropped;
  const lines = linesJudge();
  const rows = [
    ['画面にあるか', `${pct(acc)}${mark(acc == null ? null : acc >= 0.95)}(外: ${offOk}/${offN}・読書: ${onOk}/${onN} コマ)`],
    ['わざと離れた', `${caught} / ${offEps.length} 回を検出`],
    ['うとうと誤検知', `${falseOn.length} 回${mark(F.length ? falseOn.length === 0 : null)}(うち下の行 ${falseDown})`],
    ['眠いふり → on', sleepy.length ? sleepy.join('、') : '—'],
    ...SETS.map((set) => [`上1/3・下1/3(${set})`, ev(set)]),
    ['行で追う(なぞり)', lines.guided],
    ['行で追う(ふつう)', lines.natural],
    ['目だけ・位置(ふつう)', lines.eyes],
    [`なぞりで比べる(${opt.set})`, vs],
    ['教師にしなかったコマ', dropped == null ? '—' : `${pct(dropped)}(目の数字が、ふだんの範囲の外)`],
    ['使えるページ', `${S.evals.eyes?.pages ?? 0}(なぞり ${S.pages.filter((p) => p.guided && p.end != null).length})・速さ ${num(speed(), 1)} 字/秒・1ページ ${S.pace ? num(1 / S.pace, 1) : '—'} 秒`],
    ['CPU', 'アクティビティモニタで見る(1コアの25%未満)'],
  ];
  $('judge').innerHTML = rows.map(([k, v]) => `<dt>${k}</dt><dd>${v}</dd>`).join('');
}

// 行で追うの判定。なぞったページは正解と比べる。ふつうに読んだページは、正解が無くても分かることで見る:
// めくる直前(最後の1秒)に終わりまで何行あったか(最後の行の途中なら 0.5 ほど)・拾った戻りと行の数
function linesJudge() {
  const per = (p) => p.lines ?? L.slots * L.perPage;
  const done = S.pages.filter((p) => p.end != null && !p.skip);
  const errs = done.filter((p) => p.guided).flatMap((p) => p.frames.filter((f) => f.truth != null && f.ln != null).map((f) => Math.abs(f.ln - f.truth) * per(p)));
  const within = (k) => pct(errs.filter((e) => e <= k).length / errs.length);
  const guided = errs.length ? `3行に ${within(1)}・5行に ${within(2)}・中央 ${num(median(errs), 1)}行` : 'G でなぞると出る';
  const natE = done.filter((p) => usable(p) && p.leftEye != null);
  const eyes = natE.length ? `めくる直前 終わりまで あと ${num(median(natE.map((p) => p.leftEye)), 1)}行(中央・${natE.length} ページ・${natE.at(-1).eyeSet})` : '式が出て、読み切ったページが出ると出る';
  const nat = done.filter((p) => usable(p) && p.leftLn != null);
  if (!nat.length) return { guided, natural: '読み切ったページが出ると出る', eyes };
  const found = nat.map((p) => p.returns / Math.max(1, p.textLines - 1));
  return { guided, natural: `めくる直前 終わりまで あと ${num(median(nat.map((p) => p.leftLn)), 1)}行(中央・${nat.length} ページ)・戻り/行 ${num(median(found))}`, eyes };
}

// ---- 書き出し ---------------------------------------------------------------

function csv(rows) {
  if (!rows.length) return '';
  const keys = Object.keys(rows[0]);
  const cell = (v) => {
    if (v == null) return '';
    if (typeof v === 'number') return Number.isInteger(v) ? String(v) : v.toFixed(4);
    const s = String(v);
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  };
  return `${keys.join(',')}\n${rows.map((r) => keys.map((k) => cell(r[k])).join(',')).join('\n')}\n`;
}

function download(name, text) {
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([text], { type: 'text/csv' }));
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

function exportAll() {
  const stamp = stampOf(new Date());
  const meta = { session: S.session.id, flip: opt.flip, book: opt.book, vertical: opt.vertical, spread: opt.spread, fs: opt.fs, fps: opt.fps, res: opt.res, delegate: S.delegate, gaze: opt.gaze && S.gaze.ready, note: opt.note };
  const pagesCsv = S.pages.map((p) => ({ unit: p.unit, start: Math.round(p.start), end: p.end == null ? null : Math.round(p.end), ms: p.end == null ? null : Math.round(p.end - p.start), guided: p.guided, factor: p.factor ?? null, pauseLine: p.pauseLine ?? null, skip: p.skip, awayMs: Math.round(p.awayMs), fill: p.fill, chars: p.chars, lines: p.lines, textLines: p.textLines, returns: p.returns, leftLn: p.leftLn ?? null, leftEye: p.leftEye ?? null, eyeSet: p.eyeSet ?? null, ...Object.fromEntries(GEO.map((k) => [k, p.geo?.[k] ?? null])), frames: p.frames.length }));
  const files = [
    ['frames', S.frames.map((r) => ({ ...r, ...meta }))],
    ['seconds', S.seconds],
    ['events', S.events],
    ['pages', pagesCsv],
  ];
  files.forEach(([name, rows], i) => setTimeout(() => download(`eyes-${stamp}-${name}.csv`, csv(rows)), i * 300));
  S.saved = true;
}

// ---- 設定の画面 ---------------------------------------------------------------

function bindSettings() {
  const bind = (id, key, parse = (v) => v, after = () => relayout()) => {
    const el = $(id);
    const isBox = el.type === 'checkbox';
    if (isBox) el.checked = !!opt[key];
    else el.value = String(opt[key]);
    el.addEventListener('change', () => {
      closeLog(true);
      opt[key] = isBox ? el.checked : parse(el.value);
      save();
      after();
      openLog(true);
    });
  };
  bind('bookSel', 'book', String, () => {
    book = books.find((b) => b.id === opt.book);
    showMine();
    relayout(opt.places?.[opt.book] ?? null);
  });
  bind('vertical', 'vertical', (v) => v === 'true', () => {
    relayout();
    relearn();
  });
  bind('spread', 'spread', Boolean, () => {
    relayout();
    relearn();
  });
  bind('fs', 'fs', Number);
  bind('fps', 'fps', Number, () => {});
  bind('res', 'res', Number, () => status(S.running ? 'カメラの大きさは、止めて始め直すと変わります' : $('status').textContent));
  bind('show', 'show', Boolean, () => showBand());
  bind('guided', 'guided', Boolean, () => render());
  bind('speed', 'speed', Number, () => {});
  bind('set', 'set', String, () => {
    showJudge();
    showLearned();
  });
  bind('band', 'band', String, () => showBand());
  bind('flip', 'flip', Boolean, () => {});
  bind('gaze', 'gaze', Boolean, () => {
    if (S.running) loadGaze().then(() => status(`動いています(${S.delegate})`));
  });
  bindMine();
  const note = $('note');
  note.value = opt.note;
  note.addEventListener('input', () => {
    opt.note = note.value;
    save();
  });
}

const showMine = () => ($('mine').hidden = opt.book !== 'mine');

// 自分の文章を読む: 貼って「これを読む」か、ファイルを開く(開いたらすぐ読む)
function bindMine() {
  const area = $('mineText');
  let title = mineSaved()?.title ?? '';
  area.value = mineSaved()?.text ?? '';
  const apply = () => {
    try {
      localStorage.setItem(MINE, JSON.stringify({ text: area.value, title }));
    } catch {
      status('文章が大きすぎて、このブラウザに覚えられません(いまは読めますが、開き直すと消えます)');
    }
    closeLog(true);
    book = mineBook(area.value, title);
    books = books.map((b) => (b.id === 'mine' ? book : b));
    opt.book = 'mine';
    opt.places = { ...opt.places, mine: null };
    bookOptions();
    relayout(null);
    openLog(true);
  };
  area.addEventListener('input', () => (title = ''));
  $('mineApply').addEventListener('click', apply);
  $('mineFile').addEventListener('change', async (e) => {
    const file = e.target.files?.[0];
    if (!file) return;
    area.value = await file.text();
    title = file.name.replace(/\.[^.]+$/, '');
    e.target.value = '';
    apply();
  });
  showMine();
}

function bindKeys() {
  document.addEventListener('keydown', (e) => {
    if (e.target.closest?.('input, select, textarea') || e.metaKey || e.ctrlKey || e.altKey) return;
    const k = e.key;
    const label = LABELS.find(([key]) => key === k);
    if (label) setLabel(label[1]);
    else if (k === '0') setLabel('');
    else if (k === ' ' || k === 'PageDown' || k === (opt.vertical ? 'ArrowLeft' : 'ArrowRight')) turn(1);
    else if (k === 'PageUp' || k === (opt.vertical ? 'ArrowRight' : 'ArrowLeft')) turn(-1);
    else if (k === 'e' || k === 'E') {
      opt.show = !opt.show;
      $('show').checked = opt.show;
      save();
      showBand();
    } else if (k === 'g' || k === 'G') {
      $('guided').click();
    } else return;
    e.preventDefault();
  });
  $('stage').addEventListener('click', (e) => {
    if (e.target.closest('.page')) turn(1);
  });
}

// ---- はじめ -------------------------------------------------------------------

async function main() {
  $('labels').innerHTML = LABELS.map(([key, k, n]) => `<button data-key="${k}"><kbd>${key}</kbd>${n}</button>`).join('');
  for (const b of document.querySelectorAll('#labels button')) b.addEventListener('click', () => setLabel(b.dataset.key));
  // 押したボタンに焦点を残さない(スペースでめくったつもりが、カメラを止めてしまわないように)
  document.addEventListener('click', (e) => e.target.closest?.('button')?.blur());
  $('start').addEventListener('click', start);
  $('export').addEventListener('click', exportAll);
  await loadBooks();
  bindSettings();
  bindLearned();
  bindKeys();
  relayout(opt.places?.[opt.book] ?? null);
  loadPast();
  refit(); // 前の回の式があれば、1ページ目から目だけの帯が出る
  let timer = null;
  window.addEventListener('resize', () => {
    clearTimeout(timer);
    timer = setTimeout(() => {
      closeLog(true);
      relayout();
      openLog(true);
    }, 200);
  });
  window.addEventListener('beforeunload', (e) => {
    if (!S.saved && S.frames.length) e.preventDefault();
  });
  setInterval(() => {
    if (S.running) showNow();
  }, 150);
  setInterval(() => {
    if (S.running) showJudge();
  }, 1000);
  status('カメラは止まっています。「カメラを始める」で始まります');
  globalThis.eyesLab = { S, opt, NAME };
}

main();
