import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import {
  EYES, headPose, irisOf, frameOf, onScreenOf, createTracker, statsOf, addStats, fitRidge, predict, smooth,
  usable, teacherOf, fitProgress, predictPage, thirds, gateOf, evaluate, FEATURES, vectorOf, createFollower, speedOf, followPage,
  rangeOf, outside, lineErrors, createReturns, tuneSample, tuneReturns, createLineTracker, sessionStats, pastOf, pruneSessions,
} from '../../tools/eyes-lab/signals.js';
import { parseCsv, sessionsOfCsv, stemOf, timeOfStem, kindOf, idOf, pruneByKind } from '../../tools/eyes-lab/learned.js';
import { linesOf, paginate, pageOfPlace, widthOf, bookOfText } from '../../tools/eyes-lab/layout.js';
import { homography, applyH, rtOf, headVector, faceWidthCm } from '../../tools/eyes-lab/gaze.js';

const close = (a, b, eps = 1e-6) => assert.ok(Math.abs(a - b) <= eps, `${a} ≠ ${b}`);
const rad = (d) => (d * Math.PI) / 180;

// 頭の向き → 4×4(列優先・平行移動つき)。y 上・z がカメラ向きの座標で、yaw は y 軸、pitch は x 軸の回転
function matrix({ yaw = 0, pitch = 0 }, rowMajor = false) {
  const [cy, sy, cp, sp] = [Math.cos(rad(yaw)), Math.sin(rad(yaw)), Math.cos(rad(-pitch)), Math.sin(rad(-pitch))];
  const Ry = [[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]];
  const Rx = [[1, 0, 0], [0, cp, -sp], [0, sp, cp]];
  const R = Ry.map((r) => [0, 1, 2].map((j) => r.reduce((a, v, k) => a + v * Rx[k][j], 0)));
  const M = [[...R[0], 1.5], [...R[1], -2], [...R[2], -42], [0, 0, 0, 1]];
  return rowMajor ? M.flat() : [0, 1, 2, 3].flatMap((c) => M.map((r) => r[c]));
}

test('頭の向き: 列優先でも行優先でも、正面は 0、下を向くと pitch が負、横を向くと yaw が出る', () => {
  for (const rowMajor of [false, true]) {
    const z = headPose(matrix({}, rowMajor));
    close(z.yaw, 0);
    close(z.pitch, 0);
    const down = headPose(matrix({ pitch: -20 }, rowMajor));
    close(down.pitch, -20, 1e-9);
    close(down.yaw, 0, 1e-9);
    const side = headPose(matrix({ yaw: 30 }, rowMajor));
    close(Math.abs(side.yaw), 30, 1e-9);
    close(side.pitch, 0, 1e-9);
  }
  assert.equal(headPose(matrix({ pitch: -20 }), -1).pitch > 0, true, 'pitchSign で逆にできる');
  assert.equal(headPose(null), null);
  for (const rowMajor of [false, true]) {
    const p = headPose(matrix({ yaw: 10 }, rowMajor));
    assert.deepEqual([p.x, p.y, p.z], [1.5, -2, -42], '頭の位置(平行移動)も、列優先・行優先のどちらでも取れる');
  }
});

// 478 点の顔を作る。目は横 40px、虹彩は目の中の (ix, iy) に置く(iy は目の幅に対する下向き)。
// lid はまぶたの開き(1 で上下 16px = 目の幅の 0.4)
function face({ ix = 0.5, iy = 0, lid = 1, swapIris = false, w = 640, h = 480 } = {}) {
  const lm = Array.from({ length: 478 }, () => ({ x: 0.5, y: 0.5, z: 0 }));
  const put = (i, x, y) => (lm[i] = { x: x / w, y: y / h, z: 0 });
  // 画像の左にある目(本人の右目)と右にある目(本人の左目)
  const eyes = { right: { inner: 133, outer: 33, x0: 260, lids: [159, 145] }, left: { inner: 362, outer: 263, x0: 340, lids: [386, 374] } };
  put(eyes.right.outer, 260, 200);
  put(eyes.right.inner, 300, 200);
  put(eyes.left.inner, 340, 200);
  put(eyes.left.outer, 380, 200);
  for (const e of Object.values(eyes)) {
    put(e.lids[0], e.x0 + 20, 200 - 8 * lid);
    put(e.lids[1], e.x0 + 20, 200 + 8 * lid);
  }
  const iris = [
    [260 + ix * 40, 200 + iy * 40],
    [340 + ix * 40, 200 + iy * 40],
  ];
  if (swapIris) iris.reverse();
  put(468, ...iris[0]);
  put(473, ...iris[1]);
  put(234, 200, 240);
  put(454, 440, 240);
  // 虹彩の左右の縁(直径 12px)
  for (const [c, a, b] of [[iris[0], 469, 471], [iris[1], 474, 476]]) {
    put(a, c[0] + 6, c[1]);
    put(b, c[0] - 6, c[1]);
  }
  return lm;
}

test('虹彩: 目の幅で割った位置になり、両目とも画像の左が 0。虹彩の番号の左右が入れ替わっても、近いほうの目に結ぶ', () => {
  for (const swapIris of [false, true]) {
    const a = irisOf(face({ ix: 0.25, iy: 0.1, swapIris }));
    close(a.right.x, 0.25);
    close(a.left.x, 0.25);
    close(a.right.y, 0.1);
    close(a.left.y, 0.1);
    close(a.right.open, 0.4);
  }
  assert.equal(irisOf([]), null);
});

const result = ({ blink = 0.05, lookDown = 0, jaw = 0, yaw = 0, pitch = -5, ix = 0.5, iy = 0, lid = 1 } = {}) => ({
  faceLandmarks: [face({ ix, iy, lid })],
  faceBlendshapes: [
    {
      categories: [
        ['eyeBlinkLeft', blink],
        ['eyeBlinkRight', blink],
        ['eyeLookDownLeft', lookDown],
        ['eyeLookDownRight', lookDown],
        ['jawOpen', jaw],
      ].map(([categoryName, score]) => ({ categoryName, score })),
    },
  ],
  facialTransformationMatrixes: [{ rows: 4, columns: 4, data: matrix({ yaw, pitch }) }],
});

