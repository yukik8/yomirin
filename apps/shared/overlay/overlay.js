// 本の窓に重ねる窓の絵(#74・#75)。拡張の content script(extension/src/content/main.js)のうち、本文の字を読まなくても
// 動く読書中の演出を、同じ部品(margin.js・turnfx.js・story.js・stage.js)と同じ決まり(config.js の READING_FX)で出す:
//   - Micro: めくりの演出(ちゃんと読んだページをめくった瞬間に、確率 maxP × θ/8)
//   - Meso:  縁の光と、右下の角のよみりんの話(ちゃんと読んだページをめくるたびに少しずつ)
//   - Macro: 章の区切りのフィーバー。見出しはまだ分からない(本文を読まない)ので、話がオチたら(拡張の見出しの無い本と同じ)
//   - 終わり: 余白のお祝い(レアの当たり)
// 殻が本文を読めたら(rs_page: 撮って Vision で読んだ列・#75)、本文に結びつくものも拡張と同じ決まりで:
//   - 読む速さの標本(page_read): めくった直前のページの語数(CJK は字数)と、そのページにいた時間
//   - ヒント: θ × 語数 / 1000 の枠を、端数を持ち越しながらページごとに置く。レア度は置くときに決める。
//     ふつうのヒントは数えるだけ(余白の飾りは出さない・拡張と同じ)、レア以上は aheadPages ページ先で余白に出し、
//     それまでめくるたびに予告の印を置く(外れ予告は無い)
//   - 章の区切り: ページの初めに大きい字の短い段落(見出し)があれば、その前で章が終わった
//   - めくった直後の出来事(#60): 突然クイズ・くまのうんちく・くまが顔を出す。読み終えたページから先に作ってストックし、
//     めくるたびに抽選する(作るのは核 → よみりんのサーバ。本文を送るのは本人がオンにしたときだけ)。
//     本人の速さが分かっていれば(拡張の PACED)、くまは読み過ぎた頃にページの中で出す
// カードを押せるように、押せる所(クイズ・フィナーレの間は窓全体、うんちくとくまは角のカード)を殻に知らせる。
// 殻はカーソルがそこにあるときだけ、クリックを下の本へ通すのをやめる。
// 描くのは本文の枠(殻が撮ったコマで測る)の外だけ。決まりは docs/style.md §7。
//
// 殻から(__overlay(msg)): rs_text(本文の枠)・rs_page(読んだ本文)・rs_page_turn(めくった)・rs_visible(本の窓が前か)・
//                       rs_page_gone(始めた本の画面だと確かめられない)・
//                       rs_theta・rs_stop
// 殻へ(__native.call):    ui.send(GET_STATUS・REPORT)・settings(デモ・めくりの置き場所・いまの本文の枠)・overlay.done・log

import { Msg, EventType, SessionState } from '../../../extension/src/core/events.js';
import { THETA_MAX, READING_FX, PAGE_EVENTS, PACE, EFFECT_TIERS, DIFFICULTY, turnFxMode } from '../../../extension/src/core/config.js';
import { countWords } from '../../../extension/src/content/book-text.js';
import { difficultyOf } from '../../../extension/src/content/difficulty.js';
import { lateTrivia, quizOdds } from '../../../extension/src/content/draw.js';
import { pickHint } from '../../../extension/src/content/hints.js';
import { parsePage } from './page.js';
import { Paint, clearSprites, staticSprite } from '../../../extension/src/content/paint.js';
import { bearImg, bearURL } from '../../../extension/src/content/bear.js';
import { createStage } from '../../../extension/src/content/stage.js';
import { createMargin } from '../../../extension/src/content/margin.js';
import { createTurnFx } from '../../../extension/src/content/turnfx.js';
import { createStory } from '../../../extension/src/content/story.js';

const call = (method, ...args) => globalThis.__native?.call(method, ...args) ?? Promise.reject(new Error('no native'));
// この絵のセッション(殻が URL で渡す)。合図と頼みに添え、始め直したセッションに混ざらないようにする
const SID = new URLSearchParams(globalThis.location?.search ?? '').get('s') ?? '';
const ask = (msg) => call('ui.send', msg, SID);
const report = (event, payload) => void ask({ type: Msg.REPORT, event, payload }).catch(() => {});
const dev = globalThis.__yomirin?.store !== true;
const fxLog = (...args) => {
  if (dev) void call('log', `[よみりん演出] ${args.map((a) => (typeof a === 'string' ? a : JSON.stringify(a))).join(' ')}`).catch(() => {});
};

let theta = 0;
let demo = false;
let turnMode = 'edge';
let stopped = false;
let ready = false;
const startedAt = Date.now();
let flipAt = 0; // いまのめくりを拾った時刻
let lastAdvanceAt = Date.now();
let advanceTimer = 0;
let cyclePages = 0; // 前の章の区切りから読んだページ
let bearPlaced = false;
let headingSeen = false; // この本で見出しを見つけたか(見つからない本は、話がオチたら区切る)
let chapterTitle = ''; // いまの章の見出し(短ければ「〇〇 読了!!」に使う)

