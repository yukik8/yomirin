// 目の実験室(#6)の計算。カメラにも画面にも触らない。
//
// - frameOf: Face Landmarker の1コマの答え → 数字(まぶた・視線・頭の向き・虹彩の位置)
// - createTracker: 1コマずつ数字を受け、閉じ・あくび・こっくり・画面にあるか・うとうとを追い、
//   1秒ごとに #6 の信号(rs_eyes)の行を出す
// - ページの読み進み(#8): めくりの時刻を教師にしたリッジ回帰・門・ページを一つ抜いた検証
// - createFollower: 時間(ふだんの速さで進む)と目(リッジの推定)を合わせて、ページのどこにいるかを追う
// - createReturns・createLineTracker: 行末の戻り(虹彩の横の跳び)と行ごとの字数で、何行目かを追う(行で追う)
//
// 閾値は #6 の「測る信号」に置いた仮の値。この実験室で測って決め、#7 がそのまま拡張へ移す。

export const EYES = {
  // 閉じ: まぶたの開き(座標で測った上下の幅)が、ふだんのこれ未満。画面に向いているコマだけで見る
  // (手元やスマホを見下ろしてまぶたが下がったのを、閉じと数えない)。
  // blendshape の eyeBlink は、ほぼ閉じていても 0.6〜0.7 で止まり、閉じると eyeLookDown も一緒に上がる。
  // そのため「eyeBlink > 0.5、下を見ているときは 0.7」では、まばたきの多くと、眠いふりの半分閉じを
  // 取りこぼした(#6 の2回の記録で、開きが半分未満の塊 101 のうち、閉じと数えたのは 5)。
  // 下の行を読むときの開きは、ふだんの 0.75〜0.85 で、0.5 までは下がらない
  closedLid: 0.5,
  closed: 0.5, //               ふだんの開きが取れるまで(最初の10コマ)は、補正した eyeBlink がこれを超えたら閉じ
  baselineMs: 120_000, //       最初の2分で「開いているときの中央値」を取る
  blinkMs: 400, //              これ未満の閉じはまばたき(数えるだけ)。以上は長い閉じ
  yawn: { jaw: 0.5, ms: 1500 },
  nod: { deg: 15, ms: 1000, back: 5 }, // 1秒以内に15°以上下がり、1秒以内に5°の差まで戻る
  screen: { yaw: 25, pitchDown: -30, pitchUp: 20, gazeSide: 0.6 },
  awayMs: 500, //               画面から外れたのがこれだけ続いたら away
  backMs: 300, //               戻ったのがこれだけ続いたら back
  windowMs: 60_000, //          perclos と長い閉じ・あくびを数える窓
  drowsy: { perclos: 0.15, holdMs: 60_000, longClosures: 2, yawnPerclos: 0.08, offMs: 90_000, lockMs: 20_000 },
  // 頭の向きの pitch の符号。下を向くと負になる向きにそろえる(実験室で下を向いて確かめ、逆なら -1)
  pitchSign: 1,
  progress: {
    // 使えるページがこれだけたまってから推定を始める。12/05〜12/06 の3回で、1ページだけで当てはめた式は
    // 行のずれの中央 2.2〜2.3 行、4ページで 1.7〜2.2 行。待つ間は帯が出ないので、1ページで始めて読むほど直す
    // (4 から 1 にした。外れていれば門が帯を薄くする)
    minPages: 1,
    minPageMs: 3000,
    maxPageMs: 600_000,
    maxAwayMs: 2000, //         ページの途中で画面から外れていた時間がこれを超えたら教師にしない
    ridge: 0.05, //             標準化した特徴に掛けるリッジの強さ
    smoothMs: 1000, //          推定は直近1秒の中央値
    gatePages: 3, //            門: 直近3ページで
    gateEnd: 0.7, //            めくる直前の推定が 0.7 を超えていた割合が
    gatePass: 2 / 3, //         2/3 以上なら使う
    endMs: 1500, //             「めくる直前」= めくる前の 1.5 秒
    // まぶたの開きがふだんの closedLid 未満のコマ(まばたき中)は、虹彩の位置が狂うので使わない
    // 教師にしないコマ: 目の数字のどれかが、ふだん(教師にするページ全部のコマの中央値)から、
    // 散らばり(MAD × 1.4826。最低 outlierFloor)の outlierK 倍より離れている(右の欄・上・手元を見た、など)。
    // 12/03 のなぞり4ページで、時間の教師で当てはめたとき、目だけの上1/3・下1/3 が 60% → 79%。
    // ふだんは、その日の記録から取る(11/27 の範囲だと、12/03 のコマは 589 のうち 7 しか残らなかった)
    outlierK: 3,
    outlierFloor: 0.01,
    // 前の回から持ち越す式(pastOf): 新しい回から、合わせてこのページ数になるまで(場所・明るさ・座り方が
    // 少しずつ変わるので、古い回は落とす)
    keepPages: 60,
  },
  // 時間と目を合わせる(カルマンフィルタ。位置と速さの2つを追う)。単位はページ(0〜1)と秒
  follow: {
    startSd: 0.03, //           めくった直後の位置のばらつき
    speedSpread: 0.3, //        ページごとの読む速さのばらつき(ふだんの速さに対して)
    posNoise: 0.03, //          位置の揺れ(1秒あたり。行を戻る・考えて止まる)
    speedNoise: 0.1, //         速さの揺れ(ふだんの速さに対して、1秒あたり)
    // 目の推定の誤差は数秒続く(頭が少し動くと、しばらく同じ向きにずれる)。この長さの間のコマは
    // 1コマぶんの証拠として数える(6fps なら1コマの誤差を15倍に見る)。時間の教師では決められないので、
    // 速さを揺らしてなぞったページ(正解が時間に比例しない)で合わせ直す
    measCorrMs: 2500,
    // 目の推定が、いまの位置から確からしさ(√(位置のばらつき + 当てはめの残差))の gate 倍より離れていたら、
    // そのコマの目は使わない(よそを見ている)。続けて gateMs ぶん捨てたら、見失ったとみなして受け入れる
    gate: 2,
    gateMs: 3000,
    // 帯の薄い幅 = 位置のばらつき(sd)× bandScale。12/03 のなぞりで、±1σ に正解が入ったのは 42%(68% のはず)。
    // ×2 で 72%
    bandScale: 2,
  },
  // 行で追う(2026-12-05)。何行目の、その行に入って何秒目かを確率で持つ。行を読み終える時間は字数 ÷ 読む速さ
  // (ページごとの倍率は muls から選ぶ)で見積もり、行末の戻りが来たら次の行へ進んだ証拠にする。
  // 12/05 のなぞり20ページ(正解あり)で、正解が ±1行に入ったのは 85%・66%(時間と目を合わせた推定は 45%・37%)。
  // ふつうに読んだ8ページでは、めくる直前に「終わりまで あと 1.9 行」(中央。最後の行の途中なら 0.5)。
  // 目の縦の推定は足しても良くならなかった。戻りを見落とすと、その先は1行ほど遅れたまま進むことがある。
  // 使う人は較正もなぞりもしない: 速さも戻りの拾い方も、ふつうに読んでめくるたびに合わせる
  lines: {
    // 戻り: 虹彩の横(画面の向きにそろえる。-(irisRX + irisLX)/2 は右を見ると増える)が、win コマのうちに drop 以上
    // 左へ跳んだ(横書きで行の終わりから次の行の頭へ)。前の戻りから gapMs は数えない。
    // 跳ぶ前は直近 midMs の真ん中(中央値)より右、跳んだ先は左(行の途中の小さな読み返しを数えない)。
    // ふつうの読みの跳びは、なぞるときより小さい(drop 0.02 では 20 行のページで 8〜18 回しか拾えず、0.01 で 17〜21 回)
    drop: 0.01,
    win: 3,
    gapMs: 800,
    midMs: 10_000,
    // 拾い方の合わせ直し: めくるたびに、直近 tuneN ページの「拾った戻り ÷ (字のある行 − 1)」の中央値が tuneLo 未満なら
    // drop を ×tuneStep の逆、tuneHi 超なら ×tuneStep(既定の tuneMin〜tuneMax 倍の間)。顔が遠いと虹彩の動きは半分になる(11/27)。
    // 材料にするのは、ふだんの速さ(tuneSpeedLo〜tuneSpeedHi 倍)で読み、比が tuneRatioMin 以上のページだけ。眺めているだけ・
    // うとうと・流し読みのページで下げると、雑音を戻りと数え始め、「戻り ÷ 行」で読んでいるかを見る門(#8・#60)が効かなくなる。
    // そのかわり、顔がとても遠くて比が tuneRatioMin を割る人は合わせられない(門が閉じて時間だけに戻る)。
    // 動かしたら、それまでの比は捨てる(前のしきい値で数えたものなので)。動かすには tuneMinPages ページ要る
    tuneN: 3,
    tuneMinPages: 2,
    tuneRatioMin: 0.5,
    tuneSpeedLo: 0.5,
    tuneSpeedHi: 2,
    tuneLo: 0.85,
    tuneHi: 1.15,
    tuneStep: 1.1,
    tuneMin: 0.5,
    tuneMax: 2,
    dt: 0.2, //                 刻み(秒)
    muls: [0.6, 0.75, 0.9, 1.1, 1.35, 1.65], // このページの読む速さの倍率(ふだんに対して)の候補
    mulSd: 0.3, //              倍率の事前の散らばり(対数)
    lineSd: 0.35, //            1行の時間の散らばり(対数)
    pHit: 0.85, //              行が変わったとき戻りが見える確率(前の行が fullFrac 以上埋まっているとき。短い行ほど下げる)
    fullFrac: 0.5,
    pFalse: 0.03, //            行の途中で、戻りに見えるものが出る確率(1刻み)
    maxTicks: 80, //            1行にいる時間は 80 刻み(16 秒)まで数える
    speed: 8, //                読む速さ(字/秒)が分からないうち
  },
};