test('1コマ: 顔が無ければ face だけ。あれば、まぶた・下を見る・頭の向き・虹彩・顔の幅が入り、画面に向いているかが決まる', () => {
  assert.deepEqual(frameOf({ faceLandmarks: [] }), { face: false, luma: null });
  const f = frameOf(result({ blink: 0.3, lookDown: 0.6, pitch: -10 }), { luma: 120 });
  close(f.blink, 0.3);
  close(f.lookDown, 0.6);
  close(f.pitch, -10, 1e-9);
  close(f.irisRX, 0.5);
  close(f.faceWidth, 240 / 640);
  close(f.irisD, 12 / 640, 1e-9);
  assert.deepEqual([f.headX, f.headY, f.headZ], [1.5, -2, -42]);
  close(f.eyeX, (280 + 360) / 2 / 640);
  close(f.eyeY, 200 / 480);
  assert.equal(onScreenOf(f), true);
  assert.equal(onScreenOf(frameOf(result({ yaw: 40 }))), false, '横を向いた');
  assert.equal(onScreenOf(frameOf(result({ pitch: -40 }))), false, '下を向きすぎ(手元・スマホ)');
  assert.equal(onScreenOf({ face: false }), false);
  assert.deepEqual(vectorOf(f, FEATURES.base).length, 6);
  assert.equal(vectorOf({ face: false }, FEATURES.base), null);
});

// 追跡器に、6fps で数字を流す
function run(steps, C = EYES) {
  const tr = createTracker(C);
  const events = [];
  const rows = [];
  let t = 0;
  let last;
  for (const [ms, opts] of steps) {
    const f = opts === null ? { face: false } : frameOf(result(opts));
    for (const end = t + ms; t < end; t += 1000 / 6) {
      last = tr.push(t, f);
      events.push(...last.events);
      rows.push(...last.rows);
    }
  }
  return { events, rows, last, types: events.map((e) => e.type) };
}
const OPEN = { blink: 0.05 };
// 閉じたコマ: まぶたの開きはふだんの 0.1。blendshape は実際の記録と同じく上がりきらず、下を見る値も一緒に上がる
const SHUT = { blink: 0.65, lookDown: 0.6, lid: 0.1 };

test('閉じ: まぶたの開きがふだんの半分未満。0.4秒未満はまばたき、以上は長い閉じ', () => {
  const r = run([[30_000, OPEN], [300, SHUT], [5000, OPEN], [800, SHUT], [5000, OPEN]]);
  assert.equal(r.types.filter((x) => x === 'blink').length, 1);
  assert.equal(r.types.filter((x) => x === 'long_close').length, 1);
  close(r.last.now.lidRatio, 1);
  // 6fps でまばたきの1コマだけ半分ほど閉じたのも、まばたきに数える(blendshape は 0.45 どまり)
  const one = run([[30_000, OPEN], [1000 / 6, { blink: 0.45, lookDown: 0.4, lid: 0.35 }], [3000, OPEN]]);
  assert.equal(one.types.filter((x) => x === 'blink').length, 1);
});

test('閉じ: 下の行を読んでまぶたが下がっても(開き 0.78・blendshape 0.6・下を見る 0.7)、閉じと数えない', () => {
  const down = run([[30_000, OPEN], [3000, { blink: 0.6, lookDown: 0.7, lid: 0.78 }]]);
  assert.equal(down.last.now.closed, false);
  assert.equal(down.types.includes('long_close'), false);
  const half = run([[30_000, OPEN], [3000, { blink: 0.5, lookDown: 0.5, lid: 0.4 }]]);
  assert.equal(half.last.now.closed, true, '目を半分閉じたら(開き 0.4)、下を見る値が上がっていても閉じ');
});

test('閉じ: 手元やスマホを見下ろして(画面から外れて)まぶたが下がっても、閉じにも perclos にも数えない', () => {
  const r = run([[30_000, OPEN], [20_000, { blink: 0.6, lookDown: 0.8, lid: 0.3, pitch: -40 }]]);
  assert.equal(r.last.now.closed, false);
  assert.equal(r.last.now.perclos, 0);
  assert.equal(r.types.includes('long_close'), false);
});

test('画面にあるか: 外れて0.5秒で away、戻って0.3秒で back。0.3秒だけ外れても away にしない', () => {
  const short = run([[5000, OPEN], [300, { ...OPEN, yaw: 45 }], [3000, OPEN]]);
  assert.equal(short.types.includes('away'), false);
  const long = run([[5000, OPEN], [1500, { ...OPEN, yaw: 45 }], [3000, OPEN]]);
  assert.deepEqual(long.types.filter((x) => x === 'away' || x === 'back'), ['away', 'back']);
  const gone = run([[5000, OPEN], [1500, null]]);
  assert.equal(gone.last.now.onScreen, false, '顔が無いのも外れ');
});

test('うとうと: 60秒に長い閉じ2回で on、90秒下回って off。まばたきだけでは on にならない', () => {
  const blinks = [[30_000, OPEN]];
  for (let i = 0; i < 40; i += 1) blinks.push([200, SHUT], [3000, OPEN]);
  assert.equal(run(blinks).types.includes('drowsy_on'), false);
  const r = run([[30_000, OPEN], [600, SHUT], [10_000, OPEN], [600, SHUT], [10_000, OPEN], [200_000, OPEN]]);
  const on = r.events.find((e) => e.type === 'drowsy_on');
  assert.ok(on, 'on');
  assert.match(on.why, /long_close/);
  const first = r.events.find((e) => e.type === 'long_close');
  const off = r.events.find((e) => e.type === 'drowsy_off');
  assert.ok(off, 'off');
  close(off.t - first.t, EYES.windowMs + EYES.drowsy.offMs, 400); // 1回目の長い閉じが窓から出て、さらに90秒
});