// ---- 読んだ本文(殻から) ----
let page = null; // いまのページ(parsePage の形)。めくった直後から次の rs_page が来るまでは null
let pageTurns = 0; // このセッションのめくりの回数
let pageStartedAt = Date.now(); // いまのページを開いた時刻(前のめくり)
let pageHidden = false; // いまのページの間に本の窓が前から外れたか(離脱を挟んだページは標本にしない)
let awaitingPage = false; // めくったあと、新しいページの本文を待っている
const readPages = []; // 読み終えたページ(新しい順に数ページ。クイズとうんちくの素材)
let readMs = 0; // 読んだ時間(ヒントの文の「〇分」)

// ---- ヒント(θ 駆動) ----
let hintCarry = 0;
const queuedHints = []; // 次のめくりで余白に出す(READING_FX.still)
const slots = []; // まだ出していないヒントの枠(レア度は置いたときに決める)
const MAX_SLOTS = 4;
const HINT_GRACE_MS = 8_000; // 開いてすぐは出さない(拡張と同じ)
const MIN_HINT_GAP_MS = 30_000; // ヒントの間(拡張の Play ブックスと同じ)
let lastHintAt = 0;
let pendingRare = []; // 予告中のレア以上 { tier, due(このめくりの回数で出す), step }

const stage = createStage({ Paint, bearImg });
const margin = createMargin(Paint, { bearURL, staticSprite, fx: READING_FX, createTurnFx });
const story = READING_FX.story.enabled ? createStory(Paint, { fx: READING_FX.story }) : null;
story?.begin();

/** 演出のレア度。頻度は θ が決め、ここは大きさだけを予測不能にする(拡張の rollTier と同じ)。 */
function rollTier() {
  const r = Math.random();
  if (demo && theta >= 5) return r < 0.35 ? 'epic' : r < 0.8 ? 'rare' : 'normal';
  if (r < EFFECT_TIERS.epic.p) return 'epic';
  if (r < EFFECT_TIERS.epic.p + EFFECT_TIERS.rare.p) return 'rare';
  return 'normal';
}

/** 新しいページの本文が来た。ヒントの枠を置き、めくりを待っていれば進める。 */
let earlyPage = null; // 設定を待つ間に来た最初のページ
let plannedTurn = -1; // ヒントの枠を置いたページ(めくりの回数)
function onPage(raw) {
  if (!ready) {
    earlyPage = raw;
    return;
  }
  const p = parsePage(raw);
  if (p.words === 0) return;
  page = p;
  fxLog('ページ', { words: p.words, paragraphs: p.paragraphs.length, heading: p.heading.length, turns: pageTurns });
  // ヒントの枠はページごとに1回(同じページを読み直したとき — 前から外れて戻った・枠が替わった — は数えない)
  if (plannedTurn !== pageTurns) {
    plannedTurn = pageTurns;
    planHints(p);
  }
  if (awaitingPage) {
    awaitingPage = false;
    clearTimeout(advanceTimer);
    onAdvance();
  }
}

/** このページの分のヒントの枠(θ × 語数 / 1000、端数は持ち越す)。 */
function planHints(p) {
  if (theta <= 0 || stopped) return;
  const exact = (theta * p.words) / 1000 + hintCarry;
  const n = Math.min(p.paragraphs.length, Math.floor(exact));
  hintCarry = Math.min(exact - n, 1);
  for (let i = 0; i < n; i += 1) slots.push(rollTier());
  // 出しきれない枠は古いものから捨てる(拡張でも、枠は段落に付くので、通り過ぎた枠は1つしか持ち越さない)
  if (slots.length > MAX_SLOTS) slots.splice(0, slots.length - MAX_SLOTS);
}

/**
 * ヒントの枠を1つ出す(めくって読み進めたとき)。拡張の Play ブックスと同じく、開いてすぐ(HINT_GRACE_MS)と、
 * 前のヒントから MIN_HINT_GAP_MS の間は出さない(枠は残す)。ふつうは数えるだけ、レア以上は予告を始める
 * (数えるのは当たりを出すとき)。予告の最中は次の枠を出さない。
 */
function fireSlot() {
  const now = Date.now();
  if (!slots.length || pendingRare.length || now - startedAt < HINT_GRACE_MS || now - lastHintAt < MIN_HINT_GAP_MS) return;
  const tier = slots.shift();
  lastHintAt = now;
  if (tier !== 'normal' && READING_FX.premonition.enabled) {
    pendingRare.push({ tier, due: pageTurns + READING_FX.premonition.aheadPages, step: 0 });
    return;
  }
  noteHint(tier);
}

/** ヒントを出した(数える)。レア以上は次のめくりで余白に当たりを出す。 */
function noteHint(tier) {
  const cjk = /[\u3040-\u30ff\u3400-\u9fff]/.test(page?.text ?? '');
  const { hint_id } = pickHint({ min: Math.max(1, Math.round(readMs / 60_000)), cjk });
  report(EventType.HINT_SHOWN, { hint_id, kind: 'canned' });
  fxLog('ヒント', tier);
  if (tier !== 'normal') queuedHints.push(tier); // ふつうのヒントは余白に飾らない(拡張と同じ)
}

let textRect = null;
function setText(rect) {
  if (!rect || !Number.isFinite(rect.left)) return;
  textRect = rect;
  margin.setText(rect);
  story?.setText(rect);
}

