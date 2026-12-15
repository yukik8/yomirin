// IndexedDBのeventsストアに入るイベント型。append-only。消すのは全消去のときと、
// 保持期間(config.js の RETENTION)を過ぎた細かい計測(dwell_tick・scroll)だけ。
//
// payloadの中身(設計ドキュメント §4):
//   SESSION_START  { url_domain, article_len_words, level, theta }
//   DWELL_TICK     { visible_paragraph_range }
//   SCROLL         { depth_pct }
//   TAB_ESCAPE     { to_domain }            // ドメインのみ。URL全体とタイトルは保存しない
//   TAB_RETURN     { away_ms }
//   HINT_SHOWN     { hint_id, kind }        // kind: canned | llm
//   HINT_CLICKED   { hint_id }
//   EFFECT_SHOWN   { effect_id }            // turn_fx だけ size・mood・mode も(決まった語だけ・effectDetail)
//   SESSION_END    { reason, read_ms, completion_pct }
export const EventType = {
  SESSION_START: 'session_start',
  DWELL_TICK: 'dwell_tick',
  SCROLL: 'scroll',
  TAB_ESCAPE: 'tab_escape',
  TAB_RETURN: 'tab_return',
  HINT_SHOWN: 'hint_shown',
  HINT_CLICKED: 'hint_clicked',
  EFFECT_SHOWN: 'effect_shown',
  QUIZ_ANSWERED: 'quiz_answered', // { correct }
  QUESTION_ASKED: 'question_asked', // { chars } 文面は入れない(本文は記録層のquestionsのみ)
  SESSION_END: 'session_end',
  THETA_UPDATE: 'theta_update', // { from, to, reason } 制御器の動き(本人には通知しない・分析用)
  PAGE_TURN: 'page_turn', // {} Play ブックスのページ送り(URLの pg= の変化)
  PAGE_READ: 'page_read', // { words, ms, d, turn } めくる前のページでいちばん長く見えていた段落(語数・滞在時間・難しさ0〜1)。速さの素材
  QUIZ_DRAW: 'quiz_draw', // { turn, p, why, hit } めくるたびの突然クイズの抽選(実際に使った確率と、0 のときの理由・#60)
};

// quiz_draw で、確率が 0 になった理由として残してよい語(content/draw.js がこの順に見る):
// θ=0・ほかの演出中・めくりが少ない・出せる問いが無い・前のクイズから間が無い
export const DRAW_WHY = ['theta0', 'busy', 'early', 'no_stock', 'gap'];

// めくりの演出(#42)の記録に残してよい語。ほかの値・ほかの項目は捨てる
const TURN_FX_WORDS = {
  size: ['small', 'medium', 'large'],
  mood: ['plain', 'calm', 'warm', 'sad', 'tense', 'eerie', 'joyful', 'wonder'],
  mode: ['edge', 'full'],
};

/** セッションの中で何ページ目か(めくりの回数。page_read の turn・突然クイズの source_turn と turns_ago)。0 以上の整数だけ。 */
export const turnOf = (v) => (Number.isInteger(v) && v >= 0 && v < 1_000_000 ? v : null);

/** effect_shown の payload から、記録に残すものだけ({ effect_id, ... })。 */
export function effectDetail(payload) {
  const out = { effect_id: payload?.effect_id };
  if (out.effect_id !== 'turn_fx') return out;
  for (const [key, words] of Object.entries(TURN_FX_WORDS)) if (words.includes(payload[key])) out[key] = payload[key];
  return out;
}

/** quiz_draw の payload から、記録に残すものだけ({ turn, p, why, hit })。確率は 0〜1 の数だけ、理由は DRAW_WHY の語だけ。 */
export function drawDetail(payload) {
  const p = payload?.p;
  return {
    turn: turnOf(payload?.turn),
    p: typeof p === 'number' && p >= 0 && p <= 1 ? Math.round(p * 10_000) / 10_000 : null,
    why: DRAW_WHY.includes(payload?.why) ? payload.why : null,
    hit: payload?.hit === true,
  };
}

export const SessionState = {
  IDLE: 'idle',
  ACTIVE: 'active',
  ESCAPED: 'escaped',
  ENDED: 'ended',
};

export const EndReason = {
  MANUAL: 'manual',
  CLOSE: 'close',
  IDLE: 'idle',
};

// content script ⇄ service worker のメッセージ種別。
export const Msg = {
  START_SESSION: 'start_session',
  START_PROMPTED: 'start_prompted', // content(カード)→SW: 本を開いたときの「計測しますか?」の「はい」(#32)。拡張のページ以外から受ける開始はこれだけ
  END_SESSION: 'end_session',
  REPORT: 'report', // content scriptからの計測報告(EventTypeを載せる)
  GET_STATUS: 'get_status',
  GET_MIRROR: 'get_mirror',
  GET_LIBRARY: 'get_library', // 記録層の一覧(読んだもの+クイズ正答)
  SET_THETA: 'set_theta', // θ手動ダイヤル(連続値。ドッグフーディング用、W3で自動化)
  SET_GOAL: 'set_goal', // 週次目標の選択(評価レイヤーのみ。制御器は読まない)
  COMPLETE_ONBOARDING: 'complete_onboarding', // 初回診断+目標選択の確定(θの初期配置)
  QUIZ_REQUEST: 'quiz_request', // content→SW: 段落テキストからクイズ生成(サーバ。本人が本文を送るのをオンにしたときだけ・まだ記録しない)
  QUIZ_SHOWN: 'quiz_shown', // content→SW: クイズを出した。ここで記録層に残し quiz_id を返す
  ASK_REQUEST: 'ask_request', // content→SW: 自分からの問い(道具。1問1答。サーバ・本人が本文を送るのをオンにしたときだけ)
  TRIVIA_REQUEST: 'trivia_request', // content→SW: くまのうんちく(うんちくか本文の同意があれば単語の候補だけをサーバへ・なければ出さない)
  SET_TELEMETRY: 'set_telemetry', // dashboard→SW: 使われ方の要約を送るか(#28)
  FORGET_TELEMETRY: 'forget_telemetry', // dashboard→SW: 送った使われ方の要約をサーバから消す
  WIPE_ALL: 'wipe_all',
};