const clamp = (v, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, v));
const round = (v, d = 3) => (Number.isFinite(v) ? Math.round(v * 10 ** d) / 10 ** d : v);
export const median = (a) => {
  if (!a.length) return null;
  const s = [...a].sort((x, y) => x - y);
  const m = s.length >> 1;
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};

// ---- 1コマ → 数字 ---------------------------------------------------------

export function blendOf(categories = []) {
  const b = {};
  for (const c of categories) b[c.categoryName] = c.score;
  return b;
}

// 顔の変換行列(4×4)から頭の向き(度)。顔の正面の向き = 回転の3列目。
// 列優先か行優先かは、平行移動(z は数十 cm)がどちらの位置に入っているかで見分ける。
export function headPose(d, sign = EYES.pitchSign) {
  if (!d || d.length < 16) return null;
  const col = Math.abs(d[14]) >= Math.abs(d[11]);
  const R = (r, c) => (col ? d[c * 4 + r] : d[r * 4 + c]);
  const deg = 180 / Math.PI;
  const [fx, fy, fz] = [R(0, 2), R(1, 2), R(2, 2)];
  return {
    yaw: Math.atan2(fx, fz) * deg,
    pitch: Math.asin(clamp(fy, -1, 1)) * deg * sign,
    roll: Math.atan2(R(1, 0), R(0, 0)) * deg,
    // 頭の位置(平行移動)。Face Landmarker の決めた尺度(cm ほど・カメラの画角を決め打ち)で、z はカメラの前が負
    x: R(0, 3),
    y: R(1, 3),
    z: R(2, 3),
  };
}

// Face Landmarker の 478 点のうち、目尻・目頭・まぶた・虹彩の中心。right/left は本人から見た左右
const EYE = {
  right: { corners: [33, 133], lids: [159, 145] },
  left: { corners: [362, 263], lids: [386, 374] },
};
const IRIS = [468, 473];
const IRIS_EDGE = [[469, 471], [474, 476]]; // 虹彩の左右の縁(468・473 のまわりの4点のうち横の2点)
const CHEEK = [234, 454];
const NOSE = 1;

// 虹彩の直径(両目の平均)を画像の幅に対する割合で。点が無い・つぶれていれば null
export function irisDiameter(lm, width = 640, height = 480) {
  if (!lm || lm.length < 478) return null;
  const d = IRIS_EDGE.map(([a, b]) => Math.hypot((lm[a].x - lm[b].x) * width, (lm[a].y - lm[b].y) * height));
  const v = (d[0] + d[1]) / 2 / width;
  return v > 0 ? v : null;
}

// 虹彩の中心を、目の幅で割った目の中の位置にする。
// x: 画像の左の端 0 → 右の端 1(両目とも同じ向き)。y: 目尻と目頭を結ぶ線から画像の下向きを正。
// open: まぶたの開き(上下の幅 ÷ 目の幅)
export function irisOf(lm, width = 640, height = 480) {
  if (!lm || lm.length < 478) return null;
  const P = (i) => ({ x: lm[i].x * width, y: lm[i].y * height });
  const eyes = {};
  for (const [side, e] of Object.entries(EYE)) {
    const [a, b] = e.corners.map(P).sort((p, q) => p.x - q.x);
    const w = Math.hypot(b.x - a.x, b.y - a.y);
    if (!(w > 0)) return null;
    eyes[side] = { a, b, w, mid: { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }, up: P(e.lids[0]), down: P(e.lids[1]) };
  }
  // 虹彩の中心は近いほうの目に結ぶ(左右の呼び名の取り違えに強くする)
  const [c0, c1] = IRIS.map(P);
  const dist = (c, e) => Math.hypot(c.x - e.mid.x, c.y - e.mid.y);
  const straight = dist(c0, eyes.right) + dist(c1, eyes.left) <= dist(c1, eyes.right) + dist(c0, eyes.left);
  const [ir, il] = straight ? [c0, c1] : [c1, c0];
  const inEye = (c, e) => {
    const ux = (e.b.x - e.a.x) / e.w;
    const uy = (e.b.y - e.a.y) / e.w;
    return {
      x: ((c.x - e.a.x) * ux + (c.y - e.a.y) * uy) / e.w,
      y: ((c.x - e.mid.x) * -uy + (c.y - e.mid.y) * ux) / e.w,
      open: Math.hypot(e.down.x - e.up.x, e.down.y - e.up.y) / e.w,
    };
  };
  return { right: inEye(ir, eyes.right), left: inEye(il, eyes.left) };
}