/**
 * めくった(殻が撮ったコマで見つけた)。めくりの演出はすぐ、縁の光と話は新しいページが落ち着いてから(0.7 秒後)。
 * 殻の合図は、めくりの動きが落ち着いてから来るので、本文にかけない(timing 'late')。
 */
function noteFlip() {
  if (stopped) return;
  const now = Date.now();
  if (!ready) {
    earlyPage = null; // 設定を待つ間にめくられたページ
    pageStartedAt = now;
    return;
  }
  // 続けて速くめくっても、前のページは必ずここで締める(新しいページに、前のページの字と時間を付けない)
  samplePage(now);
  cancelPaced();
  stage.dismissCorner(); // さっきのページのうんちくは引っ込める
  // 演出と抽選は間を置く(開いた直後・続けてめくったときは出さない)
  if (now - startedAt < 2_000 || now - flipAt < 1_200) return;
  flipAt = now;
  fxLog('めくり');
  maybePageEvent();
  setTimeout(() => {
    prefetch('trivia');
    prefetch('quiz');
  }, 900);
  if (theta > 0) maybeTurnFx(now - lastAdvanceAt);
  clearTimeout(advanceTimer);
  // 縁の光と話・章の区切りは、新しいページの本文が来てから(見出しを見る)。来なければ 2.5 秒で進める
  awaitingPage = true;
  advanceTimer = setTimeout(() => {
    awaitingPage = false;
    onAdvance();
  }, 2_500);
}

/** めくった: 前のページの読む速さの標本を送る(離脱を挟んだページ・本文が読めなかったページは送らない)。 */
function samplePage(now) {
  const turn = pageTurns;
  pageTurns += 1;
  const ms = now - pageStartedAt;
  pageStartedAt = now;
  const hidden = pageHidden;
  pageHidden = false;
  const left = page;
  page = null; // 新しいページの本文が来るまで(読めなかったページを、前のページの字で数えない)
  if (!left) return;
  readPages.unshift(left);
  readPages.length = Math.min(readPages.length, 6);
  if (hidden || left.words <= 0) return;
  readMs += ms;
  const d = Math.round(difficultyOf(left.text) * 100) / 100;
  report(EventType.PAGE_READ, { words: left.words, ms, d, turn });
  // 速さの推定にも同じ標本を(核と同じ条件で絞る)
  if (ms >= PACE.minPageMs && ms <= PACE.maxPageMs && left.words >= PACE.minPageWords) {
    paceLocal.push({ words: left.words, ms });
    if (paceLocal.length > PACE.maxSamples) paceLocal.shift();
  }
}

/** Micro・めくりの演出(#42)。拡張の maybeTurnFx と同じ決まり。 */
function maybeTurnFx(pageMs) {
  const fx = READING_FX.turnFx;
  if (!fx.enabled || stage.modalOpen || pageMs < READING_FX.garden.minPageMs) return;
  if (Math.random() >= fx.maxP * (theta / THETA_MAX)) return;
  let r = Math.random() * Object.values(fx.sizes).reduce((a, w) => a + w, 0);
  const size = Object.keys(fx.sizes).find((k) => (r -= fx.sizes[k]) < 0) ?? 'small';
  const plan = margin.turn({ theta, size, mode: turnMode, timing: 'late', seed: Math.random() * 2 ** 32 });
  if (!plan) return;
  fxLog('めくりの演出', { size, mode: plan.mode });
  report(EventType.EFFECT_SHOWN, { effect_id: 'turn_fx', size, mood: plan.mood, mode: plan.mode });
}

/** Meso と Macro。拡張の onAdvance のうち、本文の字を使わない所。 */
function onAdvance() {
  advanceTimer = 0;
  if (stopped || theta <= 0) return;
  const level = theta / THETA_MAX;
  const now = Date.now();
  const read = now - lastAdvanceAt >= READING_FX.garden.minPageMs; // めくり飛ばしでない
  lastAdvanceAt = now;
  if (!READING_FX.still || stage.modalOpen) return;

  // Macro: めくった先が章の始まり(見出し)なら、前の章が終わった。見出しが一度も見つからない本は、
  // よみりんの話が限界で何めくりか待ったら(話が無ければ fallbackPages ごと)自分で区切る
  const heading = page?.heading ?? '';
  if (heading) headingSeen = true;
  const byPages = !headingSeen && (story ? story.ripe : cyclePages >= READING_FX.garden.fallbackPages);
  if (READING_FX.chapter.enabled && (heading || byPages) && cyclePages >= READING_FX.garden.minPages) {
    // 帯の言葉: 終わった章の見出しが短ければ「〇〇 読了!!」、分からなければ「章 読了!!」。ページ数で区切ったときは言葉なし
    const label = heading ? (chapterTitle && chapterTitle.length <= 10 ? chapterTitle : '') : null;
    chapterTitle = heading;
    chapterMacro(label);
    return;
  }
  if (heading) chapterTitle = heading;

  // めくるまで取っておいた余白のヒント(レア以上の当たり)を、いま置く
  flushMarginHints(level);

  fxLog('進んだ', { read, cyclePages });
  if (read) {
    cyclePages += 1;
    if (READING_FX.glow.enabled) margin.world(cyclePages / READING_FX.glow.fullPages, level);
    if (story) fxLog('話', story.advance(level));
    if (READING_FX.garden.enabled) {
      if (!bearPlaced && cyclePages >= READING_FX.garden.bearAt) bearPlaced = margin.add('bear', level);
      if (Math.random() < 0.35 + 0.65 * level) margin.grow(level);
    }
  } else if (story?.state?.step < 0) {
    fxLog('話', story.advance(level)); // 1コマ目は、最初のめくりで必ず出す
  }

  // 予告: レア以上が近づいてくると、めくるたびに静かな印が増える(金の星 → くまの耳 → 虹のかけら)。
  // 着いたら(due)当たりを出す。残りのページ数は示さない
  fireSlot();
  const fw = pendingRare.find((r) => r.tier === 'epic') ?? pendingRare[0];
  for (const r of pendingRare.filter((x) => x.due <= pageTurns)) noteHint(r.tier);
  pendingRare = pendingRare.filter((x) => x.due > pageTurns);
  if (fw && fw.due > pageTurns) {
    const seq = fw.tier === 'epic' ? ['gold-star', 'gold-star', 'ears', 'rainbow'] : ['gold-star', 'gold-star'];
    const kind = seq[fw.step];
    if (kind) margin.add(kind, level, { near: story?.rect });
    fw.step += 1;
    fxLog('予告', fw.tier, fw.step);
  }
}

