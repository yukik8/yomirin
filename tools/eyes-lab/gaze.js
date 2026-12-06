// 視線のモデル BlazeGaze を、目の実験室で試す(#6)。拡張には入れない。
//
// BlazeGaze は WebEyeTrack(RedForestAI/WebEyeTrack・コードは MIT。arXiv 2508.19544)の小さな CNN(670KB)。
// 両目の帯の画像(512×128)・頭の向き・顔の位置(cm)から、画面の上の視線の点(−0.5〜0.5)を出す。
// 重みのライセンスは書かれていない(学習に使ったと書かれている GazeCapture は研究用に限る)ので、
// 重みは repo に置かず、jsDelivr から読む。拡張(#7)に入れるなら、先に作者へ確かめる。
//
// WebEyeTrack は9点を見る較正で、この点を画面に合わせる。実験室では較正しない。点の x・y を数字として
// signals.js のリッジ回帰に入れ(組 gaze / eyes_gaze)、ほかの数字と同じく時間の教師で当てはめる。
//
// 前処理は WebEyeTrack の js/src/utils/mathUtils.ts(コミット 75fbd2f)を、ml-matrix を使わずに写したもの。
// ただし顔の変換行列は、Python 版(学習した側)と同じく、回転が左上 3×3・平行移動が4列目になるよう読む
// (JS 版は data を行優先とみなすが、列優先で来ることがある。signals.js の headPose と同じ見分け方)。

import { solve } from './signals.js';

const TFJS = 'https://cdn.jsdelivr.net/npm/@tensorflow/tfjs@4.22.0/dist/tf.min.js';
const WEIGHTS = 'https://cdn.jsdelivr.net/gh/RedForestAI/WebEyeTrack@75fbd2f5f784f2eb3a39675a8dcbf1b01c697f1c/js/examples/minimal-example/public/web/model.json';

const PATCH_W = 512;
const PATCH_H = 128;
const FACE = 512; //             顔をまっすぐに直した正方形の一辺
const IRIS_CM = 1.2; //          虹彩の幅の平均(顔の幅を cm にする)
const FOV_DEG = 60; //           カメラの縦の画角の仮定
const EAR_CLOSED = 0.2; //       これ未満の目の縦横比は閉じ(WebEyeTrack と同じ。点は出さない)

// ---- 行列の小道具 -------------------------------------------------------------

// 4点の対応から射影変換(h33 = 1 として 8元の連立方程式)
export function homography(src, dst) {
  const A = [];
  const b = [];
  for (let i = 0; i < 4; i += 1) {
    const [x, y] = src[i];
    const [u, v] = dst[i];
    A.push([x, y, 1, 0, 0, 0, -x * u, -y * u]);
    b.push(u);
    A.push([0, 0, 0, x, y, 1, -x * v, -y * v]);
    b.push(v);
  }
  const h = solve(A, b);
  return h && [[h[0], h[1], h[2]], [h[3], h[4], h[5]], [h[6], h[7], 1]];
}

export function applyH(H, [x, y]) {
  const d = H[2][0] * x + H[2][1] * y + H[2][2];
  return [(H[0][0] * x + H[0][1] * y + H[0][2]) / d, (H[1][0] * x + H[1][1] * y + H[1][2]) / d];
}

function invert(M) {
  const n = M.length;
  const cols = Array.from({ length: n }, (_, j) => solve(M, M.map((_, i) => (i === j ? 1 : 0))));
  return M.map((_, i) => cols.map((c) => c[i]));
}

const mul = (A, B) => A.map((r) => B[0].map((_, j) => r.reduce((a, v, k) => a + v * B[k][j], 0)));
const mv = (M, v) => M.map((r) => r.reduce((a, x, k) => a + x * v[k], 0));
const T = (M) => M[0].map((_, j) => M.map((r) => r[j]));
const dist = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1], (a[2] ?? 0) - (b[2] ?? 0));

// 顔の変換行列(4×4 の data)→ 回転と平行移動。列優先か行優先かは、z の平行移動(数十 cm)の位置で見分ける
export function rtOf(d) {
  const col = Math.abs(d[14]) >= Math.abs(d[11]);
  const at = (r, c) => (col ? d[c * 4 + r] : d[r * 4 + c]);
  return { R: [0, 1, 2].map((r) => [0, 1, 2].map((c) => at(r, c))), t: [at(0, 3), at(1, 3), at(2, 3)] };
}

function eulerOf(R) {
  return [Math.asin(-R[2][0]), Math.atan2(R[2][1], R[2][2]), Math.atan2(R[1][0], R[0][0])]; // pitch, yaw, roll
}

function rotation(pitch, yaw, roll) {
  const [cp, sp, cy, sy, cr, sr] = [Math.cos(pitch), Math.sin(pitch), Math.cos(yaw), Math.sin(yaw), Math.cos(roll), Math.sin(roll)];
  const Rx = [[1, 0, 0], [0, cp, -sp], [0, sp, cp]];
  const Ry = [[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]];
  const Rz = [[cr, -sr, 0], [sr, cr, 0], [0, 0, 1]];
  return mul(mul(Rz, Ry), Rx);
}