// Face Landmarker の答え(faceLandmarks・faceBlendshapes・facialTransformationMatrixes)→ 1コマの数字
export function frameOf(result, { width = 640, height = 480, luma = null, pitchSign = EYES.pitchSign } = {}) {
  const lm = result?.faceLandmarks?.[0];
  if (!lm) return { face: false, luma };
  const b = blendOf(result.faceBlendshapes?.[0]?.categories);
  const pose = headPose(result.facialTransformationMatrixes?.[0]?.data, pitchSign);
  const iris = irisOf(lm, width, height);
  const g = (k) => b[k] ?? 0;
  return {
    face: true,
    luma,
    blink: (g('eyeBlinkLeft') + g('eyeBlinkRight')) / 2,
    lookDown: (g('eyeLookDownLeft') + g('eyeLookDownRight')) / 2,
    lookUp: (g('eyeLookUpLeft') + g('eyeLookUpRight')) / 2,
    // 本人の左へ向くと正: 左目は外、右目は内
    gazeX: (g('eyeLookOutLeft') - g('eyeLookInLeft') + (g('eyeLookInRight') - g('eyeLookOutRight'))) / 2,
    jaw: g('jawOpen'),
    yaw: pose?.yaw ?? null,
    pitch: pose?.pitch ?? null,
    roll: pose?.roll ?? null,
    irisRX: iris?.right.x ?? null,
    irisRY: iris?.right.y ?? null,
    irisLX: iris?.left.x ?? null,
    irisLY: iris?.left.y ?? null,
    openR: iris?.right.open ?? null,
    openL: iris?.left.open ?? null,
    lookDownR: g('eyeLookDownRight'),
    lookDownL: g('eyeLookDownLeft'),
    lookUpR: g('eyeLookUpRight'),
    lookUpL: g('eyeLookUpLeft'),
    lookInR: g('eyeLookInRight'),
    lookInL: g('eyeLookInLeft'),
    lookOutR: g('eyeLookOutRight'),
    lookOutL: g('eyeLookOutLeft'),
    faceWidth: Math.abs(lm[CHEEK[1]].x - lm[CHEEK[0]].x),
    // 幾何の材料(#6): 頭の位置、虹彩の直径(画像の幅に対する割合。誰でも約 1.2cm なので、距離の物差しになる)、
    // 両目の真ん中の画像の上の位置(0〜1)
    headX: pose?.x ?? null,
    headY: pose?.y ?? null,
    headZ: pose?.z ?? null,
    irisD: irisDiameter(lm, width, height),
    eyeX: (lm[IRIS[0]].x + lm[IRIS[1]].x) / 2,
    eyeY: (lm[IRIS[0]].y + lm[IRIS[1]].y) / 2,
    noseX: lm[NOSE].x,
    noseY: lm[NOSE].y,
  };
}

// 目が画面に向いているか(1コマ。ゆらぎ止めは追跡器で掛ける)
export function onScreenOf(f, C = EYES) {
  if (!f?.face || f.yaw == null || f.pitch == null) return false;
  const s = C.screen;
  return Math.abs(f.yaw) <= s.yaw && f.pitch >= s.pitchDown && f.pitch <= s.pitchUp && Math.abs(f.gazeX) < s.gazeSide;
}

// 信頼度 0〜1(仮): 顔の大きさ × 明るさ × 検出の安定さ
export function confOf(f, jitter = 0) {
  if (!f?.face) return 0;
  const size = clamp((f.faceWidth - 0.08) / 0.12);
  const light = f.luma == null ? 1 : clamp((f.luma - 40) / 50);
  const steady = 1 - clamp(jitter / 0.03);
  return size * light * steady;
}

// ---- 1コマずつ追う ---------------------------------------------------------