/** めくるまで取っておいた余白のヒントを置く。激レアは、くまが画面を駆け抜ける。 */
function flushMarginHints(level) {
  while (queuedHints.length) {
    const tier = queuedHints.shift();
    margin.hint(tier, level, { still: true, near: story?.rect });
    report(EventType.EFFECT_SHOWN, { effect_id: `margin_${tier}` });
    if (tier === 'epic' && READING_FX.flyby.enabled) stage.flyby({ intensity: level });
  }
}

/** Macro・章の区切り: 話がオチて、縁の光が吸い込まれて、フィーバー「章 読了!!」。数秒で本に戻る。 */
async function chapterMacro(label) {
  macroUntil = Date.now() + 3_000; // オチ〜フィーバーが開くまで(開いてからは modalOpen が守る)
  report(EventType.EFFECT_SHOWN, { effect_id: label === null ? 'chapter_pages' : 'chapter_end' });
  cyclePages = 0;
  bearPlaced = false;
  pendingRare = [];
  queuedHints.length = 0;
  slots.length = 0;
  lastBearAt = Date.now(); // 拡張と同じ: 章の演出の直後に、くまを続けない
  stage.dismissCorner();
  const [{ progress = 1, aside = null } = {}] = await Promise.all([story?.ending(), margin.collapse()]);
  if (stopped || stage.modalOpen) return;
  const min = READING_FX.story.minRelease;
  stage.finale({
    intensity: (theta / THETA_MAX) * (story ? min + (1 - min) * progress : 1),
    words: PAGE_EVENTS.words,
    glyphs: glyphsFromReading(),
    chapter: { label },
    bear: !aside,
    aside,
    onClose: () => {},
  });
}

// ---- めくった直後の出来事(拡張の main.js の maybePageEvent と同じ決まり) ----

const stock = { quiz: null, trivia: null };
const inFlight = { quiz: false, trivia: false };
const retryAt = { quiz: 0, trivia: 0 }; // 作れなかった後は数ページ空ける
const STALE_TURNS = { quiz: 6, trivia: 4 }; // これより前に作ったストックは「さっきのページ」でない
const shownTrivia = new Set();
let lastBearAt = 0;
let leftAt = 0; // 本から最後に離れた時
let lastQuizAt = 0;
let macroUntil = 0;

/** 読み終えたページの本文(読んだ順・上限つき)と、その中でいちばん難しい段落(クイズの焦点)。 */
function readPageForEvents() {
  const picked = [];
  let chars = 0;
  let focus = '';
  let focusD = -1;
  outer: for (const p of readPages) {
    for (const para of [...p.paragraphs].reverse()) {
      picked.unshift(para.text);
      chars += para.text.length;
      if (DIFFICULTY.enabled && para.text.length >= 40) {
        const d = difficultyOf(para.text);
        if (d > focusD) {
          focusD = d;
          focus = para.text;
        }
      }
      if (chars >= PAGE_EVENTS.maxTextChars) break outer;
    }
  }
  return { text: picked.join('\n').slice(-PAGE_EVENTS.maxTextChars), focus };
}

function validQuiz(q) {
  return (
    typeof q?.question === 'string' &&
    q.question.trim() !== '' &&
    Array.isArray(q.choices) &&
    q.choices.length === 3 &&
    q.choices.every((c) => typeof c === 'string' && c.trim() !== '') &&
    Number.isInteger(q.answer_index) &&
    q.answer_index >= 0 &&
    q.answer_index < 3
  );
}