// ---- 入力の3つ -----------------------------------------------------------------

// 頭の向きの単位ベクトル(WebEyeTrack の getHeadVector)
export function headVector(R) {
  const [pitch, yaw, roll] = eulerOf(R);
  const [p, y, r] = [-yaw, pitch, roll];
  const v = [Math.cos(p) * Math.sin(y), Math.sin(p), -Math.cos(p) * Math.cos(y)];
  return [Math.cos(r) * v[0] - Math.sin(r) * v[1], Math.sin(r) * v[0] + Math.cos(r) * v[1], v[2]];
}

// 顔の幅(cm): 虹彩の幅を 1.2cm として、顔の幅(356 と 127)との比から
export function faceWidthCm(px) {
  const iris = (dist(px[476], px[474]) + dist(px[471], px[469])) / 2;
  return IRIS_CM / (iris / dist(px[356], px[127]));
}

// 両目の帯の画像(RGBA・512×128)。顔の4点(103・150・379・332)を外へ広げて正方形にまっすぐ直し、
// 151 から 195 までの高さを切り出して 512×128 に伸ばす。どちらも最近傍(WebEyeTrack と同じ)
export function eyePatch(src, w, h, px) {
  const c = px[4];
  const pad = ([x, y]) => [x + (x - c[0]) * 0.4, y + (y - c[1]) * 0.2];
  const H = homography([px[103], px[150], px[379], px[332]].map(pad), [[0, 0], [0, FACE], [FACE, FACE], [FACE, 0]]);
  if (!H) return null;
  const Hi = invert(H);
  const top = Math.round(applyH(H, px[151])[1]);
  const ch = Math.round(applyH(H, px[195])[1] - applyH(H, px[151])[1]);
  if (!(ch > 0)) return null;
  const out = new Uint8ClampedArray(PATCH_W * PATCH_H * 4);
  for (let v = 0; v < PATCH_H; v += 1) {
    const wy = top + Math.floor((v * ch) / PATCH_H);
    if (wy < 0 || wy >= FACE) continue;
    for (let u = 0; u < PATCH_W; u += 1) {
      const d0 = Hi[2][0] * u + Hi[2][1] * wy + Hi[2][2];
      const ix = Math.floor((Hi[0][0] * u + Hi[0][1] * wy + Hi[0][2]) / d0);
      const iy = Math.floor((Hi[1][0] * u + Hi[1][1] * wy + Hi[1][2]) / d0);
      if (ix < 0 || iy < 0 || ix >= w || iy >= h) continue;
      const s = (iy * w + ix) * 4;
      const d = (v * PATCH_W + u) * 4;
      out[d] = src[s];
      out[d + 1] = src[s + 1];
      out[d + 2] = src[s + 2];
      out[d + 3] = src[s + 3];
    }
  }
  return out;
}

// 顔の位置(cm・カメラから見た両目の真ん中)。WebEyeTrack の faceReconstruction + computeFaceOrigin3D
export function faceOrigin(uv, R, w, h, widthCm, z0 = 60) {
  const f = 1 / Math.tan(((FOV_DEG / 2) * Math.PI) / 180);
  const [near, far] = [1, 10_000];
  const P = [[f / (w / h), 0, 0, 0], [0, f, 0, 0], [0, 0, (near + far) / (near - far), -1], [0, 0, (2 * far * near) / (near - far), 0]];
  const Pi = invert(P);
  const K = [[w, 0, w / 2], [0, w, h / 2], [0, 0, 1]];
  // 1. 画像の点 → 奥行き z0 の面の上の点(鼻を原点に、顔の幅を cm に)
  const rel = uv.map(([u, v]) => {
    const q = mv(Pi, [2 * u - 1, 1 - 2 * v, -1, 1]);
    return [-q[0] / q[3], q[1] / q[3], z0];
  });
  const nose = rel[4];
  const centered = rel.map(([x, y, z]) => [-(x - nose[0]), -(y - nose[1]), z - nose[2]]);
  const k = widthCm / dist(centered[356], centered[127]);
  const normalized = centered.map((p) => p.map((v) => v * k));
  // 2. 顔の回転を外す(pitch と yaw を入れ替えて向きを直す)
  const [pitch, yaw, roll] = eulerOf(R);
  const Rf = rotation(-yaw, pitch, roll);
  const canonical = normalized.map((p) => mv(T(Rf), p));
  const s = [0, 1, 2].map((j) => Math.hypot(R[0][j], R[1][j], R[2][j])).reduce((a, b) => a + b) / 3;
  const Rs = Rf.map((r) => r.map((v) => v / s));
  // 3. 鼻が写った所に合うよう平行移動し、奥行きを詰める
  const at = (p, t) => mv(Rs, p).map((v, i) => v + t[i]);
  const proj = (p) => {
    const q = mv(K, p);
    return [Math.round(q[0] / q[2]), Math.round(q[1] / q[2])];
  };
  const seen = uv.map(([u, v]) => [u * w, v * h]);
  const t = [0, 0, z0];
  const n2 = proj(at(canonical[4], t));
  t[0] += ((seen[4][0] - n2[0]) * z0) / w;
  t[1] += ((seen[4][1] - n2[1]) * z0) / w;
  const [tx0, ty0] = t;
  const mid = seen.reduce((a, p) => [a[0] + p[0] / seen.length, a[1] + p[1] / seen.length], [0, 0]);
  for (let i = 0; i < 10; i += 1) {
    let total = 0;
    canonical.forEach((p, j) => {
      const q = proj(at(p, t));
      const d = [seen[j][0] - q[0], seen[j][1] - q[1]];
      const c = [mid[0] - q[0], mid[1] - q[1]];
      total += (d[0] * c[0] + d[1] * c[1] < 0 ? -1 : 1) * Math.hypot(d[0], d[1]);
    });
    const z = t[2] + Math.max(-5, Math.min(5, 0.1 * (total / canonical.length)));
    if (Math.abs(z - t[2]) < 0.25) break;
    t[0] = (tx0 * z) / z0;
    t[1] = (ty0 * z) / z0;
    t[2] = z;
  }
  const eye = (a, b) => at(canonical[a], t).map((v, i) => (v + at(canonical[b], t)[i]) / 2);
  const L = eye(362, 263);
  const Rr = eye(33, 133);
  return [0, 1, 2].map((i) => (L[i] + Rr[i]) / 2);
}