export function createTracker(C = EYES) {
  const s = {
    start: null,
    lastT: null,
    base: [],
    open: null,
    closedSince: null,
    longCounted: false,
    longs: [],
    jawSince: null,
    yawnCounted: false,
    yawns: [],
    win: [],
    rawOff: null,
    rawOn: null,
    away: false,
    highSince: null,
    drowsy: false,
    onAt: null,
    lowSince: null,
    pitches: [],
    dip: null,
    nose: null,
    sec: null,
    blinks: 0,
    lids: [],
    lidOpen: null,
  };
  const D = C.drowsy;

  function perclosAt(t) {
    while (s.win.length && s.win[0].t < t - C.windowMs) s.win.shift();
    let all = 0;
    let shut = 0;
    for (const w of s.win) {
      all += w.dt;
      if (w.closed) shut += w.dt;
    }
    return all > 0 ? shut / all : 0;
  }
  const recent = (list, t) => list.filter((x) => x > t - C.windowMs).length;

  function push(t, f, extra = {}) {
    const events = [];
    const rows = [];
    if (s.start == null) s.start = t;
    const dt = s.lastT == null ? 0 : Math.min(500, Math.max(0, t - s.lastT));
    s.lastT = t;
    const face = !!f?.face;

    // まぶたの基準: 最初の2分の中央値を「いつもの開き」にする(2分までは途中の中央値)
    if (face && t - s.start <= C.baselineMs) {
      s.base.push(f.blink);
      if (s.base.length >= 10) s.open = median(s.base);
    }
    const closedNorm = face ? (s.open == null ? f.blink : clamp((f.blink - s.open) / Math.max(1e-6, 1 - s.open))) : null;
    // まぶたの開き(座標で測った上下の幅)も、最初の2分の中央値を「ふだん」にする。
    // 6fps だとまばたきの瞬間の blendshape はほとんど上がりきらないが、開きの幅では見える(#6 の最初の記録)
    const lid = face && Number.isFinite(f.openR) && Number.isFinite(f.openL) ? (f.openR + f.openL) / 2 : null;
    if (lid != null && t - s.start <= C.baselineMs) {
      s.lids.push(lid);
      if (s.lids.length >= 10) s.lidOpen = median(s.lids);
    }
    const lidRatio = lid != null && s.lidOpen ? lid / s.lidOpen : null;
    const lidShut = lidRatio != null && lidRatio < C.closedLid;
    const onRaw = onScreenOf(f, C);
    const closed = face && onRaw && (lidRatio != null ? lidShut : closedNorm > C.closed);

    // 閉じの区切り: 0.4秒未満はまばたき、以上は長い閉じ(閉じている途中で数える)
    if (closed) {
      if (s.closedSince == null) s.closedSince = t;
      if (!s.longCounted && t - s.closedSince >= C.blinkMs) {
        s.longCounted = true;
        s.longs.push(t);
        events.push({ t, type: 'long_close' });
      }
    } else if (s.closedSince != null) {
      if (face && !s.longCounted) {
        s.blinks += 1;
        events.push({ t, type: 'blink', ms: t - s.closedSince });
      }
      s.closedSince = null;
      s.longCounted = false;
    }

    // あくび
    if (face && f.jaw > C.yawn.jaw) {
      if (s.jawSince == null) s.jawSince = t;
      if (!s.yawnCounted && t - s.jawSince >= C.yawn.ms) {
        s.yawnCounted = true;
        s.yawns.push(t);
        events.push({ t, type: 'yawn' });
      }
    } else {
      s.jawSince = null;
      s.yawnCounted = false;
    }

    // こっくり(数えるだけ。うとうとの判定には使わない)
    if (face && f.pitch != null) {
      s.pitches = s.pitches.filter((p) => p.t >= t - C.nod.ms);
      const top = Math.max(f.pitch, ...s.pitches.map((p) => p.v));
      s.pitches.push({ t, v: f.pitch });
      if (s.dip) {
        if (f.pitch >= s.dip.ref - C.nod.back && t - s.dip.t <= C.nod.ms) {
          events.push({ t, type: 'nod' });
          s.dip = null;
        } else if (t - s.dip.t > C.nod.ms) s.dip = null;
      } else if (f.pitch <= top - C.nod.deg) s.dip = { t, ref: top };
    }

    // perclos(画面に向いているコマだけで数える。手元やスマホを見ている間は数えない)
    if (face && onRaw) s.win.push({ t, dt, closed });
    const perclos = perclosAt(t);

    // 画面にあるか(外れて0.5秒で away、戻って0.3秒で back)
    if (onRaw) {
      s.rawOff = null;
      if (s.rawOn == null) s.rawOn = t;
      if (s.away && t - s.rawOn >= C.backMs) {
        s.away = false;
        events.push({ t, type: 'back' });
      }
    } else {
      s.rawOn = null;
      if (s.rawOff == null) s.rawOff = t;
      if (!s.away && t - s.rawOff >= C.awayMs) {
        s.away = true;
        events.push({ t, type: 'away' });
      }
    }

    // うとうと: ① perclos > 0.15 が60秒 ② 60秒に長い閉じ2回 ③ あくび+perclos > 0.08
    const high = perclos > D.perclos;
    if (high) s.highSince ??= t;
    else s.highSince = null;
    const longs = recent(s.longs, t);
    const yawned = recent(s.yawns, t) > 0 && perclos > D.yawnPerclos;
    const why = [s.highSince != null && t - s.highSince >= D.holdMs && 'perclos', longs >= D.longClosures && 'long_close', yawned && 'yawn'].filter(Boolean);
    if (!s.drowsy) {
      if (why.length) {
        s.drowsy = true;
        s.onAt = t;
        s.lowSince = null;
        events.push({ t, type: 'drowsy_on', why: why.join('+') });
      }
    } else if (t - s.onAt >= D.lockMs) {
      const low = !high && longs < D.longClosures && !yawned;
      if (!low) s.lowSince = null;
      else {
        s.lowSince ??= t;
        if (t - s.lowSince >= D.offMs) {
          s.drowsy = false;
          s.lowSince = null;
          events.push({ t, type: 'drowsy_off' });
        }
      }
    }

    // 信頼度(鼻の動きで安定さを見る)
    let jitter = 0;
    if (face) {
      if (s.nose) jitter = Math.hypot(f.noseX - s.nose.x, f.noseY - s.nose.y);
      s.nose = { x: f.noseX, y: f.noseY };
    } else s.nose = null;
    const conf = confOf(f, jitter);

    // 1秒ごとの行
    const idx = Math.floor((t - s.start) / 1000);
    if (s.sec && idx > s.sec.idx) {
      rows.push(rowOf(s.sec));
      s.sec = null;
    }
    s.sec ??= { idx, closedMs: 0, faceN: 0, n: 0, conf: 0, progress: null };
    s.sec.n += 1;
    s.sec.faceN += face ? 1 : 0;
    s.sec.closedMs += closed ? dt : 0;
    s.sec.conf += conf;
    if (extra.progress != null) s.sec.progress = extra.progress;
    s.sec.perclos = perclos;
    s.sec.drowsy = s.drowsy;
    s.sec.on = !s.away;

    return {
      now: { face, closedNorm, closed, onRaw, onScreen: !s.away, perclos, drowsy: s.drowsy, conf, open: s.open, longs, blinks: s.blinks, lidRatio, lidShut },
      events,
      rows,
    };
  }

  function rowOf(sec) {
    return {
      t: Math.round(s.start + (sec.idx + 1) * 1000),
      face: sec.faceN * 2 >= sec.n,
      on_screen: sec.on,
      progress: sec.progress == null ? null : round(sec.progress, 3),
      closed_ms: Math.round(sec.closedMs),
      perclos: round(sec.perclos, 3),
      drowsy: sec.drowsy,
      conf: round(sec.conf / sec.n, 2),
    };
  }

  return { push, state: s };
}

// ---- ページの読み進み(#8) -------------------------------------------------

// eyes(既定)は目だけ: 虹彩の位置と、blendshape の視線と、まぶたの開き。
// base は #8 に書いた6つ(虹彩の位置+頭の yaw・pitch)。plus は eyes + 頭の向き。
// 最初の記録では、頭の向きと読み進みの相関がページごとに符号まで入れ替わり(雑音)、目の数字はそろっていた
const IRIS_XY = ['irisRX', 'irisRY', 'irisLX', 'irisLY'];
const GAZE = ['lookDownR', 'lookDownL', 'lookUpR', 'lookUpL', 'lookInR', 'lookInL', 'lookOutR', 'lookOutL', 'openR', 'openL'];
// gaze は視線のモデル BlazeGaze(gaze.js)が出す画面の点 x・y だけ。eyes_gaze は eyes + その2つ
export const FEATURES = {
  eyes: [...IRIS_XY, ...GAZE],
  base: [...IRIS_XY, 'yaw', 'pitch'],
  plus: [...IRIS_XY, 'yaw', 'pitch', ...GAZE],
  gaze: ['pogX', 'pogY'],
  eyes_gaze: [...IRIS_XY, ...GAZE, 'pogX', 'pogY'],
};

export function vectorOf(f, names) {
  if (!f?.face) return null;
  const x = names.map((k) => f[k]);
  return x.every(Number.isFinite) ? x : null;
}

