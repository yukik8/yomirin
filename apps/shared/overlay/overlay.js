// 本の窓に重ねる窓の絵(#74・#75)。拡張の content script(extension/src/content/main.js)のうち、本文の字を読まなくても
// 動く読書中の演出を、同じ部品(margin.js・turnfx.js・story.js・stage.js)と同じ決まり(config.js の READING_FX)で出す:
//   - Micro: めくりの演出(ちゃんと読んだページをめくった瞬間に、確率 maxP × θ/8)
//   - Meso:  縁の光と、右下の角のよみりんの話(ちゃんと読んだページをめくるたびに少しずつ)
//   - Macro: 章の区切りのフィーバー。見出しはまだ分からない(本文を読まない)ので、話がオチたら(拡張の見出しの無い本と同じ)
//   - 終わり: 余白のお祝い(レアの当たり)
// 本文に結びつく演出(ヒント・予告・クイズ・うんちく)は、殻が本文を読めるようになってから(#75 の後半)。
// 描くのは本文の枠(殻が撮ったコマで測る)の外だけ。決まりは docs/style.md §7。
//
// 殻から(__overlay(msg)): rs_text(本文の枠)・rs_page_turn(めくった)・rs_theta・rs_stop
// 殻へ(__native.call):    ui.send(GET_STATUS・REPORT)・settings(デモ・めくりの置き場所・いまの本文の枠)・overlay.done・log

import { Msg, EventType, SessionState } from '../../../extension/src/core/events.js';
import { THETA_MAX, READING_FX, PAGE_EVENTS, turnFxMode } from '../../../extension/src/core/config.js';
import { Paint, clearSprites, staticSprite } from '../../../extension/src/content/paint.js';
import { bearImg, bearURL } from '../../../extension/src/content/bear.js';
import { createStage } from '../../../extension/src/content/stage.js';
import { createMargin } from '../../../extension/src/content/margin.js';
import { createTurnFx } from '../../../extension/src/content/turnfx.js';
import { createStory } from '../../../extension/src/content/story.js';

const call = (method, ...args) => globalThis.__native?.call(method, ...args) ?? Promise.reject(new Error('no native'));
const report = (event, payload) => void call('ui.send', { type: Msg.REPORT, event, payload }).catch(() => {});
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

const stage = createStage({ Paint, bearImg });
const margin = createMargin(Paint, { bearURL, staticSprite, fx: READING_FX, createTurnFx });
const story = READING_FX.story.enabled ? createStory(Paint, { fx: READING_FX.story }) : null;
story?.begin();

/** 本文の枠(本の窓の中の px)。演出は、この外にだけ描く。 */
function setText(rect) {
  if (!rect || !Number.isFinite(rect.left)) return;
  margin.setText(rect);
  story?.setText(rect);
}

/**
 * めくった(殻が撮ったコマで見つけた)。めくりの演出はすぐ、縁の光と話は新しいページが落ち着いてから(0.7 秒後)。
 * 殻の合図は、めくりの動きが落ち着いてから来るので、本文にかけない(timing 'late')。
 */
function noteFlip() {
  if (stopped || !ready) return;
  const now = Date.now();
  if (now - startedAt < 2_000) return; // 開いた直後はめくりではない
  if (now - flipAt < 1_200) return; // 同じめくり
  flipAt = now;
  fxLog('めくり');
  if (theta > 0) maybeTurnFx(now - lastAdvanceAt);
  clearTimeout(advanceTimer);
  advanceTimer = setTimeout(onAdvance, 700);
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

  // Macro: 見出しが分からないので、よみりんの話が限界で何めくりか待ったら(話が無ければ fallbackPages ごと)章を区切る
  const byPages = story ? story.ripe : cyclePages >= READING_FX.garden.fallbackPages;
  if (READING_FX.chapter.enabled && byPages && cyclePages >= READING_FX.garden.minPages) {
    chapterMacro();
    return;
  }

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
}

/** Macro・章の区切り: 話がオチて、縁の光が吸い込まれて、フィーバー(言葉なし)。数秒で本に戻る。 */
async function chapterMacro() {
  report(EventType.EFFECT_SHOWN, { effect_id: 'chapter_pages' });
  cyclePages = 0;
  bearPlaced = false;
  stage.dismissCorner();
  const [{ progress = 1, aside = null } = {}] = await Promise.all([story?.ending(), margin.collapse()]);
  if (stopped || stage.modalOpen) return;
  const min = READING_FX.story.minRelease;
  stage.finale({
    intensity: (theta / THETA_MAX) * (story ? min + (1 - min) * progress : 1),
    words: PAGE_EVENTS.words,
    glyphs: [],
    chapter: { label: null },
    bear: !aside,
    aside,
    onClose: () => {},
  });
}

/** 終わり。お祝いは余白のレアの当たり(拡張と同じ)。畳んだら殻に知らせる。 */
function stop({ celebrate = false } = {}) {
  if (stopped) return;
  stopped = true;
  clearTimeout(advanceTimer);
  stage.close();
  const teardown = () => {
    margin.destroy();
    story?.destroy();
    clearSprites();
    void call('overlay.done').catch(() => {});
  };
  if (celebrate && theta > 0) {
    margin.hint('rare', theta / THETA_MAX);
    setTimeout(teardown, demo && theta >= 5 ? 7_500 : 2_800);
  } else {
    teardown();
  }
}

globalThis.__overlay = (msg) => {
  switch (msg?.type) {
    case 'rs_text':
      setText(msg.rect);
      break;
    case 'rs_page_turn':
      noteFlip();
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
  const res = await call('ui.send', { type: Msg.GET_STATUS }).catch(() => null);
  session = res?.session ?? null;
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
}