test('うとうと: 目を半分閉じ続ける(perclos が高い)と、60秒続いたところで on', () => {
  const r = run([[30_000, OPEN], [100_000, SHUT]]);
  const on = r.events.find((e) => e.type === 'drowsy_on');
  assert.ok(on);
  assert.ok(on.t - 30_000 <= 60_000 + 15_000, `${on.t}`);
});

test('うとうと: あくび(あごが1.5秒)+ perclos > 0.08 で on', () => {
  const yawnOnly = run([[30_000, OPEN], [2000, { ...OPEN, jaw: 0.8 }], [5000, OPEN]]);
  assert.ok(yawnOnly.types.includes('yawn'));
  assert.equal(yawnOnly.types.includes('drowsy_on'), false, 'perclos が低ければあくびだけでは on にしない');
  // perclos を 0.08〜0.15 にする(長い閉じは数えない短い閉じを重ねる: 5秒ごとに 0.33秒)
  const half = [[30_000, OPEN]];
  for (let i = 0; i < 14; i += 1) half.push([340, SHUT], [3000, OPEN]);
  half.push([2000, { ...OPEN, jaw: 0.8 }], [3000, OPEN]);
  const yawned = run(half);
  assert.equal(yawned.types.includes('long_close'), false);
  const on = yawned.events.find((e) => e.type === 'drowsy_on');
  assert.ok(on, 'on');
  assert.equal(on.why, 'yawn');
});

test('1秒ごとの行: #6 の信号の形(t・face・on_screen・progress・closed_ms・perclos・drowsy・conf)', () => {
  const r = run([[5000, OPEN]]);
  assert.ok(r.rows.length >= 4);
  assert.deepEqual(Object.keys(r.rows[0]).sort(), ['closed_ms', 'conf', 'drowsy', 'face', 'on_screen', 'perclos', 'progress', 't'].sort());
  assert.equal(r.rows[0].face, true);
  assert.equal(r.rows[1].t - r.rows[0].t, 1000);
});

test('リッジ回帰: 雑音の無い一次式を取り戻す。ページを抜いた統計は、足し引きで作り直したものと同じ', () => {
  const rows = [];
  for (let i = 0; i < 200; i += 1) {
    const x = [Math.sin(i), Math.cos(i * 1.3) * 5, (i % 7) / 7];
    rows.push({ x, y: 0.3 * x[0] - 0.02 * x[1] + 0.5 * x[2] + 0.1 });
  }
  const m = fitRidge(statsOf(rows), 1e-9);
  close(m.w[0], 0.3, 1e-4);
  close(m.w[1], -0.02, 1e-4);
  close(m.w[2], 0.5, 1e-4);
  close(m.b, 0.1, 1e-4);
  close(predict(m, [1, 1, 1]), 0.88, 1e-4);
  const a = statsOf(rows.slice(0, 120));
  const b = statsOf(rows.slice(120));
  const back = addStats(addStats(a, b), b, -1);
  close(back.sxx[1][2], a.sxx[1][2], 1e-6);
  assert.equal(fitRidge(statsOf(rows.slice(0, 3)), 0.1), null, '数が足りなければ当てはめない');
});

test('なめらかにする: 直近1秒の中央値(後ろ向きだけ)', () => {
  assert.deepEqual(smooth([0, 100, 200, 1150, 1300], [0, 1, 0.5, 0.9, 0.2], 1000), [0, 0.5, 0.5, 0.7, 0.55]);
});

// 合成したページ: 虹彩の y・下を見る・まぶたの開きが、本当の位置に沿って動く(+ 雑音)。
// path は経過の割合 → 本当の位置(既定は同じ速さ)。頭の向き(yaw)は位置と関係なく揺れる
function pageOf(start, ms, { slope = 0.2, noise = 0.01, seed = 1, fill = 1, path = (u) => u, ...rest } = {}) {
  let s = seed;
  const rnd = () => ((s = (s * 16807) % 2147483647) / 2147483647 - 0.5) * 2;
  const frames = [];
  for (let t = start; t <= start + ms; t += 1000 / 6) {
    const p = path((t - start) / ms) * fill;
    const n = () => rnd() * noise;
    const f = {
      face: true, irisRX: 0.5 + n(), irisRY: -0.05 + slope * p + n(), irisLX: 0.5 + n(), irisLY: -0.05 + slope * p + n(),
      yaw: rnd() * 2, pitch: -8 - 30 * slope * p + rnd(),
      lookDownR: 0.1 + 1.5 * slope * p + n(), lookDownL: 0.1 + 1.5 * slope * p + n(), lookUpR: 0.1 - 0.5 * slope * p + n(), lookUpL: 0.1 - 0.5 * slope * p + n(),
      lookInR: 0.1 + n(), lookInL: 0.1 + n(), lookOutR: 0.1 + n(), lookOutL: 0.1 + n(), openR: 0.3 - 0.2 * slope * p + n(), openL: 0.3 - 0.2 * slope * p + n(),
    };
    frames.push({ t, on: true, x: Object.fromEntries(Object.entries(FEATURES).map(([k, names]) => [k, vectorOf(f, names)])), truth: rest.guided ? p : undefined });
  }
  return { start, end: start + ms, awayMs: 0, fill, frames, ...rest };
}

test('読み進み: 使えるページ(途中から・戻った・なぞった・短すぎ・長く離れたは除く)が minPages たまってから当てはめる(既定は1枚)', () => {
  assert.equal(usable(pageOf(0, 30_000)), true);
  assert.equal(usable(pageOf(0, 30_000, { skip: true })), false);
  assert.equal(usable(pageOf(0, 30_000, { guided: true })), false);
  assert.equal(usable(pageOf(0, 2000)), false);
  assert.equal(usable({ ...pageOf(0, 30_000), awayMs: 5000 }), false);
  assert.equal(EYES.progress.minPages, 1);
  assert.equal(fitProgress([pageOf(0, 30_000, { skip: true })]), null, '使えないページだけなら出ない');
  assert.ok(fitProgress([pageOf(0, 30_000)]), 'ふつうに読んだ1ページで出る');
  const P4 = { ...EYES.progress, minPages: 4 };
  const three = [0, 1, 2].map((i) => pageOf(i * 40_000, 30_000, { seed: i + 1 }));
  assert.equal(fitProgress(three, 'eyes', P4), null);
  assert.ok(fitProgress([...three, pageOf(200_000, 30_000, { seed: 9 })], 'eyes', P4));
  close(teacherOf({ start: 0, end: 10_000, fill: 0.5 }, 10_000), 0.5);
});