// 十分統計量(ページごとに持てば、ページを一つ抜いた当てはめが足し引きで済む)
export function statsOf(rows, d = rows[0]?.x.length ?? 0) {
  const st = { n: 0, d, sx: Array(d).fill(0), sy: 0, syy: 0, sxx: Array.from({ length: d }, () => Array(d).fill(0)), sxy: Array(d).fill(0) };
  for (const { x, y } of rows) {
    st.n += 1;
    st.sy += y;
    st.syy += y * y;
    for (let i = 0; i < d; i += 1) {
      st.sx[i] += x[i];
      st.sxy[i] += x[i] * y;
      for (let j = 0; j < d; j += 1) st.sxx[i][j] += x[i] * x[j];
    }
  }
  return st;
}

export function addStats(a, b, sign = 1) {
  if (!a) return b && addStats(statsOf([], b.d), b, sign);
  const d = a.d;
  return {
    n: a.n + sign * b.n,
    d,
    sx: a.sx.map((v, i) => v + sign * b.sx[i]),
    sy: a.sy + sign * b.sy,
    syy: a.syy + sign * b.syy,
    sxx: a.sxx.map((r, i) => r.map((v, j) => v + sign * b.sxx[i][j])),
    sxy: a.sxy.map((v, i) => v + sign * b.sxy[i]),
  };
}

export function solve(A, b) {
  const n = b.length;
  const M = A.map((r, i) => [...r, b[i]]);
  for (let c = 0; c < n; c += 1) {
    let p = c;
    for (let r = c + 1; r < n; r += 1) if (Math.abs(M[r][c]) > Math.abs(M[p][c])) p = r;
    if (Math.abs(M[p][c]) < 1e-12) return null;
    [M[c], M[p]] = [M[p], M[c]];
    for (let r = 0; r < n; r += 1) {
      if (r === c) continue;
      const k = M[r][c] / M[c][c];
      for (let j = c; j <= n; j += 1) M[r][j] -= k * M[c][j];
    }
  }
  return M.map((r, i) => r[n] / r[i]);
}

// 特徴を標準化してからのリッジ回帰。返すのは元の尺度の w と b
export function fitRidge(st, lambda = EYES.progress.ridge) {
  if (!st || st.n < st.d + 2) return null;
  const { n, d } = st;
  const mu = st.sx.map((v) => v / n);
  const my = st.sy / n;
  const cov = st.sxx.map((r, i) => r.map((v, j) => v / n - mu[i] * mu[j]));
  const sd = cov.map((r, i) => (r[i] > 1e-12 ? Math.sqrt(r[i]) : 1));
  const cxy = st.sxy.map((v, i) => v / n - mu[i] * my);
  const A = cov.map((r, i) => r.map((v, j) => v / (sd[i] * sd[j]) + (i === j ? lambda : 0)));
  const ws = solve(
    A,
    cxy.map((v, i) => v / sd[i]),
  );
  if (!ws) return null;
  const w = ws.map((v, i) => v / sd[i]);
  const b = my - w.reduce((acc, v, i) => acc + v * mu[i], 0);
  // 当てはめた式の残差の2乗平均(Σ(y − b − w·x)² を統計量から)
  let sse = st.syy - 2 * b * st.sy + n * b * b;
  for (let i = 0; i < d; i += 1) {
    sse += -2 * w[i] * st.sxy[i] + 2 * b * w[i] * st.sx[i];
    for (let j = 0; j < d; j += 1) sse += w[i] * w[j] * st.sxx[i][j];
  }
  return { w, b, n, r2: Math.max(1e-4, sse / n) };
}

export const predict = (m, x) => m.b + m.w.reduce((acc, v, i) => acc + v * x[i], 0);

// 直近 ms の中央値(後ろ向きだけ。読んでいる最中に使えるのと同じ形)
export function smooth(times, values, ms = EYES.progress.smoothMs) {
  const out = [];
  let lo = 0;
  for (let i = 0; i < values.length; i += 1) {
    while (times[lo] < times[i] - ms) lo += 1;
    out.push(median(values.slice(lo, i + 1).filter(Number.isFinite)));
  }
  return out;
}

// page = { start, end, guided, skip, awayMs, fill, frames: [{ t, on, x: { base, plus }, truth? }] }
//   skip: 途中から読み始めた・戻った・読み直したページ(教師にしない)
//   fill: ページのうち字がある所の割合(章の終わりの短いページは、読み終えても下まで行かない)
export function usable(page, P = EYES.progress) {
  if (page.guided || page.skip || page.end == null) return false;
  const ms = page.end - page.start;
  return ms >= P.minPageMs && ms <= P.maxPageMs && (page.awayMs ?? 0) <= P.maxAwayMs;
}

// ふだんの速さ(1ページを読み切る速さ・ページ/秒)。使えるページの「字のある所 ÷ 時間」の中央値
export function speedOf(pages, P = EYES.progress) {
  const v = pages.filter((p) => usable(p, P)).map((p) => (p.fill ?? 1) / ((p.end - p.start) / 1000));
  return median(v);
}

// 時間の教師: ページの中を同じ速さで読んだとみなす
export const teacherOf = (page, t) => clamp((t - page.start) / (page.end - page.start)) * (page.fill ?? 1);

// ふだんの範囲: 教師にするページ全部のコマで、数字ごとの中央値と散らばり(MAD × 1.4826。最低 outlierFloor)
export function rangeOf(pages, set = 'eyes', P = EYES.progress) {
  const xs = pages.flatMap((p) => p.frames.filter((f) => f.on && f.x?.[set]).map((f) => f.x[set]));
  if (!xs.length) return null;
  return xs[0].map((_, j) => {
    const v = xs.map((x) => x[j]);
    const m = median(v);
    return { m, s: Math.max(P.outlierFloor, 1.4826 * median(v.map((a) => Math.abs(a - m)))) };
  });
}

// ふだんの範囲の外(どれかの数字が、中央値から散らばりの outlierK 倍より離れている)
export const outside = (range, x, P = EYES.progress) => !!range && x.some((v, j) => Math.abs(v - range[j].m) > P.outlierK * range[j].s);

export function pageStats(page, set, range = null, P = EYES.progress) {
  const rows = page.frames.filter((f) => f.on && f.x?.[set] && !outside(range, f.x[set], P)).map((f) => ({ x: f.x[set], y: teacherOf(page, f.t) }));
  return rows.length ? statsOf(rows) : null;
}

