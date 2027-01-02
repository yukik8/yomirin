// セッション状態機械。
//
//   IDLE   --[読むボタン押下 / 本を開いたときの「計測しますか?」の「はい」]--> ACTIVE
//   ACTIVE --[タブ切替/ウィンドウ非フォーカス]--> ESCAPED
//   ESCAPED--[復帰]--> ACTIVE
//   ACTIVE --[終了ボタン / タブclose]--> ENDED
//   ACTIVE --[無操作 3分]--> ENDED(auto)
//   ESCAPED--[復帰なし 3分]--> ENDED(auto)
//
// 離脱はセッションを終わらせない。離脱→復帰のパターンが制御器の主要シグナルであるため。
//
// 核(#73)の一部。chrome にもページにも触らず、本の窓の操作は host の口、拡大は zoom の口、記録は db の口、
// セッションの現在値は kv の口を通す(core/ports.js)。タブの出来事を離脱・戻り・めくり・終わりに直すのは
// 拡張の殻(background/session.js)で、殻は同じ1本の列(serial)の中で inner の処理を呼ぶ。
//
// 「計測はセッション中のみ」の守り方(設計ドキュメントからの変更):
// 設計ではtabs系リスナーを開始時に登録・終了時に解除する方式だったが、MV3のService
// Workerは停止・再起動があり、動的に登録したリスナーは再起動で消えて復帰を取り逃がす。
// そのため登録はservice-worker.jsのトップレベル(常設)とし、代わりに全ハンドラが
// このファイルを通り、最初にセッションの存在を確認してから動く。セッションが無ければ
// 何も読まず何も書かずに戻る。観測コードパスがセッション中しか走らないことは変わらない。
//
// セッションの現在値はkvの口(拡張ではchrome.storage.local)に置く(SW再起動もブラウザの終了も跨いで残る)。
// storage.session だとブラウザを閉じた瞬間に消え、そのセッションの読書時間・読んだ区間・θの更新が
// 失われる。取り残されたセッションは、ブラウザの起動時と拡張の更新時に recoverSession が
// 最後の記録の時点で閉じる。

import { EventType, EndReason, SessionState, effectDetail, drawDetail, turnOf } from './events.js';
import {
  SESSION,
  SUCCESS,
  THETA_MAX,
  CONTROLLER,
  STABILITY,
  RETENTION,
  readDemoFlag,
  readTelemetryConsent,
  PACE,
  PAGE_EVENTS,
  PAGE_ZOOM,
} from './config.js';
import { dateKey } from './time.js';
import {
  commit,
  appendEvent,
  getSession,
  getState,
  putState,
  getPage,
  putPage,
  addQuizAttempt,
  getAllSessions,
  getEventsBySession,
  pruneEvents,
} from './db.js';
import { sha256Hex } from './hash.js';
import {
  effectiveTheta,
  nextState,
  applyHomeostat,
  isSuccess,
  stabilityScore,
  paceSummary,
  blendPace,
} from './controller.js';
import { nextStateStaircase, shadowStaircase } from './staircase.js';
import { onQuizAnswered } from './memory.js';
import { sessionRow, sessionCounts } from './telemetry.js';
import { queueTelemetry } from './server.js';
import { scaleRange } from './book-scale.js';
import { ports, NO_ZOOM } from './ports.js';

const CURRENT_KEY = 'currentSession';
// 口は呼ぶたびに読む(殻が起動のあとで差し込む・テストが差し替える)
const store = { get: (k) => ports.kv.get(k), set: (o) => ports.kv.set(o), remove: (k) => ports.kv.remove(k) };
const host = () => ports.host;
const zoom = () => ports.zoom ?? NO_ZOOM;
// 本の中の位置(Play ブックス)。currentSession とは別キーに置く — currentSession は複数の
// ハンドラが読んで書き戻すので、ページ送りの直後に古い写しで上書きされうる。位置は
// book_progress だけが書くので、別キーなら取りこぼさない。
const BOOK_POS_KEY = 'bookPosition';

// 書き込みの失敗(#87)。計測の始まり・終わり・出来事は commit でまとめて書き、途中までで止まらないようにする。
// 終わりは「終える途中」の印(state: ended と ending)→ 記録をまとめて書く → 印を消す、の順。印が残っていれば、次の見張り・
// 開始・起動で続きを済ませる(settle)。記録が済んだかは sessions の行で分かるので、二重に数えない。
// 印を書くのにも失敗したときのために、終えると決めたセッションをメモリにも持つ
let ending = null;
// 始められずに捨てたのに、消すのにも失敗したセッションの id(無いものとして扱う)
let dropped = null;

// セッションを閉じたあとに走らせる処理(service-worker.js が、使われ方の要約を送る・#28。
// 無操作で閉じたら「計測しますか?」の印を外す・#32)。閉じたセッションと終了理由を渡す。
// 1本の列の外で、待たずに走らせる(送るのを待って次の開始や終了を止めない)
let afterEnd = (_session, _reason) => {};
export function onSessionEnded(fn) {
  afterEnd = fn;
}