test('読み進み: 目が読み進みに沿って動けば、ページを抜いて当てても上1/3と下1/3を見分け、門が開き、なぞったページも当たる', () => {
  const pages = [0, 1, 2, 3, 4, 5].map((i) => pageOf(i * 40_000, 30_000 + i * 2000, { seed: i + 1 }));
  pages.push(pageOf(300_000, 25_000, { seed: 42, guided: true }));
  const e = evaluate(pages, 'base');
  assert.equal(e.pages, 6);
  assert.ok(e.lopo.acc > 0.95, `lopo ${e.lopo.acc}`);
  assert.ok(e.guided.acc > 0.95, `guided ${e.guided.acc}`);
  assert.equal(e.guided.pages, 1);
  const m = fitProgress(pages);
  assert.equal(gateOf(m, pages).open, true);
  const est = predictPage(m, pages[0]);
  assert.ok(est.at(-1).est > 0.8 && est[3].est < 0.2, `${est[3].est} → ${est.at(-1).est}`);
});

test('前の回から持ち越す: 前の回の統計量があれば、この回のページが0枚でも式が出て、なぞったページを当てる', () => {
  const before = [0, 1, 2, 3, 4].map((i) => pageOf(i * 40_000, 30_000 + i * 1000, { seed: i + 20 }));
  before.push(pageOf(250_000, 25_000, { seed: 31, guided: true, path: (u) => Math.min(1, u * 1.3) }));
  const s = sessionStats(before, 'base');
  assert.equal(s.pages, 6, 'ふつうの5枚(時間の教師)と、なぞった1枚(なぞった位置)');
  const sessions = [{ id: 'a', at: 1, sets: { base: s } }];
  const past = pastOf(sessions, 'base');
  assert.equal(past.pages, 6);
  assert.equal(fitProgress([], 'base'), null, '前の回が無ければ、この回のページがたまるまで出ない');
  const m = fitProgress([], 'base', EYES.progress, past);
  assert.ok(m);
  assert.equal(m.past, 6);
  const est = predictPage(m, pageOf(400_000, 28_000, { seed: 77, guided: true }), 'base');
  assert.ok(est.at(-1).est > 0.8 && est[3].est < 0.2, `${est[3].est} → ${est.at(-1).est}`);
  assert.equal(pastOf(sessions, 'base', EYES.progress, 'a'), null, 'いま読んでいる回は、前の回に数えない');
  const one = fitProgress([pageOf(500_000, 30_000, { seed: 5 })], 'base', EYES.progress, past);
  assert.ok(one.n > past.st.n, 'この回のページも足す');
});

test('前の回から持ち越す: 新しい回から keepPages ページぶんまで。覚えておく回も切るが、いまの回は残す', () => {
  const st = statsOf([{ x: [1, 2], y: 0.5 }]);
  const sessions = [1, 2, 3].map((at) => ({ id: `s${at}`, at, sets: { base: { st, pages: 30 } } }));
  const P = { ...EYES.progress, keepPages: 60 };
  assert.equal(pastOf(sessions, 'base', P).sessions, 2);
  assert.equal(pastOf(sessions, 'base', P).pages, 60);
  assert.deepEqual(pruneSessions(sessions, P).map((s) => s.id), ['s3', 's2']);
  assert.deepEqual(pruneSessions(sessions, P, 's1').map((s) => s.id), ['s3', 's2', 's1']);
});

test('組み方の種類: 横書き・縦書き × 1ページ・見開き。覚えていない前の回は横書き・1ページ。覚えておく回は種類ごとに切る', () => {
  assert.equal(kindOf(null), 'h1');
  assert.equal(kindOf({ vertical: true, spread: false }), 'v1');
  assert.equal(kindOf({ vertical: false, spread: true }), 'h2');
  assert.equal(idOf('s', 'h1'), 's');
  assert.equal(idOf('s', 'v1'), 's-v1');
  const st = statsOf([{ x: [1, 2], y: 0.5 }]);
  const h = [1, 2, 3].map((at) => ({ id: `h${at}`, at, sets: { base: { st, pages: 30 } } }));
  const v = [{ id: 'v1', at: 0, layout: { vertical: true }, sets: { base: { st, pages: 30 } } }];
  const kept = pruneByKind([...h, ...v], { ...EYES.progress, keepPages: 60 }).map((s) => s.id);
  assert.deepEqual(kept.sort(), ['h2', 'h3', 'v1'], '横書きの回が多くても、縦書きの回は押し出されない');
});