// 当てはめ。ふだんの範囲の外のコマは教師にしない。返す式に、捨てたコマの割合(dropped)を付ける。
// past(pastOf の返り)があれば、前の回の統計量に足して当てはめる。そのときは、この回のページが
// minPages に満たなくても(0 でも)式を返す。past: 前の回から持ち越したページ数
export function fitProgress(pages, set = 'eyes', P = EYES.progress, past = null) {
  const use = pages.filter((p) => usable(p, P));
  if (use.length < P.minPages && !past?.st) return null;
  const range = rangeOf(use, set, P);
  let st = past?.st ?? null;
  for (const p of use) {
    const s = pageStats(p, set, range, P);
    if (s) st = addStats(st, s);
  }
  const m = fitRidge(st, P.ridge);
  if (!m) return null;
  const all = use.reduce((a, p) => a + p.frames.filter((f) => f.on && f.x?.[set]).length, 0);
  const own = m.n - (past?.st?.n ?? 0);
  return { ...m, dropped: all ? 1 - own / all : 0, past: past?.pages ?? 0 };
}

// ---- 前の回から持ち越す ------------------------------------------------------
//
// 同じ場所・同じカメラで読むなら、前の回のページで当てはめた式が、この回の1ページ目から使える。
// 12/05 の録画で、その回より前の回だけの式(eyes_gaze)は、なぞった位置との差の中央が 1.6〜2.0 行・
// ±2 行に 51〜61%・±5 行に 92〜93%(その回の中のなぞりで当てはめた式は 1.4〜1.5 行)。
// 持つのは回ごとの十分統計量だけ(コマも映像も持たない)。教師は、ふつうに読んだページは時間
// (fitProgress と同じ)、なぞったページはなぞった位置。この回の式には、この回のなぞりは入れない
// (evaluate のなぞりの比べが、当てはめに使ったページで比べることにならないように)。次の回からは入る

const guidedOk = (p, P) => p.guided && p.end != null && p.end - p.start >= P.minPageMs && (p.awayMs ?? 0) <= P.maxAwayMs;

// 1回ぶんの統計量 { st, pages }。使えるページが無ければ null
export function sessionStats(pages, set = 'eyes', P = EYES.progress) {
  const nat = pages.filter((p) => usable(p, P));
  const gd = pages.filter((p) => guidedOk(p, P));
  const range = rangeOf([...nat, ...gd], set, P);
  let st = null;
  let n = 0;
  for (const p of nat) {
    const s = pageStats(p, set, range, P);
    if (s) [st, n] = [addStats(st, s), n + 1];
  }
  for (const p of gd) {
    const rows = p.frames.filter((f) => f.on && f.x?.[set] && f.truth != null && !outside(range, f.x[set], P)).map((f) => ({ x: f.x[set], y: f.truth }));
    if (rows.length) [st, n] = [addStats(st, statsOf(rows)), n + 1];
  }
  return st ? { st, pages: n } : null;
}

// 前の回の統計量を、新しい回から keepPages ページぶんまで足す。sessions: [{ id, at, sets: { [set]: { st, pages } } }]。
// skip: この回(まだ読んでいる回を、前の回として数えない)
export function pastOf(sessions, set = 'eyes', P = EYES.progress, skip = null) {
  let st = null;
  let pages = 0;
  let n = 0;
  for (const s of [...sessions].sort((a, b) => b.at - a.at)) {
    const v = s.sets?.[set];
    if (s.id === skip || !v?.st || pages >= P.keepPages) continue;
    [st, pages, n] = [addStats(st, v.st), pages + v.pages, n + 1];
  }
  return st ? { st, pages, sessions: n } : null;
}

// 覚えておく回を、新しい回から keepPages ページぶんまでに切る(keep の回は残す)
export function pruneSessions(sessions, P = EYES.progress, keep = null) {
  let pages = 0;
  return [...sessions]
    .sort((a, b) => b.at - a.at)
    .filter((s) => {
      const ok = s.id === keep || pages < P.keepPages;
      if (ok) pages += Math.max(0, ...Object.values(s.sets ?? {}).map((v) => v?.pages ?? 0));
      return ok;
    });
}

// ページの各コマの推定(直近1秒の中央値・0〜1 に切る)と、比べる正解(なぞったページは truth、ほかは時間の教師)
export function predictPage(model, page, set = 'eyes', P = EYES.progress) {
  const fr = page.frames.filter((f) => f.on && f.x?.[set]);
  const est = smooth(
    fr.map((f) => f.t),
    fr.map((f) => clamp(predict(model, f.x[set]))),
    P.smoothMs,
  );
  return fr.map((f, i) => ({ t: f.t, est: est[i], y: page.guided ? f.truth : page.end != null ? teacherOf(page, f.t) : null }));
}

// ---- 時間と目を合わせて追う ------------------------------------------------
//
// 位置 x(0〜1)と速さ v(ページ/秒)を追う。めくると x=0・v=ふだんの速さから始め、
// 時間が経つと v で進み(画面から外れている間は止まる)、目の推定 z が来るたびに x と v を直す。
// 目が使えないコマ(z が null)は時間だけで進む。目を一度も使わなければ「時間だけ」の推定になる。
export function createFollower(F = EYES.follow) {
  let x = 0;
  let v = 0;
  let v0 = 0;
  let fill = 1;
  let Pxx = 0;
  let Pxv = 0;
  let Pvv = 0;
  let last = null;
  let gatedMs = 0; //   続けて捨てた目の長さ
  let gated = false; // このコマの目を捨てたか
  const out = () => ({ x, sd: Math.sqrt(Math.max(0, Pxx)), v, gated });
  return {
    open(t, { speed, fill: f = 1 }) {
      x = 0;
      v = v0 = speed;
      fill = f;
      Pxx = F.startSd ** 2;
      Pxv = 0;
      Pvv = (F.speedSpread * speed) ** 2;
      last = t;
      gatedMs = 0;
      gated = false;
      return out();
    },
    step(t, z = null, r2 = 0.04, away = false) {
      if (last == null) return null;
      const dt = Math.max(0, Math.min(2, (t - last) / 1000));
      last = t;
      gated = false;
      if (!away) {
        x += v * dt;
        Pxx += 2 * dt * Pxv + dt * dt * Pvv + F.posNoise ** 2 * dt;
        Pxv += dt * Pvv;
        Pvv += (F.speedNoise * v0) ** 2 * dt;
        // よそを見ている目(いまの位置から確からしさの gate 倍より遠い)は使わない。続けて gateMs 捨てたら
        // 見失ったとみなし、近い目が来るまで全部受け入れる
        const far = z != null && F.gate > 0 && Math.abs(clamp(z, -0.2, 1.2) - x) > F.gate * Math.sqrt(Pxx + r2);
        if (z != null && !far) gatedMs = 0;
        if (far && gatedMs < F.gateMs) {
          gatedMs += dt * 1000;
          gated = true;
        } else if (z != null) {
          const S = Pxx + r2 * Math.max(1, F.measCorrMs / Math.max(1, dt * 1000));
          const kx = Pxx / S;
          const kv = Pxv / S;
          const e = clamp(z, -0.2, 1.2) - x;
          x += kx * e;
          v += kv * e;
          Pvv -= kv * Pxv;
          Pxx *= 1 - kx;
          Pxv *= 1 - kx;
        }
      }
      // ページの外へは出ない。逆向きには読まない(戻り読みは位置の揺れで受ける)
      if (x < 0) x = 0;
      if (x > fill) x = fill;
      if (v < 0) v = 0;
      return out();
    },
    get value() {
      return out();
    },
  };
}