async function prefetch(kind) {
  if (!PAGE_EVENTS.enabled || stopped || theta <= 0 || stock[kind] || inFlight[kind]) return;
  if (pageTurns < retryAt[kind]) return;
  // 速さに合わせた出し方ができるなら、うんちくは出す直前にいまのページから作る(前のページの蓄えは要らない)
  if (kind === 'trivia' && PACED.enabled && paceEstimate()) return;
  const { text, focus } = readPageForEvents();
  if (text.length < PAGE_EVENTS.minTextChars) return;
  inFlight[kind] = true;
  const turn = pageTurns; // 作ったときに見えていたページ(拡張と同じ。素材はその前までのページ)
  try {
    if (kind === 'quiz') {
      const res = await ask({ type: Msg.QUIZ_REQUEST, paragraph_text: text, focus_text: focus });
      if (res?.ok && validQuiz(res.quiz)) stock.quiz = { quiz: res.quiz, text, turn };
    } else {
      const res = await ask({ type: Msg.TRIVIA_REQUEST, paragraph_text: text });
      if (res?.ok && res.trivia?.text && !shownTrivia.has(res.trivia.text)) {
        stock.trivia = { text: res.trivia.text, term: res.trivia.term ?? '', turn };
      }
    }
  } catch {
    /* 作れなければ静かに諦める */
  }
  inFlight[kind] = false;
  fxLog('作った', kind, Boolean(stock[kind]));
  if (!stock[kind]) retryAt[kind] = pageTurns + PAGE_EVENTS.retryAfterTurns;
}

/** めくるたびに抽選し、当たれば少し間を置いて出す(クイズを優先・作れていないものは抽選しない)。 */
function maybePageEvent() {
  if (!PAGE_EVENTS.enabled || stopped) return;
  const now = Date.now();
  const busy = stage.modalOpen || now < macroUntil;
  if (theta > 0 && !busy) {
    for (const kind of ['quiz', 'trivia']) {
      if (stock[kind] && pageTurns - stock[kind].turn > STALE_TURNS[kind]) stock[kind] = null;
    }
  }
  const scale = Math.min(1, theta / THETA_MAX) * (demo ? 2 : 1);
  const later = (fn) =>
    setTimeout(() => !stopped && !stage.modalOpen && Date.now() >= macroUntil && fn(), PAGE_EVENTS.delayMs);
  const q = PAGE_EVENTS.quiz;
  const odds = quizOdds({
    theta,
    busy,
    turns: pageTurns,
    minTurns: PAGE_EVENTS.minTurns,
    stock: Boolean(stock.quiz),
    sinceQuizMs: now - lastQuizAt,
    minGapMs: q.minGapMs,
    maxP: q.maxP,
    scale,
  });
  const drawn = odds.p > 0 && Math.random() < odds.p;
  report(EventType.QUIZ_DRAW, { turn: pageTurns, p: odds.p, why: odds.why, hit: drawn });
  if (odds.why === 'theta0' || odds.why === 'busy' || odds.why === 'early') return;
  if (drawn) {
    const item = stock.quiz;
    stock.quiz = null;
    lastQuizAt = now;
    later(() => showQuiz(item));
    return;
  }
  const b = PAGE_EVENTS.bear;
  if (now - lastQuizAt < PAGE_EVENTS.afterQuizMs) return;
  // 前のページで間に合わなかったうんちく: 抽選は済んでいるので、そのまま「さっきのページの」として出す
  if (carry) {
    const item = carry;
    carry = null;
    if (pageTurns - item.turn <= PACED.carryTurns) {
      lastBearAt = now;
      later(() => showTrivia(item, { from: 'prev', side: bearSide(null) }));
      return;
    }
  }
  if (now - lastBearAt < b.minGapMs) return;
  if (Math.random() >= b.maxP * scale) return;
  lastBearAt = now;
  const pTalk = b.weights.trivia / (b.weights.trivia + b.weights.peek);
  const est = PACED.enabled ? paceEstimate() : null;
  if (est) {
    schedulePaced(Math.random() < pTalk, est); // 速さが分かっている: このページの中で、読み過ぎた頃に出す
    return;
  }
  if (stock.trivia && Math.random() < pTalk) {
    const item = stock.trivia;
    stock.trivia = null;
    later(() => showTrivia(item, { from: 'prev', side: bearSide(null) }));
  } else {
    later(() => showPeek({ side: bearSide(null) }));
  }
}

/**
 * くまの出る側: 右下の角に話があれば左。無ければ本文にかからない側。同じなら、読んでいる推定位置から遠い側
 * (縦書きは右から読むので、前半は左に出す)。拡張の bearSide と同じ。
 */
function bearSide(progress = null) {
  if (story?.rect) return 'left';
  if (textRect) {
    const w = Math.min(innerWidth * 0.36, 150);
    const h = w * 1.05;
    const overlap = (side) => {
      const left = side === 'left' ? innerWidth * 0.03 : innerWidth * 0.97 - w;
      const dx = Math.min(left + w, textRect.right) - Math.max(left, textRect.left);
      const dy = Math.min(innerHeight, textRect.bottom) - Math.max(innerHeight - h, textRect.top);
      return Math.max(0, dx) * Math.max(0, dy);
    };
    const l = overlap('left');
    const r = overlap('right');
    if (Math.abs(l - r) > 1) return l < r ? 'left' : 'right';
  }
  if (progress === null) return Math.random() < 0.5 ? 'left' : 'right';
  const readerOnLeft = page?.vertical ? progress >= 0.5 : progress < 0.5;
  return readerOnLeft ? 'right' : 'left';
}