test('前の記録を読む: 書き出した CSV(frames と pages)から、その回の統計量を作り直す', () => {
  const cell = (v) => (v == null ? '' : /[",\n]/.test(String(v)) ? `"${String(v).replace(/"/g, '""')}"` : String(v));
  const keys = ['t', 'face', 'onScreen', 'lidShut', 'irisRX', 'irisRY', 'irisLX', 'irisLY', 'yaw', 'pitch', 'truth', 'session', 'note'];
  const rows = [];
  const pages = [];
  let seed = 3;
  const rnd = () => ((seed = (seed * 16807) % 2147483647) / 2147483647 - 0.5) * 0.02;
  for (let i = 0; i < 5; i += 1) {
    const start = i * 40_000;
    const ms = 30_000;
    const guided = i === 4;
    pages.push({ unit: i, start, end: start + ms, guided, skip: false, awayMs: 0, fill: 1 });
    for (let t = start; t < start + ms; t += 250) {
      const p = (t - start) / ms;
      rows.push({ t, face: true, onScreen: true, lidShut: false, irisRX: 0.5 + rnd(), irisRY: -0.05 + 0.2 * p + rnd(), irisLX: 0.5 + rnd(), irisLY: -0.05 + 0.2 * p + rnd(), yaw: rnd() * 50, pitch: -8 - 6 * p + rnd() * 50, truth: guided ? p.toFixed(4) : null, session: '20261206-1530-07', note: '眼鏡あり, "昼"' });
    }
  }
  const toCsv = (rs, ks) => `${ks.join(',')}\n${rs.map((r) => ks.map((k) => cell(r[k])).join(',')).join('\n')}\n`;
  const framesCsv = toCsv(rows, keys);
  assert.equal(parseCsv(framesCsv)[0].note, '眼鏡あり, "昼"', '" で囲んだ欄の , と "" を戻す');
  const all = sessionsOfCsv('20261206-1545', framesCsv, toCsv(pages, Object.keys(pages[0])));
  assert.equal(all.length, 1, '組み方の欄が無い前の書き出しは、どれも横書き・1ページ');
  const [s] = all;
  assert.equal(s.id, '20261206-1530-07', 'CSV の session 欄があれば、それを印にする(同じ回を二度読んでも置き換わる)');
  assert.equal(kindOf(s.layout), 'h1');
  assert.equal(s.sets.base.pages, 5);
  assert.equal(s.sets.eyes, undefined, '数字の無い組は作らない');
  const m = fitProgress([], 'base', EYES.progress, pastOf([s], 'base'));
  close(predict(m, [0.5, -0.05 + 0.2 * 0.9, 0.5, -0.05 + 0.2 * 0.9, 0, -8 - 6 * 0.9]), 0.9, 0.1);
  // 途中で縦書きにした回は、組み方の種類ごとに分ける(横書きの式を縦書きに使わない)
  const mixed = pages.map((p, i) => ({ ...p, vertical: i >= 2, spread: false }));
  const parts = sessionsOfCsv('20261206-1545', framesCsv, toCsv(mixed, Object.keys(mixed[0])));
  assert.deepEqual(parts.map((x) => [x.id, kindOf(x.layout), x.sets.base.pages]), [['20261206-1530-07', 'h1', 2], ['20261206-1530-07-v1', 'v1', 3]]);
  assert.equal(stemOf('eyes-20261205-1746-frames.csv'), '20261205-1746');
  assert.equal(stemOf('notes.csv'), null);
  assert.equal(new Date(timeOfStem('20261205-1746')).getHours(), 17);
});

test('読み進み: 目が読み進みと関係なく動くなら、門は閉じる', () => {
  const pages = [0, 1, 2, 3, 4, 5].map((i) => pageOf(i * 40_000, 30_000, { slope: 0, noise: 0.05, seed: i + 7 }));
  const m = fitProgress(pages);
  assert.equal(gateOf(m, pages).open, false);
  const e = evaluate(pages, 'base');
  assert.ok(e.lopo.acc < 0.8, `${e.lopo.acc}`);
});

test('追う: 目が無ければ、めくってからの時間 × ふだんの速さで進み、画面から外れている間は止まり、ページの外へ出ない', () => {
  const f = createFollower();
  f.open(0, { speed: 0.05, fill: 1 });
  for (let t = 0; t <= 10_000; t += 100) f.step(t);
  assert.ok(Math.abs(f.value.x - 0.5) < 1e-9, `${f.value.x}`);
  for (let t = 10_100; t <= 20_000; t += 100) f.step(t, null, 0.04, true);
  assert.ok(Math.abs(f.value.x - 0.5) < 1e-9, 'よそ見の間は止まる');
  for (let t = 20_100; t <= 60_000; t += 100) f.step(t);
  assert.equal(f.value.x, 1);
  const half = createFollower();
  half.open(0, { speed: 0.05, fill: 0.4 });
  for (let t = 0; t <= 30_000; t += 100) half.step(t);
  assert.equal(half.value.x, 0.4, '章の終わりの短いページは、字のある所まで');
  assert.ok(f.value.sd > 0);
});

test('追う: なぞる速さを揺らし途中で止めたページでは、時間だけより、時間と目を合わせたほうが当たる', () => {
  const natural = [0, 1, 2, 3, 4, 5].map((i) => pageOf(i * 40_000, 30_000, { seed: i + 1, noise: 0.03 }));
  assert.ok(Math.abs(speedOf(natural) - 1 / 30) < 1e-3, 'ふだんの速さ = 1ページ30秒');
  // 1.5倍の速さで読み、真ん中で4秒止まる(20秒のページ)
  const path = (u) => (u < 0.4 ? u * 1.25 : u < 0.6 ? 0.5 : 0.5 + (u - 0.6) * 1.25);
  const guided = pageOf(300_000, 20_000, { seed: 42, noise: 0.03, guided: true, path });
  const e = evaluate([...natural, guided], 'eyes');
  assert.equal(e.guided.pages, 1);
  assert.ok(e.guided.both.mae < e.guided.time.mae, `合わせた ${e.guided.both.mae} / 時間だけ ${e.guided.time.mae}`);
  assert.ok(e.guided.both.mae < e.guided.mae + 0.02, `合わせた ${e.guided.both.mae} / 目だけ ${e.guided.mae}`);
  const rows = followPage(fitProgress(natural), speedOf(natural), guided);
  assert.ok(rows.every((r) => r.both >= 0 && r.both <= 1 && r.sd > 0));
});

test('当てはめの残差: 統計量から出した残差の2乗平均が、実際に当てて測ったものと同じ', () => {
  const pages = [0, 1, 2, 3].map((i) => pageOf(i * 40_000, 30_000, { seed: i + 3, noise: 0.05 }));
  const m = fitProgress(pages);
  const res = pages.flatMap((p) => p.frames.map((f) => (teacherOf(p, f.t) - predict(m, f.x.eyes)) ** 2));
  assert.ok(Math.abs(m.r2 - res.reduce((a, b) => a + b) / res.length) < 1e-9);
});

test('教師にしないコマ: 目の数字が、ふだんの範囲(中央値から散らばりの3倍)の外のコマは当てはめに使わない', () => {
  // 1割のコマで右下の欄を見る(虹彩が右へ大きく寄り、下を見る。時間の教師とは関係なく、ページのどこでも)
  const names = FEATURES.eyes;
  const panel = { irisRX: 0.9, irisLX: 0.9, irisRY: 0.15, irisLY: 0.15, lookDownR: 0.4, lookDownL: 0.4 };
  const glance = (p, k) => ({
    ...p,
    frames: p.frames.map((f, i) => (i % 10 === k ? { ...f, x: { ...f.x, eyes: f.x.eyes.map((v, j) => panel[names[j]] ?? v) } } : f)),
  });
  const clean = [0, 1, 2, 3, 4, 5].map((i) => pageOf(i * 40_000, 30_000, { seed: i + 1 }));
  const dirty = clean.map((p, i) => glance(p, i % 10));
  const range = rangeOf(dirty);
  assert.equal(outside(range, dirty[0].frames[0].x.eyes), true, '右を見たコマは外');
  assert.equal(outside(range, dirty[0].frames[1].x.eyes), false, 'ふつうに読んでいるコマは中');
  const m = fitProgress(dirty);
  assert.ok(m.dropped > 0.08 && m.dropped < 0.12, `捨てた ${m.dropped}`);
  // 捨てずに当てはめると、右を見たコマに引っぱられる。捨てれば、汚れていないページの式とほぼ同じ
  const keep = fitProgress(dirty, 'eyes', { ...EYES.progress, outlierK: Infinity });
  const base = fitProgress(clean);
  const err = (mm) => clean[0].frames.reduce((a, f) => a + Math.abs(predict(mm, f.x.eyes) - predict(base, f.x.eyes)), 0) / clean[0].frames.length;
  assert.ok(err(m) < err(keep) / 3, `捨てた ${err(m)} / 捨てない ${err(keep)}`);
  assert.ok(err(keep) > 0.01, `捨てないと、ふつうのコマの推定が ${err(keep)} ずれる`);
  assert.equal(base.dropped, 0, 'よそ見が無ければ何も捨てない');
});

test('追う: いまの位置から遠すぎる目(よそ見)は使わない。続けて3秒捨てたら、見失ったとみなして受け入れる', () => {
  const f = createFollower();
  f.open(0, { speed: 0.05, fill: 1 });
  for (let t = 0; t <= 4000; t += 166) f.step(t, 0.05 * (t / 1000), 0.01);
  const at = f.value.x;
  const r = f.step(4166, 0.95, 0.01);
  assert.equal(r.gated, true);
  assert.ok(Math.abs(r.x - (at + 0.05 * 0.166)) < 0.01, `${at} → ${r.x}`);
  let t = 4166;
  while (f.value.gated && t < 9000) {
    t += 166;
    f.step(t, 0.95, 0.01);
  }
  assert.ok(t - 4166 >= 2900 && t - 4166 <= 3400, `${t - 4166}ms で受け入れた`);
  for (const end = t + 3000; t < end; ) {
    t += 166;
    assert.equal(f.step(t, 0.95, 0.01).gated, false, '見失ったあとは、近い目が来るまで受け入れ続ける');
  }
  const timeOnly = at + 0.05 * ((t - 4000) / 1000);
  assert.ok(f.value.x > timeOnly + 0.05, `時間だけなら ${timeOnly} → ${f.value.x}`);
  const off = createFollower({ ...EYES.follow, gate: 0 });
  off.open(0, { speed: 0.05, fill: 1 });
  assert.equal(off.step(166, 0.95, 0.01).gated, false, 'gate 0 なら捨てない');
});

test('行で見たずれ: |推定 − 正解| × 行数。中央・8割・3行の帯(±1行)に入った割合', () => {
  const r = lineErrors([
    { y: 0.5, est: 0.5, lines: 10 },
    { y: 0.5, est: 0.55, lines: 10 },
    { y: 0.5, est: 0.7, lines: 10 },
    { y: 0.5, est: 0.9, lines: 10 },
    { y: 0.5, est: 0.6, lines: null },
  ]);
  assert.equal(r.n, 4);
  close(r.med, 0.5);
  close(r.p80, 2);
  close(r.in3, 0.5);
  assert.equal(lineErrors([]).in3, null);
});

test('視線のモデルの前処理: 4点の射影変換・行列の列優先/行優先・頭の向き・顔の幅', () => {
  const src = [[10, 20], [12, 200], [300, 210], [290, 15]];
  const dst = [[0, 0], [0, 512], [512, 512], [512, 0]];
  const H = homography(src, dst);
  src.forEach((p, i) => applyH(H, p).forEach((v, j) => close(v, dst[i][j], 1e-6)));
  for (const rowMajor of [false, true]) {
    const { R, t } = rtOf(matrix({ yaw: 20, pitch: -10 }, rowMajor));
    close(t[2], -42);
    close(R[0][0] ** 2 + R[1][0] ** 2 + R[2][0] ** 2, 1);
  }
  // 正面を向いていれば、頭の向きは (0, 0, −1)
  headVector([[1, 0, 0], [0, 1, 0], [0, 0, 1]]).forEach((v, i) => close(v, [0, 0, -1][i]));
  // 虹彩の幅(10px)と顔の幅(140px)の比 → 1.2cm × 14 = 16.8cm
  const px = Array.from({ length: 478 }, () => [0, 0]);
  Object.assign(px, { 476: [100, 50], 474: [110, 50], 471: [200, 50], 469: [210, 50], 356: [80, 60], 127: [220, 60] });
  close(faceWidthCm(px), 16.8);
});

test('上1/3と下1/3: 真ん中の1/3は数えない。推定が 0.5 のどちら側か', () => {
  const r = thirds([
    { y: 0.1, est: 0.2 },
    { y: 0.9, est: 0.7 },
    { y: 0.5, est: 0.9 },
    { y: 0.2, est: 0.6 },
  ]);
  assert.equal(r.n, 3);
  close(r.acc, 2 / 3);
});

test('組み方: 行は字の数で切り、句読点と閉じ括弧はぶら下げる。字を落とさない', () => {
  const paras = ['あいうえおかきくけこ。」さしすせそ', '「たちつてと」', ''];
  const lines = linesOf(paras, 10);
  assert.equal(lines.map((l) => l.text).join(''), `　${paras[0]}${paras[1]}`);
  assert.equal(lines[0].text, '　あいうえおかきくけ', '段落の頭は一字下げ(括弧で始まる段落は下げない)');
  assert.ok(lines.every((l) => l.text.length <= 12));
  assert.ok(lines.every((l) => !/^[、。」』]/.test(l.text)), '行頭に句読点・閉じ括弧が来ない');
  const ended = linesOf(['あいうえおかきくけこ。」さ'], 11, { indent: false });
  assert.equal(ended[0].text, 'あいうえおかきくけこ。」');
  assert.equal(ended[1].at, 12);
});

test('組み方: 半角は全角の半分の幅。英単語の途中で切らない。字を落とさない', () => {
  assert.equal(widthOf('あいう'), 3);
  assert.equal(widthOf('abcd'), 2);
  assert.equal(widthOf('😀'), 1, '絵文字は1字(サロゲートを割らない)');
  const en = 'The quick brown fox jumps over the lazy dog and keeps running far away.';
  const lines = linesOf([en], 10, { indent: false });
  assert.equal(lines.map((l) => l.text).join(''), en);
  assert.ok(lines.every((l) => widthOf(l.text) <= 11), lines.map((l) => l.text).join('|'));
  assert.ok(lines.slice(0, -1).every((l) => / $/.test(l.text) || /[,.]$/.test(l.text)), `単語の切れ目で切る: ${lines.map((l) => l.text).join('|')}`);
  const mixed = linesOf(['日本語とEnglishがまざった文章、句読点。'], 8);
  assert.equal(mixed.map((l) => l.text).join(''), '　日本語とEnglishがまざった文章、句読点。');
  assert.ok(mixed.every((l) => !/^[、。]/.test(l.text)));
  assert.equal(linesOf(['ab😀cd'], 2, { indent: false }).map((l) => l.text).join(''), 'ab😀cd');
});

test('組み方: 貼った文章は、空でない行が段落。見出しの # と行頭の空白を取る', () => {
  const b = bookOfText('# 題\r\n\r\n　一つ目の段落。\n\n\t二つ目\n', '');
  assert.deepEqual(b.chapters[0].paras, ['題', '一つ目の段落。', '二つ目']);
  assert.equal(b.id, 'mine');
  assert.equal(b.title, '題');
  assert.equal(bookOfText('本文', 'メモ').title, 'メモ');
  assert.deepEqual(bookOfText('  \n').chapters[0].paras, []);
  const pages = paginate(bookOfText('あ'.repeat(100)), 10, 4);
  assert.equal(pages.length, 3);
});

test('組み方: 章はページの頭から。組み直しても同じ所を含むページへ戻る', () => {
  const { books } = JSON.parse(readFileSync(new URL('../../tools/eyes-lab/books.json', import.meta.url), 'utf8'));
  const ginga = books.find((b) => b.id === 'ginga');
  const pages = paginate(ginga, 24, 16);
  const flat = (s) => s.replace(/[\s　]/g, '');
  const body = pages.flat().filter((l) => !l.title).map((l) => l.text).join('');
  assert.equal(flat(body), flat(ginga.chapters.flatMap((c) => c.paras).join('')));
  for (let i = 1; i < pages.length; i += 1) {
    if (pages[i][0].chapter !== pages[i - 1][0].chapter) assert.equal(pages[i][0].title, true, `${i}`);
  }
  const target = pages[40].find((l) => l.para >= 0);
  const again = paginate(ginga, 30, 20);
  const k = pageOfPlace(again, target);
  const has = (p) => p.some((l) => l.chapter === target.chapter && l.para === target.para && l.at <= target.at && target.at < l.at + l.text.length);
  assert.ok(has(again[k]) || has(again[k + 1]) || (k > 0 && has(again[k - 1])), `${k}`);
});

// ---- 行で追う ----------------------------------------------------------------

// 横書きを読む目(虹彩の横を画面の向きにそろえたもの): 行の中は右へ進み、行の終わりで左へ跳ぶ。
// lines: 行ごとの秒数。小さな読み返し(行の途中で少し左へ)と、ぶれを足す
function readingEyes(lines, { fps = 6, amp = 0.04, jitter = 0.002, regress = true, seed = 7 } = {}) {
  let r = seed;
  const rnd = () => ((r = (r * 16807) % 2147483647) / 2147483647) - 0.5;
  const out = [];
  let t0 = 0;
  lines.forEach((sec) => {
    const n = Math.max(2, Math.round(sec * fps));
    for (let k = 0; k < n; k += 1) {
      let x = -amp / 2 + (amp * k) / (n - 1) + rnd() * 2 * jitter;
      if (regress && k === Math.floor(n / 2)) x -= amp * 0.15; // 行の途中の小さな読み返し
      out.push({ t: t0 + (k * 1000) / fps, x });
    }
    t0 += sec * 1000;
  });
  return out;
}

test('行で追う: 行の終わりの左への跳びを数え、行の途中の小さな読み返しとぶれは数えない', () => {
  const lines = Array.from({ length: 20 }, (_, i) => (i % 7 === 6 ? 1.2 : 3.2));
  const det = createReturns({ ...EYES.lines, drop: 0.02 });
  const hits = readingEyes(lines).map((f) => det.push(f.t, f.x)).filter((t) => t != null);
  assert.equal(hits.length, 19, `${hits.length}`);
  // 戻りの時刻は、行の変わり目の近く(1コマ以内)
  let edge = 0;
  const edges = lines.slice(0, -1).map((s) => (edge += s * 1000));
  for (const h of hits) assert.ok(edges.some((e) => Math.abs(h - e) <= 200), `${h}`);
  // 動かない目(ぶれだけ)からは数えない
  const still = createReturns({ ...EYES.lines, drop: 0.02 });
  const none = readingEyes([60], { amp: 0, regress: false }).map((f) => still.push(f.t, f.x)).filter((t) => t != null);
  assert.equal(none.length, 0);
});

test('行で追う: 直近のページで拾った戻りが行の数より少なければしきい値を下げ、多ければ上げる(既定の 0.5〜2 倍)', () => {
  const r = (n) => n / 19; // 字のある行 20 本のページで n 回拾った
  assert.ok(tuneReturns(1, [r(12), r(13)]).scale < 1);
  assert.ok(tuneReturns(1, [r(30), r(28)]).scale > 1);
  assert.equal(tuneReturns(1, [r(19), r(20)]).scale, 1);
  assert.equal(tuneReturns(1, [r(12)]).scale, 1, '1ページだけでは動かさない');
  assert.equal(tuneReturns(1, [r(12), r(19), r(20)]).scale, 1, '中央値で見る(1ページの外れでは動かさない)');
  assert.deepEqual(tuneReturns(1, [r(12), r(13)]).ratios, [], '動かしたら、前のしきい値で数えた比は捨てる');
  assert.equal(tuneReturns(1, [r(19), r(20)]).ratios.length, 2);
  assert.equal(tuneReturns(EYES.lines.tuneMin, [r(10), r(10)]).scale, EYES.lines.tuneMin);
  assert.equal(tuneReturns(EYES.lines.tuneMax, [r(40), r(40)]).scale, EYES.lines.tuneMax);
});

test('行で追う: 合わせ直しの材料は、ふだんの速さで読み、戻りが行の半分以上あったページだけ', () => {
  const page = { found: 18, lines: 20, chars: 520, secs: 65 }; // 8 字/秒
  close(tuneSample({ ...page, usual: 8 }), 18 / 19);
  close(tuneSample({ ...page, usual: null }), 18 / 19, 1e-9);
  assert.equal(tuneSample({ ...page, lines: 3 }), null, '行が少ない');
  assert.equal(tuneSample({ ...page, found: 6, usual: 8 }), null, '眺めているだけ・うとうと(戻りが行の半分未満)');
  assert.equal(tuneSample({ ...page, secs: 200, usual: 8 }), null, 'ふだんよりずっと遅い');
  assert.equal(tuneSample({ ...page, secs: 20, usual: 8 }), null, 'ふだんよりずっと速い(流し読み)');
  // ふつうのページのあとに、眺めているだけのページが続いても、しきい値は下がらない
  let scale = 1;
  let ratios = [];
  for (const found of [19, 18, 3, 2, 4, 1]) {
    const x = tuneSample({ ...page, found, usual: 8 });
    if (x != null) ({ scale, ratios } = tuneReturns(scale, [...ratios, x]));
  }
  assert.equal(scale, 1);
});

test('行で追う: 戻りと行の字数で何行目かを追う。戻りを見落としても、余計な戻りがあっても、ずれ続けない', () => {
  const perLine = 26;
  const widths = Array.from({ length: 20 }, (_, i) => (i === 7 ? 6 : i === 8 ? 0 : 26)); // 段落の終わりの短い行と空行
  const rows = widths.map((w, i) => ({ w, i })).filter((r) => r.w > 0);
  // readSpeed(字/秒)で読む人を、speed(字/秒)を「ふだん」と思って追う。miss: 戻りが見えない行の番号、extra: 余計な戻りの時刻
  const run = (speed, readSpeed, { miss = [], extra = [] } = {}) => {
    const tr = createLineTracker(widths, { perLine, speed });
    let t = 0;
    const spans = rows.map((r) => ({ ...r, from: t, to: (t += (r.w / readSpeed) * 1000) }));
    const errs = [];
    for (let ms = 167; ms < t; ms += 167) {
      const k = spans.findIndex((s) => ms >= s.from && ms < s.to);
      const real = spans[k].i + (ms - spans[k].from) / (spans[k].to - spans[k].from);
      const ret = (k > 0 && spans[k].from > ms - 167 && !miss.includes(k)) || extra.some((e) => e > ms - 167 && e <= ms);
      errs.push(Math.abs(tr.push(ms, ret, false).line - real));
    }
    return { in1: errs.filter((e) => e <= 1).length / errs.length, max: Math.max(...errs), end: tr.value.line };
  };
  const plain = run(8, 8);
  assert.ok(plain.in1 > 0.9, `${plain.in1}`);
  assert.ok(plain.end > 18.5, `${plain.end}`);
  const slow = run(8, 8 / 1.4);
  assert.ok(slow.in1 > 0.8, `ふつうより 1.4 倍ゆっくり: ${slow.in1}`);
  // 余計な戻りは吸い込む。見落とすと、その先は1行ほど遅れたまま進むことがある(取り戻す手がかりが無い)が、2行は離れない
  const extra = run(8, 8, { extra: [15_000] });
  assert.ok(extra.in1 > 0.9, `余計な戻り1つ: ${extra.in1}`);
  const missed = run(8, 8, { miss: [3, 11], extra: [15_000] });
  assert.ok(missed.max < 2, `見落とし2つ・余計1つ: いちばん離れて ${missed.max}`);
  assert.ok(missed.end > 18, `${missed.end}`);
  // 時間だけ(戻りが一つも来ない)でも進む。画面から外れている間は止まる
  const tr = createLineTracker(widths, { perLine, speed: 8 });
  const a = tr.push(10_000, false, false).line;
  const b = tr.push(30_000, false, true).line;
  assert.ok(a > 1, `${a}`);
  close(a, b, 1e-9);
});