// ---- 行で追う ---------------------------------------------------------------
//
// 戻り: x は虹彩の横を画面の向きにそろえたもの(-(irisRX + irisLX)/2。右を見ると増える)。横書きだけ(縦書きは
// 下から上への跳びになるはずで、まだ確かめていない)。1コマ遅れて決まる(跳んだ先が次のコマも低いままかを見る)。
// push は戻りと決まったコマの時刻を返す
export function createReturns(L = EYES.lines) {
  const xs = [];
  const recent = []; // 直近 midMs のコマ(真ん中を測る)
  let last = -Infinity;
  let scale = 1;
  return {
    set scale(v) {
      scale = v;
    },
    get scale() {
      return scale;
    },
    push(t, x) {
      if (!Number.isFinite(x)) return null;
      xs.push({ t, x });
      if (xs.length > L.win + 2) xs.shift();
      const k = xs.length - 2; // いま決める候補(1つ前のコマ)
      if (k < L.win) return null;
      // 真ん中は、候補より前の midMs のコマで測る
      recent.push(xs[k - 1]);
      while (recent.length && recent[0].t < xs[k].t - L.midMs) recent.shift();
      const mid = median(recent.map((p) => p.x));
      const drop = L.drop * scale;
      let hi = -Infinity;
      for (let j = k - L.win; j < k; j += 1) hi = Math.max(hi, xs[j].x);
      const lo = Math.max(xs[k].x, Math.min(xs[k + 1].x, xs[k].x + drop / 2));
      if (hi - lo >= drop && xs[k].t - last >= L.gapMs && hi >= mid && lo <= mid) {
        last = xs[k].t;
        return last;
      }
      return null;
    },
    reset() {
      xs.length = 0;
      recent.length = 0;
      last = -Infinity;
    },
  };
}

// 拾い方の合わせ直し(めくるたび): 拾った戻りが字のある行の数とそろうように、跳びのしきい値の倍率を動かす
// 合わせ直しの材料にするページの比(使わないページは null)。usual はこのページを除いた、ふだんの速さ(字/秒。分からなければ null)
export function tuneSample({ found, lines, chars, secs, usual = null }, L = EYES.lines) {
  if (lines < 4) return null;
  const r = found / (lines - 1);
  if (r < L.tuneRatioMin) return null;
  if (usual > 0 && secs > 0) {
    const v = chars / secs / usual;
    if (v < L.tuneSpeedLo || v > L.tuneSpeedHi) return null;
  }
  return r;
}

// ratios: 前に動かしてからの材料の比(古い順)。返すのは新しい倍率と、残す比(動かしたら空にする)
export function tuneReturns(scale, ratios, L = EYES.lines) {
  const rs = ratios.slice(-L.tuneN);
  if (rs.length < L.tuneMinPages) return { scale, ratios: rs };
  const r = median(rs);
  if (r >= L.tuneLo && r <= L.tuneHi) return { scale, ratios: rs };
  const s = clamp(r < L.tuneLo ? scale / L.tuneStep : scale * L.tuneStep, L.tuneMin, L.tuneMax);
  return { scale: s, ratios: s === scale ? rs : [] };
}

const erf = (x) => {
  const s = Math.sign(x);
  const a = Math.abs(x);
  const t = 1 / (1 + 0.3275911 * a);
  return s * (1 - ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * Math.exp(-a * a));
};
const lognCdf = (x, mu, sd) => (x <= 0 ? 0 : 0.5 * (1 + erf((Math.log(x) - mu) / (sd * Math.SQRT2))));

// widths: 行ごとの字の幅(空行は 0。見開きは2ページぶんを並べる)。perLine: 1行の字数。speed: ふだんの速さ(字/秒)。
// push(t, ret, away) を1コマごとに呼ぶ(ret: このコマで戻りが決まったか。away: 画面から外れている間は時間を止める)。
// value: { x: ページの割合 0〜1, line: 何行目(小数), sd: ばらつき(行) }
export function createLineTracker(widths, { perLine, speed = EYES.lines.speed, t0 = 0 }, L = EYES.lines) {
  const idx = widths.map((w, k) => (w > 0 ? k : -1)).filter((k) => k >= 0);
  const n = idx.length;
  const N = widths.length;
  const M = L.muls.length;
  const T = L.maxTicks;
  const size = M * n * T;
  let a = new Float64Array(size);
  let b = new Float64Array(size);
  const at = (m, i, t) => (m * n + i) * T + t;
  const prior = L.muls.map((m) => Math.exp(-(Math.log(m) ** 2) / (2 * L.mulSd ** 2)));
  const sum = prior.reduce((p, q) => p + q, 0);
  if (n) prior.forEach((p, m) => (a[at(m, 0, 0)] = p / sum));
  // 行 i・倍率 m で、τ 刻み目に次の行へ進む確率と、その行の見込みの長さ(刻み)
  const mu = [];
  const haz = [];
  L.muls.forEach((m) =>
    idx.forEach((k) => {
      const u = Math.max(1, widths[k] / (Math.max(0.5, speed) * m) / L.dt);
      const lm = Math.log(u) - L.lineSd ** 2 / 2;
      const h = new Float64Array(T);
      for (let t = 0; t < T; t += 1) {
        const S = 1 - lognCdf(t, lm, L.lineSd);
        h[t] = S > 1e-9 ? (lognCdf(t + 1, lm, L.lineSd) - lognCdf(t, lm, L.lineSd)) / S : 1;
      }
      mu.push(u);
      haz.push(h);
    }),
  );
  const pHit = idx.map((k, i) => (i ? L.pHit * clamp(widths[idx[i - 1]] / (perLine * L.fullFrac), 0.15, 1) : 0));
  const posOf = (m, i, t) => idx[i] + Math.min(0.95, t / mu[m * n + i]);
  let tick = t0;
  let pending = false;
  const step = (e) => {
    b.fill(0);
    for (let m = 0; m < M; m += 1)
      for (let i = 0; i < n; i += 1) {
        const h = haz[m * n + i];
        for (let t = 0; t < T; t += 1) {
          const p = a[at(m, i, t)];
          if (p < 1e-12) continue;
          const adv = i < n - 1 ? h[t] : 0;
          b[at(m, i, Math.min(T - 1, t + 1))] += p * (1 - adv);
          if (adv > 0) b[at(m, i + 1, 0)] += p * adv;
        }
      }
    let tot = 0;
    for (let m = 0; m < M; m += 1)
      for (let i = 0; i < n; i += 1)
        for (let t = 0; t < T; t += 1) {
          const j = at(m, i, t);
          if (!b[j]) continue;
          const pe = t === 0 && i > 0 ? pHit[i] : L.pFalse;
          b[j] *= e ? pe : 1 - pe;
          tot += b[j];
        }
    if (tot > 0) for (let j = 0; j < size; j += 1) b[j] /= tot;
    [a, b] = [b, a];
  };
  const value = () => {
    if (!n) return { x: 0, line: 0, sd: 0 };
    let s1 = 0;
    let s2 = 0;
    for (let m = 0; m < M; m += 1)
      for (let i = 0; i < n; i += 1)
        for (let t = 0; t < T; t += 1) {
          const p = a[at(m, i, t)];
          if (!p) continue;
          const x = posOf(m, i, t);
          s1 += p * x;
          s2 += p * x * x;
        }
    return { x: s1 / N, line: s1, sd: Math.sqrt(Math.max(0, s2 - s1 * s1)) };
  };
  return {
    push(t, ret = false, away = false) {
      pending = pending || !!ret;
      if (away) {
        tick = Math.max(tick, t);
        return value();
      }
      while (tick + L.dt * 1000 <= t) {
        if (n) step(pending);
        pending = false;
        tick += L.dt * 1000;
      }
      return value();
    },
    get value() {
      return value();
    },
  };
}