// 目の縦横比(EAR)。WebEyeTrack は、どちらかが 0.2 未満なら閉じとして点を出さない
export function earOf(uv, side) {
  const ids = side === 'left' ? [362, 385, 387, 263, 373, 380] : [133, 158, 160, 33, 144, 153];
  const [p1, p2, p3, p4, p5, p6] = ids.map((i) => uv[i]);
  return (dist(p2, p6) + dist(p3, p5)) / (2 * dist(p1, p4));
}

// ---- モデル ---------------------------------------------------------------------

function loadScript(src) {
  return new Promise((ok, ng) => {
    const s = document.createElement('script');
    s.src = src;
    s.onload = ok;
    s.onerror = () => ng(new Error(`読めませんでした: ${src}`));
    document.head.append(s);
  });
}

export function createGaze() {
  let tf = null;
  let model = null;
  let widthCm = null;
  let z0 = 60;
  const canvas = document.createElement('canvas');
  const ctx = canvas.getContext('2d', { willReadFrequently: true });
  return {
    get ready() {
      return !!model;
    },
    get backend() {
      return tf?.getBackend?.() ?? '';
    },
    async load() {
      if (!globalThis.tf) await loadScript(TFJS);
      tf = globalThis.tf;
      await tf.ready();
      model = await tf.loadLayersModel(WEIGHTS);
      // 1回目は遅い(シェーダを作る)ので、空の入力で一度回しておく
      tf.tidy(() => model.predict([tf.zeros([1, PATCH_H, PATCH_W, 3]), tf.zeros([1, 3]), tf.tensor2d([[0, 0, 60]])]));
    },
    // 顔が変わったら(カメラを始め直したら)顔の幅を測り直す
    reset() {
      widthCm = null;
      z0 = 60;
    },
    // 1コマ → { pogX, pogY, ms }。顔が無い・目を閉じている・計算できないときは null
    run(video, res) {
      const lm = res?.faceLandmarks?.[0];
      const m = res?.facialTransformationMatrixes?.[0]?.data;
      if (!model || !lm || lm.length < 478 || !m || m.length < 16) return null;
      const a = performance.now();
      const w = video.videoWidth;
      const h = video.videoHeight;
      const uv = lm.map((l) => [l.x, l.y]);
      if (earOf(uv, 'left') < EAR_CLOSED || earOf(uv, 'right') < EAR_CLOSED) return null;
      if (canvas.width !== w || canvas.height !== h) Object.assign(canvas, { width: w, height: h });
      ctx.drawImage(video, 0, 0, w, h);
      const px = lm.map((l) => [Math.floor(l.x * w), Math.floor(l.y * h)]);
      const patch = eyePatch(ctx.getImageData(0, 0, w, h).data, w, h, px);
      if (!patch) return null;
      const { R } = rtOf(m);
      widthCm ??= faceWidthCm(px);
      const origin = faceOrigin(uv, R, w, h, widthCm, z0);
      if (!origin.every(Number.isFinite)) return null;
      z0 = origin[2] > 20 && origin[2] < 200 ? origin[2] : 60;
      const head = headVector(R);
      const out = tf.tidy(() => {
        const img = tf.browser.fromPixels(new ImageData(patch, PATCH_W, PATCH_H)).toFloat().div(255).expandDims(0);
        const y = model.predict([img, tf.tensor2d([head]), tf.tensor2d([origin])]);
        return Array.isArray(y) ? y[0] : y;
      });
      const [pogX, pogY] = out.dataSync();
      out.dispose();
      return Number.isFinite(pogX) && Number.isFinite(pogY) ? { pogX, pogY, ms: performance.now() - a } : null;
    },
  };
}