function noteStimulus(hintId, kind, timing = 'turn') {
  lastHintAt = Date.now(); // 直後に余白のヒントを重ねない
  report(EventType.HINT_SHOWN, { hint_id: hintId, kind, timing });
}

/** @param {{ side?: 'left'|'right', timing?: string }} o */
function showPeek({ side = bearSide(null), timing = 'turn' } = {}) {
  noteStimulus('bear_peek', 'bear', timing);
  const rarity = rollTier();
  if (rarity !== 'normal') report(EventType.EFFECT_SHOWN, { effect_id: `bear_${rarity}` });
  fxLog('くま', rarity, timing);
  stage.peek({ intensity: theta / THETA_MAX, side, rarity });
}

/** @param {{ from?: 'prev'|'now', side?: 'left'|'right' }} o */
function showTrivia(item, { from = 'prev', side = bearSide(null), timing = from === 'now' ? 'paced' : 'turn' } = {}) {
  shownTrivia.add(item.text);
  noteStimulus('bear_trivia', 'trivia', timing);
  fxLog('うんちく', from);
  const caption = item.term ? `${from === 'now' ? 'いま読んだ' : 'さっきのページの'}「${item.term}」より` : '';
  stage.trivia(item, { intensity: theta / THETA_MAX, side, caption, onClose: () => prefetch('trivia') });
}

function showQuiz({ quiz, text, turn }) {
  noteStimulus('quiz_flash', 'quiz');
  fxLog('クイズ');
  const source = Number.isInteger(turn) ? { source_turn: turn, turns_ago: pageTurns - turn } : {};
  const quizId = ask({ type: Msg.QUIZ_SHOWN, quiz, paragraph_text: text }).then(
    (r) => r?.quiz_id ?? null,
    () => null,
  );
  stage.quiz(quiz, {
    intensity: theta / THETA_MAX,
    words: PAGE_EVENTS.words,
    glyphs: glyphsFromReading(),
    onFirstAnswer: async (correct, chosenIndex, latencyMs) => {
      report(EventType.QUIZ_ANSWERED, {
        quiz_id: await quizId,
        correct,
        chosen_index: chosenIndex,
        latency_ms: latencyMs,
        ...source,
      });
    },
    onCelebrate: () => report(EventType.EFFECT_SHOWN, { effect_id: 'quiz_flash' }),
    onClose: () => prefetch('quiz'),
  });
}

// ---- 速さに合わせた出し方(拡張の PACED と同じ決まり) ----
// 本人の速さが分かっていれば、くまはめくった直後ではなく、いまのページの中で出す — うんちくなら、その語を確実に
// 読み過ぎた頃に、顔を出すだけなら、ページの半分近くを読み過ぎた頃に。抽選と頻度(θ 配下)は変えない。

const PACED = PAGE_EVENTS.paced;
let pacePrior = null; // state.pace = { wpm, cv, pages }(前回までの持ち越し)
const paceLocal = []; // このセッションの標本 { words, ms }
let paced = null; // { turn, timer }(いまのページの予定。めくったら捨てる)
let carry = null; // 間に合わなかったうんちく { text, term, turn }(次のめくりで「さっきのページの」として出す)

const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b);
  const m = Math.floor(s.length / 2);
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};

function paceEstimate() {
  const wpms = paceLocal.map((x) => x.words / (x.ms / 60_000));
  const n = wpms.length;
  const k = pacePrior?.wpm > 0 ? Math.min(pacePrior.pages ?? 0, PACED.priorWeight) : 0;
  if (n + k < PACED.minSamples) return null;
  let wpm = 0;
  let cv = 0.5;
  if (n > 0) {
    const med = median(wpms);
    const sd = Math.sqrt(wpms.reduce((a, x) => a + (x - med) ** 2, 0) / n);
    const localCv = n >= 3 ? sd / med : (pacePrior?.cv ?? 0.5);
    wpm = (med * n + (pacePrior?.wpm ?? 0) * k) / (n + k);
    cv = (localCv * n + (pacePrior?.cv ?? 0.5) * k) / (n + k);
  } else {
    wpm = pacePrior.wpm;
    cv = pacePrior.cv ?? 0.5;
  }
  if (!(wpm > 0)) return null;
  return { wpm, cv: Math.min(1.5, Math.max(0.1, cv)) };
}

/** いまのページの語数と、語 term を読み終えるまでの語数(見つからなければ null)。読む順(縦書きは右の列から)。 */
function wordsUntil(term) {
  let before = 0;
  let found = null;
  for (const p of page?.paragraphs ?? []) {
    if (found === null && term) {
      const at = p.text.indexOf(term);
      if (at >= 0) found = before + countWords(p.text.slice(0, at + term.length));
    }
    before += p.words;
  }
  return { words: found, total: before };
}

/** ページの先頭から words 語を確実に読み過ぎたと見なせる時刻。ページの終わりにぶつかるなら null。 */
function pacedFireAt(words, total, est) {
  const slow = (words / (est.wpm * PACED.slowFactor)) * 60_000 * (1 + PACED.cvMargin * est.cv);
  const ms = Math.max(PACED.minMs, slow);
  const endMs = (total / est.wpm) * 60_000 - PACED.endGuardMs;
  if (ms > PACED.maxMs || ms > endMs) return null;
  return pageStartedAt + ms;
}