// 1ページを、目だけ・時間だけ・合わせた推定でなぞる(検証用)
export function followPage(model, speed, page, set = 'eyes', P = EYES.progress, F = EYES.follow) {
  const eyes = predictPage(model, page, set, P);
  const both = createFollower(F);
  const time = createFollower(F);
  both.open(page.start, { speed, fill: page.fill ?? 1 });
  time.open(page.start, { speed, fill: page.fill ?? 1 });
  let k = 0;
  const out = [];
  for (const f of page.frames) {
    const usable = f.on && f.x?.[set];
    const z = usable ? predict(model, f.x[set]) : null;
    const b = both.step(f.t, z, model.r2, !!f.away);
    const tm = time.step(f.t, null, model.r2, !!f.away);
    const y = page.guided ? f.truth : page.end != null ? teacherOf(page, f.t) : null;
    const e = usable ? eyes[k++]?.est : null;
    out.push({ t: f.t, y, eyes: e, time: tm.x, both: b.x, sd: b.sd, gated: b.gated, lines: page.lines ?? null });
  }
  return out;
}

// 行で見たずれ: |推定 − 正解| × ページの行数(見開きは2ページぶん)。中央・8割はこの中・3行の帯(±1行)に入った割合
export function lineErrors(pairs) {
  const e = pairs
    .filter((p) => p.y != null && p.est != null && p.lines)
    .map((p) => Math.abs(p.est - p.y) * p.lines)
    .sort((a, b) => a - b);
  if (!e.length) return { n: 0, med: null, p80: null, in3: null };
  const q = (r) => e[Math.floor(r * (e.length - 1))];
  return { n: e.length, med: q(0.5), p80: q(0.8), in3: e.filter((v) => v <= 1).length / e.length };
}

// ページの上1/3と下1/3の見分け(#6 の判定基準): 正解が 1/3 未満か 2/3 超のコマで、推定が 0.5 のどちら側か
export function thirds(pairs) {
  const xs = pairs.filter((p) => p.y != null && p.est != null && (p.y < 1 / 3 || p.y > 2 / 3));
  const ok = xs.filter((p) => p.y < 1 / 3 === p.est < 0.5).length;
  const all = pairs.filter((p) => p.y != null && p.est != null);
  const mae = all.length ? all.reduce((a, p) => a + Math.abs(p.est - p.y), 0) / all.length : null;
  return { acc: xs.length ? ok / xs.length : null, n: xs.length, mae };
}

// 門: 直近3ページで、めくる直前1.5秒の推定の中央値が 0.7 を超えていた割合が 2/3 以上
export function gateOf(model, pages, set = 'eyes', P = EYES.progress) {
  if (!model) return { open: false, pass: 0, of: 0 };
  const last = pages.filter((p) => usable(p, P)).slice(-P.gatePages);
  let pass = 0;
  for (const p of last) {
    const end = predictPage(model, p, set, P)
      .filter((q) => q.t >= p.end - P.endMs)
      .map((q) => q.est);
    if (median(end) > P.gateEnd * (p.fill ?? 1)) pass += 1;
  }
  return { open: last.length > 0 && pass / last.length >= P.gatePass, pass, of: last.length };
}

// 検証: ふつうに読んだページは、そのページを抜いて当てはめた式で当てる(時間の教師と比べる)。
// なぞったページは、ふつうに読んだページ全部で当てはめた式で当て、なぞった位置(本当の位置)と比べる。
// どちらも、ふだんの範囲の外のコマは教師にしない(当てるほうのコマは全部使う)
export function evaluate(pages, set = 'eyes', P = EYES.progress, F = EYES.follow) {
  const use = pages.filter((p) => usable(p, P));
  const range = rangeOf(use, set, P);
  const stats = use.map((p) => pageStats(p, set, range, P));
  let total = null;
  for (const s of stats) if (s) total = addStats(total, s);
  const lopo = [];
  if (use.length >= P.minPages) {
    use.forEach((p, i) => {
      const m = stats[i] ? fitRidge(addStats(total, stats[i], -1), P.ridge) : null;
      if (m) lopo.push(...predictPage(m, p, set, P).map((r) => ({ ...r, lines: p.lines ?? null })));
    });
  }
  const model = use.length >= P.minPages ? fitRidge(total, P.ridge) : null;
  const speed = speedOf(pages, P);
  const done = pages.filter((q) => q.guided && q.end != null);
  const rows = model ? done.flatMap((p) => followPage(model, speed, p, set, P, F)) : [];
  const as = (k) => {
    const pairs = rows.map((r) => ({ y: r.y, est: r[k], lines: r.lines }));
    return { ...thirds(pairs), lines: lineErrors(pairs) };
  };
  // 帯の薄い幅(sd × bandScale)に、本当の位置が入った割合。68% に近いほど正直
  const sd = rows.filter((r) => r.y != null && r.sd > 0);
  const cover = sd.length ? sd.filter((r) => Math.abs(r.both - r.y) <= F.bandScale * r.sd).length / sd.length : null;
  const eyes = rows.filter((r) => r.eyes != null);
  const gated = eyes.length ? eyes.filter((r) => r.gated).length / eyes.length : null;
  // なぞったページ(正解はなぞった位置): 目だけ・時間だけ・合わせた
  return {
    pages: use.length,
    dropped: model && total ? 1 - total.n / use.reduce((a, p) => a + p.frames.filter((f) => f.on && f.x?.[set]).length, 0) : null,
    lopo: { ...thirds(lopo), lines: lineErrors(lopo) },
    guided: { ...as('eyes'), pages: done.length, time: as('time'), both: as('both'), cover, gated },
  };
}