export async function getCurrent() {
  const current = (await store.get(CURRENT_KEY))[CURRENT_KEY] ?? null;
  if (!current || current.session_id === dropped) return null;
  return current.session_id === ending?.session_id ? { ...ending } : current;
}

const eventOf = (session, type, payload) => ({ session_id: session.session_id, t: Date.now(), type, payload });
/** セッションのいまの値を、それと一緒に起きた出来事とまとめて書く。 */
const save = (session, events = []) => commit({ events, kv: { [CURRENT_KEY]: session } });

function setCurrent(session) {
  if (session === null) return store.remove(CURRENT_KEY);
  return store.set({ [CURRENT_KEY]: session });
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * 1ページの長さ(#33・zoom.js)を、この回で初めて掛けたら演出を1回数える(掛けた回は補助なしに数えない)。
 * session.zoom に、戻すための元の倍率と掛けた倍率を置く(currentSession に入るので、取り残されても戻せる)。
 */
async function noteZoom(session, zoom) {
  if (zoom && !session.zoom) {
    session.effects_shown += 1;
    await appendEvent(session.session_id, EventType.EFFECT_SHOWN, {
      effect_id: 'page_zoom',
      factor: zoom.applied,
    });
  }
  session.zoom = zoom;
}

/** このセッションの本の中の位置 { from, page, furthest, total }。無ければ null。 */
async function readBookPos(sessionId) {
  const got = await store.get(BOOK_POS_KEY);
  const pos = got[BOOK_POS_KEY];
  return pos && pos.session_id === sessionId ? pos : null;
}

/** 今のセッションで開いている本のページ { page, total }(クイズ・問いの記録用)。無ければ null。 */
export async function getBookPosition() {
  const session = await getCurrent();
  const pos = session ? await readBookPos(session.session_id) : null;
  return pos ? { page: pos.page, total: pos.total } : null;
}

/**
 * ユーザージェスチャー起点(popup の「読む」か、本を開いたときの「計測しますか?」の「はい」)でのみ
 * 呼ばれる。target は本を開いている窓(拡張ではタブの id)。本かどうかと本の見分けは殻が窓から読む
 * (host.open。本でなければ殻が投げる。拡張は Play ブックス専用)。
 */
async function startSessionImpl(target) {
  const existing = await getCurrent();
  if (existing) await endSessionImpl(EndReason.MANUAL);
  await zoom().flushRestore(); // 前の回の倍率を戻すのを待っていたら、いま戻してから始める

  // { key: 本の鍵の元(正規化した URL・アプリと書名), page_url, title, domain, site, window_id }
  const book = await host().open(target);
  const domain = book.domain;

  const state = await getState();
  const now = Date.now();

  // 記録層: 本の鍵の元(拡張は URL を正規化したもの。Play ブックスは本の id= だけ残す)→ page_id
  const pageId = await sha256Hex(book.key);

  const session = {
    session_id: crypto.randomUUID(),
    tab_id: target,
    window_id: book.window_id,
    // 窓の中の遷移の判定にだけ使う。currentSession 限りで、記録の表には書かない。
    page_url: book.page_url,
    page_id: pageId,
    // 本文が端末の外へ出るのは、本人が「本文を AI のサーバに送る」をオンにしたときのクイズと問いだけ(うんちくは単語だけ)
    site: book.site,
    state: SessionState.ACTIVE,
    started_at: now,
    last_event_at: now,
    escaped_at: null,
    domain,
    theta_base: state.theta, // 制御器が持つ基準θ
    theta: effectiveTheta(state.theta), // このセッションの実効θ(±ノイズ=迷彩)
    article_len_words: null,
    mode: null, // 'full' | 'measure-only'(本文検出失敗)
    read_ms: 0,
    escapes: 0,
    completion_pct: 0,
    hints_shown: 0,
    effects_shown: 0,
    // 連続読書ストリーク(評価レイヤー用)。鼓動が途切れず・離脱しない間を一続きと数える
    longest_streak_ms: 0,
    cur_streak_ms: 0,
    last_dwell_at: null,
    // 読書安定度 S の素材: 離れていた累計と、すぐ(60秒以内に)戻った回数
    away_total_ms: 0,
    quick_returns: 0,
    // 読む速さの素材: ページごとの { words, ms }(content の page_read)。戻った回数は book_progress で数える
    pace_samples: [],
    backs: 0,
    zoom: null, // 1ページの長さ(#33): 掛けた倍率と、戻すための元の倍率・設定
  };
  // 記録層: pagesをupsert(読書メモリの台帳。ローカルのみ)
  const page = (await getPage(pageId)) ?? {
    page_id: pageId,
    url: book.key,
    title: null,
    domain,
    lang: null,
    word_count: null,
    summary: null,
    first_read_at: now,
    last_read_at: now,
    read_count: 0,
    total_read_ms: 0,
    best_completion_pct: 0,
  };
  if (book.title) page.title = book.title;
  page.last_read_at = now;
  const started = eventOf(session, EventType.SESSION_START, {
    url_domain: domain,
    article_len_words: null,
    theta: session.theta,
    theta_base: session.theta_base,
  });
  await commit({ events: [started], pages: [page] });

  // ここから先で失敗したら、計測を残さない(残すと、次を始められず、読んでいない回が θ に入る・#87)
  let zoomed = null;
  try {
    // 1ページの長さ(#33): 補助の多いうちは、このタブを大きく映して1ページに入る字数を減らす(実効θで決める)。
    // 掛けたら、Play ブックスがページを組み直すのを待ってから注入する(本文と位置は組み直した後のものを読む)
    zoomed = await zoom().apply(target, session.theta);
    await noteZoom(session, zoomed);
    await setCurrent(session);
    if (session.zoom) await sleep(PAGE_ZOOM.settleMs);

    // 重ねた絵(拡張では content script)をつなぐのはセッション保存の後。つないだ絵は起動直後に
    // GET_STATUSでθを取りに来るため、先につなぐとセッション未保存の瞬間に
    // 問い合わせが届いて θ=0 になる(ヒントが一枚も出なくなる)。
    await host().attach(target, session.session_id);

    // 無操作・未復帰の監視(拡張では SW が止まっても alarm で起こされる)と、計測中の印(拡張ではバッジ)
    await host().watchdog(true);
    await host().indicator(true);
  } catch (err) {
    dropped = session.session_id;
    await setCurrent(null).catch(() => {});
    await quietly(() => host().watchdog(false));
    await quietly(() => host().indicator(false));
    await zoom().restore(target, zoomed);
    throw err;
  }
  return session;
}

/** 画面の片付けなど、失敗しても先へ進むもの。 */
async function quietly(fn) {
  try {
    await fn();
  } catch {
    /* 片付けの失敗は、記録を妨げない */
  }
}

/**
 * @param {string} reason - 終了理由
 * @param {{ at?: number, notify?: boolean }} [opts] - at: 終わった時刻(取り残されたセッションは
 *   最後の記録の時刻)。notify: ページの content script に片付けとお祝いを頼むか
 */
async function endSessionImpl(reason, { at = Date.now(), notify = true } = {}) {
  const session = await getCurrent();
  if (!session) return null;
  if (session.state === SessionState.ENDED) {
    await settle(session);
    return null;
  }

  // 離脱したまま終わった場合、その離脱時間も「離れていた累計」に足す(すぐ戻ったには数えない)
  if (session.state === SessionState.ESCAPED && session.escaped_at) {
    session.away_total_ms = (session.away_total_ms ?? 0) + Math.max(0, at - session.escaped_at);
  }
  // 読了お祝いは「セッション成功、かつθ>0」のときだけ。演出もθの配下にあり、
  // θ=0では何も出さない — 補助なし読書時間の定義を汚さないため。
  // デモ中だけは成功条件を待たず必ず出す(見せるためのモード)。
  // ページに届けられない終わり方(取り残されたセッション)では出さない — 出していない演出を数えない
  const celebrate = notify && (succeeded(session) || (await readDemoFlag())) && session.theta > 0;
  // 最初に「終える途中」を残す: 終了が二重に走らない(SW の再起動を跨いでも)・終了処理の途中に届いた報告で
  // セッションが生き返らない・記録に失敗したら、あとで同じ理由と時刻で続きから済ませる
  session.state = SessionState.ENDED;
  session.ending = { reason, at, celebrate };
  ending = session;
  await quietly(() => setCurrent(session));
  await quietly(() => host().indicator(false));
  try {
    return await record(session);
  } finally {
    // 記録に失敗しても、画面は片付ける。タブが既に無ければそれでよい
    if (notify) {
      await quietly(() => host().send(session.tab_id, { type: 'rs_stop', celebrate, read_min: Math.round(session.read_ms / 60_000) }));
    }
    // 1ページの長さ(#33)を元の倍率に戻す(本人が途中で変えていたら触らない)。お祝いは出し終えてから
    await zoom().restoreLater(session.tab_id, session.zoom, celebrate ? PAGE_ZOOM.afterCelebrateMs : 0);
  }
}

/** 終える途中で止まっていたセッションの記録を済ませる(画面の片付けは済んでいる)。まだ書けなければ投げ、次の機会に残す。 */
async function settle(session) {
  session.ending ??= { reason: EndReason.CLOSE, at: session.last_event_at ?? Date.now(), celebrate: false };
  await record(session);
}

/** 成功条件(SUCCESS)を満たしたか。 */
const succeeded = (session) => session.read_ms >= SUCCESS.minReadMs && session.escapes <= SUCCESS.maxEscapes;

/**
 * 終了の本体: 集計・読んだ区間・本の累計・θ を、まとめて1回だけ記録する。もう記録してあれば(記録のあと、印を消す前に
 * 止まっていた)、印を消すだけ。
 */
async function record(session) {
  const { reason, at, celebrate } = session.ending;
  const done = (await getSession(session.session_id)) !== null;
  const ended = done ? null : await recordOnce(session, reason, { at, celebrate });
  if (done) await commit({ kv: { [CURRENT_KEY]: null, [BOOK_POS_KEY]: null } });
  ending = null;
  await quietly(() => host().watchdog(false)); // 記録が済むまでは見張りを残し、続きを済ませに来させる
  afterEnd(session, reason);
  return ended;
}

async function recordOnce(ended, reason, { at, celebrate }) {
  const session = { ...ended }; // 書けなければやり直すので、渡されたものは書き換えない
  const events = [];
  const success = succeeded(session);
  // 読む速さの要約(ページごとの語数/分)。S の steady 項と、ダッシュボードの事実表示に使う
  const pace = paceSummary(session.pace_samples);
  session.pace_cv = pace?.cv ?? null;
  // 読書安定度 S。SUCCESS.judge が 'stability' なら制御器はこれを3値に切って読む(outcomeOf)
  const stability = stabilityScore(session, reason);
  session.stability = stability;

  if (celebrate) {
    session.effects_shown += 1;
    events.push(eventOf(session, EventType.EFFECT_SHOWN, { effect_id: 'session_success' }));
  }
  events.push(
    eventOf(session, EventType.SESSION_END, { reason, read_ms: session.read_ms, completion_pct: session.completion_pct }),
  );
  const row = {
    session_id: session.session_id,
    date: dateKey(session.started_at),
    started_at: session.started_at,
    domain: session.domain,
    page_id: session.page_id ?? null, // 記録層への橋(ローカル内のみ)
    theta: session.theta, // このセッションの実効θ
    theta_base: session.theta_base, // 制御器の基準θ
    read_ms: session.read_ms,
    escapes: session.escapes,
    completion_pct: session.completion_pct,
    success,
    stability, // 読書安定度 S(並走計測)
    reason, // 終了理由(S の並走分析用)
    away_total_ms: session.away_total_ms ?? 0,
    quick_returns: session.quick_returns ?? 0,
    // 補助なし判定に使う。
    hints_shown: session.hints_shown,
    effects_shown: session.effects_shown,
    // 最長連続読書(評価レイヤー用)
    longest_streak_ms: session.longest_streak_ms ?? 0,
    // 読む速さ(v0.22): ページ数・語数/分の中央値・ばらつき・詰まった/流したページ・読み返し
    pages_read: pace?.pages ?? 0,
    pace_wpm: pace?.wpm ?? null,
    pace_cv: pace?.cv ?? null,
    slow_pages: pace?.slow ?? 0,
    fast_pages: pace?.fast ?? 0,
    backs: session.backs ?? 0,
  };

  // 記録層: 読んだ区間(Play ブックスで位置が読めたセッションだけ)
  const bookPos = await readBookPos(session.session_id);
  // 読了: このセッションで、1ページずつ進んで最後のページに着いた(pager の book_end)。
  // スライダーや目次で最後へ飛んだ・最後のページで開き直した、では読了にしない
  const reachedEnd = Boolean(session.book_end_at);
  const past = await getEventsBySession(session.session_id);
  const readings = [];
  if (bookPos && session.page_id) {
    readings.push({
      session_id: session.session_id,
      page_id: session.page_id,
      date: dateKey(session.started_at),
      started_at: session.started_at,
      ended_at: at,
      range: {
        from: bookPos.from,
        to: bookPos.page,
        furthest: bookPos.furthest,
        total: bookPos.total,
      },
      page_turns: past.filter((e) => e.type === EventType.PAGE_TURN).length,
      read_ms: session.read_ms,
      reached_end: reachedEnd,
    });
  }

  // 記録層: pagesへ累計を積む
  const pages = [];
  const page = session.page_id ? await getPage(session.page_id) : null;
  if (page) {
    page.read_count += 1;
    page.total_read_ms += session.read_ms;
    page.best_completion_pct = Math.max(page.best_completion_pct, session.completion_pct);
    page.last_read_at = at;
    if (bookPos) page.book_position = { page: bookPos.page, total: bookPos.total };
    if (reachedEnd && !page.finished_at) page.finished_at = at;
    pages.push(page);
  }

  // 読む速さの持ち越し(v0.24): 次のセッションの最初のページから、速さに合わせた出し方ができるように。
  // 制御には使わない(state.pace は content script が GET_STATUS で読むだけ)
  let st = await getState();
  if (pace && pace.pages >= 2) st.pace = blendPace(st.pace, pace, PAGE_EVENTS.paced.priorWeight);

  // W3: タペリング制御器。セッションの成否で基準θを乗算的に動かす。
  // 本人には通知しない(気づかれない速度で減らす)。変化はtheta_updateとして記録。
  // 再展開中(ホメオスタット)も漸減は通す — 目標は常に0。
  let control = { theta_after: null, controller_reason: null }; // 使われ方の要約に載せる制御器の結果
  if (CONTROLLER.enabled) {
    try {
      const now = Date.now();
      // 固定則(fixed)か閾値推定(staircase)か。切り替えは config の CONTROLLER.policy だけ。
      // 固定則のあいだも、階段法の事後分布だけは並走で更新して残す(θ は動かさない。切り替えたとき、
      // それまでの成否から始められる・#3)
      let next =
        CONTROLLER.policy === 'staircase'
          ? nextStateStaircase(st, session, dateKey(now))
          : { ...nextState(st, session, dateKey(now)), stair: shadowStaircase(st, session) };
      let reason = null;
      if (next.theta !== st.theta) reason = isSuccess(session) ? 'success' : 'fail';
      // 階段法は判断の種類(down/up/hold/explore_hold)を残す。探索の保留は θ が動かなくても記録する
      // (「下げたときと据え置いたときで次が違うか」を後で比べるため)
      if (CONTROLLER.policy === 'staircase' && next.last_decision) reason = next.last_decision;
      if (st.theta > 0 && next.theta === 0) {
        reason = 'graduate';
        next.homeostat = st.homeostat?.active
          ? // 再展開からの再卒業: ベースラインは最初の卒業のものを使い続ける
            { ...st.homeostat, active: false, graduated_at: now }
          : // 卒業の瞬間: 見守りのベースライン(直近4週の補助なし読書時間の週平均)を記録
            { baseline: await unassistedWeeklyAvgMin(row), active: false, graduated_at: now };
      }
      // 卒業後(と再展開中)の見守り
      if (next.theta === 0 || next.homeostat?.active) {
        const after = applyHomeostat(next, await unassistedWeeklyAvgMin(row), now);
        if (after.theta !== next.theta) {
          reason = after.homeostat.active ? 'homeostat_redeploy' : 'homeostat_recover';
        }
        next = after;
      }
      if (next.theta !== st.theta || reason === 'explore_hold') {
        events.push(eventOf(session, EventType.THETA_UPDATE, { from: st.theta, to: next.theta, reason }));
      }
      st = next;
      control = { theta_after: next.theta, controller_reason: reason };
    } catch {
      /* 制御の失敗は終了処理を妨げない */
    }
  }

  await commit({
    events,
    sessions: [row],
    readings,
    pages,
    state: st,
    kv: { [CURRENT_KEY]: null, [BOOK_POS_KEY]: null },
  });

  // 使われ方の要約(#28): 同意があれば、この回の要約を送り待ちに積む。送るのはセッションを閉じたあと(afterEnd)。
  // 行の項目は telemetry.js の表のとおりで、本・本文・問いの中身は入らない。制御器には何も戻らない
  try {
    if (await readTelemetryConsent()) {
      await queueTelemetry(
        sessionRow(row, {
          ext: ports.env.version(),
          userAgent: ports.env.userAgent(),
          ...control,
          ...sessionCounts([...past, ...events]),
          position_read: Boolean(bookPos),
          reached_end: reachedEnd,
        }),
      );
    }
  } catch {
    /* 積めなくても終了処理は続ける */
  }

  // 細かい計測(20秒ごとの鼓動・スクロール)は保持期間を過ぎたら消す。セッションの集計は残る
  try {
    const cutoff = Date.now() - RETENTION.detailEventsDays * 86_400_000;
    await pruneEvents(cutoff, RETENTION.detailEventTypes);
  } catch {
    /* 掃除の失敗は終了処理を妨げない */
  }

  return { ...session, state: SessionState.ENDED, success, reason, celebrate };
}

/** 重ねた絵(content script)からの計測報告。送信元がセッションの窓であることを必ず確かめる(from: 送ってきた窓)。
 * sessionId: 絵が開いたときのセッション(アプリだけ。同じ窓で始め直したあとに届いた、前の絵の報告は捨てる)。 */
async function onReportImpl(event, payload, from, sessionId) {
  const session = await getCurrent();
  if (!session || session.state === SessionState.ENDED || from !== session.tab_id) return;
  if (sessionId !== undefined && sessionId !== session.session_id) return;

  const now = Date.now();
  session.last_event_at = now;
  const events = []; // この報告で起きた出来事。いまの値と一緒に書く

  switch (event) {
    case 'content_ready':
      session.article_len_words = payload.article_len_words;
      session.mode = payload.mode;
      // 記録層: 本文の言語と語数をページに反映
      if (session.page_id) {
        try {
          const page = await getPage(session.page_id);
          if (page) {
            page.word_count = payload.article_len_words ?? page.word_count;
            page.lang = payload.lang ?? page.lang;
            await putPage(page);
          }
        } catch {
          /* 記録失敗は計測を妨げない */
        }
      }
      break;

    case EventType.DWELL_TICK:
      // 読書時間の操作的定義に合致した鼓動だけがread_msに積まれる。
      if (session.state === SessionState.ACTIVE) {
        session.read_ms += SESSION.dwellTickMs;
        const contiguous =
          session.last_dwell_at != null && now - session.last_dwell_at <= SESSION.dwellTickMs * 2;
        session.cur_streak_ms = contiguous
          ? (session.cur_streak_ms ?? 0) + SESSION.dwellTickMs
          : SESSION.dwellTickMs;
        session.last_dwell_at = now;
        session.longest_streak_ms = Math.max(session.longest_streak_ms ?? 0, session.cur_streak_ms);
        events.push(eventOf(session, EventType.DWELL_TICK, {
          visible_paragraph_range: payload.visible_paragraph_range ?? null,
        }));
      }
      break;

    case 'book_progress': {
      // Play ブックス: 本全体での位置(playbooks-pager.js が読むページ表示「11 / 17」から)。
      // 読了率は本の中での到達点。本文フレームにも渡し、ヒントの「%」に使わせる。
      const page = Number(payload.page);
      const total = Number(payload.total);
      const valid = total > 0 && total <= 100_000 && page >= 0 && page <= total;
      if (session.site !== 'play_books' || !valid) return;
      const pct = Math.round((page / total) * 100);
      // 記録層: 読んだ区間の素材(開始位置・最も先まで)。別キーに置く(BOOK_POS_KEY の注)
      let pos = await readBookPos(session.session_id);
      // 総ページ数が変わった(倍率を掛けた・戻した・窓の大きさを変えた・#33): それまでの位置を今の尺度に換算する。
      // 換算で動いたページは読み返しに数えない
      const rescaled = Boolean(pos) && pos.total !== total;
      if (rescaled) {
        const r = scaleRange({ from: pos.from, to: pos.page, furthest: pos.furthest, total: pos.total }, total);
        pos = { ...pos, from: r.from, page: r.to, furthest: r.furthest, total };
      }
      // 読み返し: 前のページより手前へ戻った回数(読む速さの素材と並ぶ行動シグナル)
      if (pos && !rescaled && page < pos.page) session.backs = (session.backs ?? 0) + 1;
      await store.set({
        [BOOK_POS_KEY]: {
          session_id: session.session_id,
          from: pos?.from ?? page,
          page,
          furthest: Math.max(pos?.furthest ?? page, page),
          total,
        },
      });
      session.book_pct = pct;
      session.completion_pct = Math.max(session.completion_pct, pct);
      try {
        await host().send(session.tab_id, { type: 'rs_progress', pct });
      } catch {
        /* 本文フレームが応答しなければ次のページ表示の変化で届く */
      }
      break;
    }

    case 'book_end':
      // Play ブックス: 最後のページに進んで着いた(ページ表示のあるフレームが1回だけ報告する)。
      // 読了として到達点を100%にし、本文フレームに読了フィナーレを頼む。
      if (session.site !== 'play_books' || session.book_end_at) return;
      session.book_end_at = now;
      session.completion_pct = 100;
      try {
        await host().send(session.tab_id, { type: 'rs_book_end' });
      } catch {
        /* 本文フレームが応答しなければそれでよい */
      }
      break;

    case 'book_end_screen':
      // 最後のページの次の「読み終えた」画面に進んだ。読了フィナーレはここで出す(記録は book_end のまま)
      if (session.site !== 'play_books' || !session.book_end_at) return;
      try {
        await host().send(session.tab_id, { type: 'rs_book_end_screen' });
      } catch {
        /* 本文フレームが応答しなければ、本文が消えたことで拾う */
      }
      break;

    case EventType.PAGE_READ: {
      // 読む速さの標本: めくる直前まで見えていたページの語数と滞在時間
      const words = Number(payload.words);
      const ms = Number(payload.ms);
      if (!(words > 0 && words < 100_000 && ms > 0 && ms < 24 * 3_600_000)) return;
      const d = Number.isFinite(Number(payload.d)) ? Math.min(1, Math.max(0, Number(payload.d))) : null;
      if (!Array.isArray(session.pace_samples)) session.pace_samples = [];
      if (session.pace_samples.length < PACE.maxSamples) session.pace_samples.push({ words, ms, d });
      events.push(eventOf(session, EventType.PAGE_READ, { words, ms, d, turn: turnOf(payload.turn) }));
      break;
    }

    case EventType.SCROLL:
      // Play ブックスの読了率は本の中の位置(book_progress)だけで見る。content 側の段落の比率は
      // 読み込まれた分の中での位置なので、本の途中でも100%になりうる
      if (session.site !== 'play_books') {
        session.completion_pct = Math.max(session.completion_pct, payload.completion_pct ?? 0);
      }
      events.push(eventOf(session, EventType.SCROLL, {
        depth_pct: payload.depth_pct ?? 0,
      }));
      break;

    case EventType.HINT_SHOWN:
      session.hints_shown += 1;
      events.push(eventOf(session, EventType.HINT_SHOWN, {
        hint_id: payload.hint_id,
        kind: payload.kind ?? 'canned',
        // くま・うんちくの出し方(v0.24): めくった直後(turn)か、読む速さに合わせて(paced)か、返事が遅れて届いてから(late)か
        ...(payload.timing ? { timing: payload.timing } : {}),
      }));
      break;

    case EventType.HINT_CLICKED:
      events.push(eventOf(session, EventType.HINT_CLICKED, {
        hint_id: payload.hint_id,
      }));
      break;

    case EventType.QUIZ_ANSWERED: {
      // 突然クイズの作ったページ(このセッションで何ページ目か)と、何ページ前に読んだか(#60)。他の出し方では null
      const source = { source_turn: turnOf(payload.source_turn), turns_ago: turnOf(payload.turns_ago) };
      events.push(eventOf(session, EventType.QUIZ_ANSWERED, {
        quiz_id: payload.quiz_id ?? null,
        correct: payload.correct === true,
        ...source,
      }));
      // 記録層: 回答の記録
      try {
        await addQuizAttempt({
          quiz_id: payload.quiz_id ?? null,
          page_id: session.page_id ?? null,
          session_id: session.session_id,
          answered_at: now,
          chosen_index: payload.chosen_index ?? null,
          correct: payload.correct === true,
          latency_ms: payload.latency_ms ?? null,
          ...source,
        });
        // 記憶の層: 最初の回答が最初の復習(以後はダッシュボードの「思い出す」で間隔を空けて出る)
        await onQuizAnswered({
          quiz_id: payload.quiz_id ?? null,
          page_id: session.page_id ?? null,
          correct: payload.correct === true,
          now,
        });
      } catch {
        /* 記録失敗は計測を妨げない */
      }
      break;
    }

    case EventType.QUIZ_DRAW:
      // めくるたびの突然クイズの抽選(#60): 実際に使った確率と、0 のときの理由。記録だけで、数には入れない
      events.push(eventOf(session, EventType.QUIZ_DRAW, drawDetail(payload)));
      break;

    case EventType.EFFECT_SHOWN: // レア演出・めくりの演出など。補助の一種として数える
      session.effects_shown += 1;
      events.push(eventOf(session, EventType.EFFECT_SHOWN, effectDetail(payload)));
      break;

    default:
      return; // 未知の報告は捨てる
  }
  await save(session, events);
}

/**
 * ページ送りは読んでいる証拠なので無操作の判定を延ばし、content scriptにも伝える
 * (送りボタンは最上位のフレームにあり、本文フレームからは操作が見えないため)。
 */
async function onPageTurn(session) {
  session.last_event_at = Date.now();
  await save(session, [eventOf(session, EventType.PAGE_TURN, {})]);
  try {
    await host().send(session.tab_id, { type: 'rs_page_turn' });
  } catch {
    /* 本文フレームが応答しなければそれでよい */
  }
}

/** 30秒ごとの見回り。無操作3分/復帰なし3分の自動終了はここで判定する。 */
async function onWatchdogImpl() {
  const session = await getCurrent();
  if (!session) {
    await host().watchdog(false); // 迷子の見張りを掃除
    return;
  }
  if (session.state === SessionState.ENDED) {
    await settle(session); // 終えるときに記録できなかった分
    return;
  }
  // 窓を閉じた知らせを取りこぼしていたら(SW の停止中など)、最後の記録の時点で閉じる
  const tabAlive = await host().alive(session.tab_id);
  if (!tabAlive) {
    await endSessionImpl(EndReason.CLOSE, { at: session.last_event_at, notify: false });
    return;
  }
  if (Date.now() - session.last_event_at > SESSION.idleTimeoutMs) {
    await endSessionImpl(EndReason.IDLE);
  }
}

/**
 * ブラウザの再起動・拡張の更新で取り残されたセッションを閉じる(service-worker.js の onStartup と
 * onInstalled から)。ページの content script はもう居ないので片付けは頼まず、終わった時刻は
 * 最後の記録の時刻にする(閉じていた間を読書時間や離脱時間に数えない)。
 */
async function recoverImpl() {
  const session = await getCurrent();
  if (!session) return;
  if (session.state === SessionState.ENDED) {
    await settle(session); // 終了処理の途中で止まっていた
    await zoom().restore(session.tab_id, session.zoom);
    return;
  }
  await endSessionImpl(EndReason.CLOSE, { at: session.last_event_at ?? Date.now(), notify: false });
}

/**
 * θ手動ダイヤル(ドッグフーディング用、W3で自動化)。連続値[0, THETA_MAX]。
 * 進行中のセッションがあれば即時反映する — 「θを変えると読書体験が変わる」の確認用。
 * 1ページの長さ(倍率・#33)もその場で掛け直す。
 */
async function setThetaImpl(value) {
  const clamped = Math.min(Math.max(Number(value) || 0, 0), THETA_MAX);
  const state = await getState();
  state.theta = clamped;
  state.day_start_theta = clamped; // 手動設定は1日上限の基準もリセット
  await putState(state);

  const session = await getCurrent();
  if (session && session.state !== SessionState.ENDED) {
    session.theta_base = clamped;
    session.theta = clamped; // 手動時はノイズなしの直値(ダイヤルの体感確認用)
    await noteZoom(session, await zoom().retune(session.tab_id, session.zoom ?? null, clamped));
    await setCurrent(session);
    try {
      await host().send(session.tab_id, { type: 'rs_theta', theta: clamped });
    } catch {
      /* タブが応答しなければ次のセッションから効く */
    }
  }
  return { theta: clamped };
}

/** 補助なし読書時間の週平均(直近4週・分)。ホメオスタットの入力。 */
async function unassistedWeeklyAvgMin(latest) {
  const sessions = [...(await getAllSessions()), latest]; // latest: いま終えた回(まだ書いていない)
  const cutoff = Date.now() - CONTROLLER.homeostatWindowWeeks * 7 * 86_400_000;
  let ms = 0;
  for (const s of sessions) {
    if ((s.started_at ?? 0) < cutoff) continue;
    if ((s.hints_shown ?? 0) === 0 && (s.effects_shown ?? 0) === 0) ms += s.read_ms ?? 0;
  }
  return ms / 60_000 / CONTROLLER.homeostatWindowWeeks;
}

async function escape(session, toDomain) {
  if (session.state !== SessionState.ACTIVE) return;
  session.state = SessionState.ESCAPED;
  session.escaped_at = Date.now();
  session.last_event_at = session.escaped_at;
  session.escapes += 1;
  session.cur_streak_ms = 0; // 離脱で連続は途切れる
  await save(session, [eventOf(session, EventType.TAB_ESCAPE, { to_domain: toDomain })]);
}

async function returnFromEscape(session) {
  if (session.state !== SessionState.ESCAPED) return;
  const now = Date.now();
  const awayMs = now - session.escaped_at;
  // S の素材: 離れていた累計と、すぐ戻った回数
  session.away_total_ms = (session.away_total_ms ?? 0) + awayMs;
  if (awayMs <= STABILITY.quickReturnMs) session.quick_returns = (session.quick_returns ?? 0) + 1;
  session.state = SessionState.ACTIVE;
  session.escaped_at = null;
  session.last_event_at = now;
  await save(session, [eventOf(session, EventType.TAB_RETURN, { away_ms: awayMs })]);
}

// ---- 1本の列に並べる ---------------------------------------------------------
// currentSession を読んで書き戻す処理は、同時に走ると古い写しで上書きし合う(読了の瞬間に
// book_progress・book_end・dwell が重なる、タブを閉じるのと終了ボタンが重なる等)。
// SW の中で1本の列に並べ、1つずつ最後まで走らせる。列の中から公開関数を呼ぶと
// 待ち合って止まるので、中では *Impl を直接呼ぶ。
let queue = Promise.resolve();
function serial(fn) {
  return (...args) => {
    const run = queue.then(() => fn(...args));
    queue = run.catch(() => {});
    return run;
  };
}

export { serial };

// 殻の出来事(拡張ではタブの出来事)を、同じ列の中で核の処理につなぐための口。殻が serial で包んだ中からだけ呼ぶ
export const inner = {
  getCurrent,
  setCurrent,
  escape,
  returnFromEscape,
  endSession: endSessionImpl,
  pageTurn: onPageTurn,
};

export const startSession = serial(startSessionImpl);
// 「計測しますか?」の「はい」(#32)。セッションが無いときだけ始める(ページ側から、ほかのタブの
// セッションを終わらせない)。あれば null。確かめてから始めるまでを列の中で1つにする
export const startSessionIfIdle = serial(async (target) =>
  (await getCurrent().then((s) => s && s.state !== SessionState.ENDED)) ? null : startSessionImpl(target),
);
export const endSession = serial(endSessionImpl);
export const onReport = serial(onReportImpl);
export const onWatchdog = serial(onWatchdogImpl);
export const recoverSession = serial(recoverImpl);
export const setTheta = serial(setThetaImpl);