/** 作っている間に予定が替わったうんちく。1回めくられただけなら「さっきのページの」として出す(#106)。 */
function lateItem(item) {
  const fate = () => {
    const now = Date.now();
    const free =
      !paced && !stopped && !stage.modalOpen && now >= macroUntil && now - lastQuizAt >= PAGE_EVENTS.afterQuizMs;
    return lateTrivia({ turned: pageTurns - item.turn, carryTurns: PACED.carryTurns, free, item, lastBearAt, leftAt });
  };
  if (fate() === 'carry') {
    carry = item;
    return;
  }
  setTimeout(() => {
    if (fate() !== 'show') return;
    lastBearAt = Date.now(); // 次のくままでの間隔は、出した時から数える
    showTrivia(item, { from: 'prev', side: bearSide(null), timing: 'late' });
  }, PAGE_EVENTS.delayMs);
}

function cancelPaced() {
  if (paced?.timer) clearTimeout(paced.timer);
  paced = null;
}

/** 新しいページの本文が来るまで待つ(来なければ null)。 */
function newPageText(turn, waitMs = 4_000) {
  return new Promise((resolve) => {
    const t0 = Date.now();
    const check = () => {
      if (plannedTurn === turn && page) return resolve(page);
      if (Date.now() - t0 > waitMs || pageTurns !== turn) return resolve(null);
      setTimeout(check, 150);
    };
    check();
  });
}

/**
 * 速さに合わせた出し方。新しいページの本文が来てから出す時刻を決める。うんちくは、いまのページから作り、
 * その語を読み過ぎた頃に。語が見つからない・ページの終わり近く・作るのが遅かった、なら次のめくりに持ち越す。
 */
function schedulePaced(talk, est) {
  cancelPaced();
  const mine = { turn: pageTurns, timer: 0, bearAt: lastBearAt };
  paced = mine;
  const alive = () => paced === mine && !stopped && !stage.modalOpen;
  const at = (fireAt, fn) => {
    if (!alive()) return;
    mine.timer = setTimeout(() => alive() && fn(), Math.max(0, fireAt - Date.now()));
  };
  (async () => {
    const p = await newPageText(mine.turn);
    if (!p || !alive()) return;
    const { total } = wordsUntil('');
    if (total === 0) return;
    const peekLater = () => {
      const fireAt = pacedFireAt(total * PACED.peekAt, total, est);
      if (fireAt) at(fireAt, () => showPeek({ side: bearSide(PACED.peekAt), timing: 'paced' }));
    };
    const text = p.text.slice(0, PAGE_EVENTS.maxTextChars);
    if (!talk || text.length < PAGE_EVENTS.minTextChars) return peekLater();
    let item = null;
    const askedAt = Date.now();
    try {
      const res = await ask({ type: Msg.TRIVIA_REQUEST, paragraph_text: text });
      if (res?.ok && res.trivia?.text && !shownTrivia.has(res.trivia.text)) {
        item = { text: res.trivia.text, term: res.trivia.term ?? '', turn: mine.turn, bearAt: mine.bearAt, askedAt };
      }
    } catch {
      /* 作れなければ静かに諦める */
    }
    if (!item || stopped) return;
    if (paced !== mine) {
      lateItem(item);
      return;
    }
    const { words } = wordsUntil(item.term);
    const fireAt = words === null ? null : pacedFireAt(words, total, est);
    fxLog('うんちくの予定', { words, total, inMs: fireAt ? Math.round(fireAt - Date.now()) : null });
    if (!fireAt) {
      carry = item;
      return;
    }
    at(fireAt, () => showTrivia(item, { from: 'now', side: bearSide(words / total) }));
  })();
}

// ---- 押せる所を殻に知らせる ----
// 絵は stage.js の影の中(開いた shadowRoot)。クイズとフィナーレの間は窓全体、うんちくとくまは角のカードだけ
let lastHit = '';
function hitAreas() {
  if (stage.modalOpen) return [{ x: 0, y: 0, w: innerWidth, h: innerHeight }];
  const out = [];
  for (const host of document.documentElement.children) {
    for (const el of host.shadowRoot?.querySelectorAll('.corner .bear, .bubble') ?? []) {
      const r = el.getBoundingClientRect();
      if (r.width > 0 && r.height > 0) out.push({ x: r.left, y: r.top, w: r.width, h: r.height });
    }
  }
  return out;
}
const hitTimer = setInterval(() => {
  if (stopped) return;
  const areas = hitAreas();
  const key = JSON.stringify(areas.map((a) => [a.x, a.y, a.w, a.h].map(Math.round)));
  if (key === lastHit) return;
  lastHit = key;
  call('overlay.hit', areas, SID).catch(() => {});
}, 250);

// ---- 読了フィナーレ(1セッション1回・拡張と同じ) ----
let finalePending = false;
let finaleShown = false;

/** よみりんの話がオチて、余白の飾りと縁の光が吸い込まれてから、フィーバーへ。大きさは θ のまま。 */
async function showBookFinale() {
  if (stopped || finaleShown || theta <= 0) return;
  finaleShown = true;
  lastHintAt = Date.now();
  lastBearAt = Date.now();
  macroUntil = Date.now() + 3_000;
  report(EventType.EFFECT_SHOWN, { effect_id: 'book_finale' });
  fxLog('読了');
  stage.dismissCorner();
  const [{ aside = null } = {}] = await Promise.all([story?.ending(), margin.collapse()]);
  if (stopped || stage.modalOpen) return;
  stage.finale({
    intensity: theta / THETA_MAX,
    words: PAGE_EVENTS.words,
    glyphs: glyphsFromReading(),
    bear: !aside,
    aside,
    onClose: () => {},
  });
}

/** ことば吹雪の文字: 読み終えたページから漢字を中心に拾う(小書きのかな・記号は除く。拡張と同じ)。 */
function glyphsFromReading() {
  const text = readPages.map((p) => p.text).join('');
  const kanji = [...new Set(text.match(/[一-鿿]/g) ?? [])];
  const small = 'ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮー';
  const kana = [...new Set(text.match(/[ぁ-んァ-ン]/g) ?? [])].filter((c) => !small.includes(c));
  const pool = kanji.length >= 6 ? kanji : kanji.concat(kana);
  for (let i = pool.length - 1; i > 0; i -= 1) {
    const j = Math.floor(Math.random() * (i + 1));
    [pool[i], pool[j]] = [pool[j], pool[i]];
  }
  return pool.slice(0, 24);
}

/** 終わり。お祝いは余白のレアの当たり(拡張と同じ)。畳んだら殻に知らせる。 */
function stop({ celebrate = false } = {}) {
  if (stopped) return;
  stopped = true;
  clearTimeout(advanceTimer);
  clearInterval(hitTimer);
  call('overlay.hit', [], SID).catch(() => {});
  stage.close();
  const teardown = () => {
    margin.destroy();
    story?.destroy();
    clearSprites();
    void call('overlay.done', SID).catch(() => {});
  };
  if (celebrate && theta > 0) {
    margin.hint('rare', theta / THETA_MAX);
    setTimeout(teardown, demo && theta >= 5 ? 7_500 : 2_800);
  } else {
    teardown();
  }
}

/** 始めた本の画面だと確かめられない。いまのページの字は使わず、標本にもしない。 */
function pageGone() {
  page = null;
  earlyPage = null;
  pageHidden = true;
  leftAt = Date.now();
  cancelPaced();
  stage.dismissCorner();
}

globalThis.__overlay = (msg) => {
  if (msg?.session && msg.session !== SID) return; // 始め直したセッションの絵への合図
  switch (msg?.type) {
    case 'rs_text':
      setText(msg.rect);
      break;
    case 'rs_page':
      onPage(msg.page);
      break;
    case 'rs_book_end':
      // 最後のページに着いた。フィナーレは次の「読み終えた」画面に進んでから(最後のページを読んでいる途中には出さない)
      finalePending = true;
      break;
    case 'rs_book_end_screen':
      if (finalePending) {
        finalePending = false;
        showBookFinale();
      }
      break;
    case 'rs_page_turn':
      noteFlip();
      break;
    case 'rs_page_gone':
      pageGone();
      break;
    case 'rs_visible':
      if (msg.on === false) {
        pageHidden = true;
        leftAt = Date.now();
      }
      break;
    case 'rs_debug':
      // 開発版だけ: 作ってあるクイズ・うんちくを、抽選を待たずに出す(カードとクリックの確かめ)
      if (!dev || stopped) break;
      if (msg.show === 'quiz' && stock.quiz) {
        const item = stock.quiz;
        stock.quiz = null;
        showQuiz(item);
      } else if (msg.show === 'trivia' && stock.trivia) {
        const item = stock.trivia;
        stock.trivia = null;
        showTrivia(item);
      } else if (msg.show === 'peek') {
        showPeek();
      } else if (msg.show === 'finale') {
        showBookFinale();
      } else if (msg.show === 'paced') {
        const est = paceEstimate() ?? { wpm: 600, cv: 0.2 };
        fxLog('速さ', Math.round(est.wpm), '字/分');
        schedulePaced(true, est);
      }
      fxLog('試し', msg.show);
      break;
    case 'rs_theta':
      theta = msg.theta ?? 0;
      break;
    case 'rs_stop':
      stop({ celebrate: msg.celebrate === true });
      break;
  }
};

// θ はセッションから(核の保存と競走しても取りこぼさないよう、見えるまで少し待つ)。設定といまの本文の枠は殻から
let session = null;
for (let i = 0; i < 6 && !session && !stopped; i += 1) {
  const res = await ask({ type: Msg.GET_STATUS }).catch(() => null);
  session = res?.session ?? null;
  if (res?.state?.pace?.wpm > 0) pacePrior = res.state.pace; // 前回までの読む速さ(持ち越し)
  if (!session) await new Promise((r) => setTimeout(r, 250));
}
if (!session || session.state === SessionState.ENDED) stop();
if (!stopped) {
  const settings = await call('settings').catch(() => ({}));
  demo = settings?.demo === true;
  turnMode = turnFxMode(settings?.turn_mode);
  theta = session.theta ?? 0;
  setText(settings?.text);
  ready = true;
  fxLog('始めた', { theta, turnMode });
  if (earlyPage) onPage(earlyPage);
}
