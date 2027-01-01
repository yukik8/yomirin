// 画面・本の上の絵から殻へ来る頼みごとを、殻に依らずに受ける所(#74)。拡張では Service Worker の
// chrome.runtime.onMessage、アプリでは殻の ui.send と重ねる窓からの報告が、ここへ渡す。返すのは返事の値。
//
// 誰から来たかは殻が見分けて ctx に入れる(核は送り元を確かめる手だてを持たない):
//   page      殻自身の画面(拡張のページ・アプリのダッシュボード)からか。PAGE_ONLY の頼みは、これでないと断る
//   from      本の上の絵からなら、その本の窓(拡張はタブ id・アプリは窓 id)。画面からなら null
//   prompted  「計測しますか?」の「はい」が、殻の確かめた送り元から来たか(START_PROMPTED)
//   onStarted 始めたセッションを殻に知らせる(拡張は「たずね済み」の印を付ける)
//   session   本の上の絵が開いたときのセッションの id(アプリだけ。同じ窓で始め直したあとに、前の絵から届いたものを断る)
//   alive     そのセッションがまだ続いているか(アプリだけ。待っている間に終わったら、送らず・残さない)

import { Msg, EventType, SessionState } from './events.js';
import { sha256Hex } from './hash.js';
import {
  GOALS,
  DIAGNOSIS,
  SERVER,
  readServerConsent,
  writeServerConsent,
  writeTelemetryConsent,
  readTextConsent,
  writeTextConsent,
} from './config.js';
import { pickTerms, acceptQuiz, sharesTermWith } from './ai.js';
import {
  serverTrivia,
  serverQuiz,
  serverAnswer,
  resetInstallId,
  flushTelemetry,
  forgetTelemetry,
  dropTelemetryOutbox,
  resetTelemetryHello,
} from './server.js';
import { helloRow } from './telemetry.js';
import {
  startSession,
  startSessionIfIdle,
  endSession,
  getCurrent,
  onReport,
  setTheta,
  getBookPosition,
} from './session.js';
import { buildMirror } from './mirror.js';
import { buildLibrary } from './library.js';
import {
  wipeAll,
  getState,
  putState,
  getAllSessions,
  getQuizByHash,
  addQuiz,
  addQuestion,
  appendEvent,
} from './db.js';
import { ports } from './ports.js';

// 殻自身の画面だけが頼める(本の上の絵からは受けない — 読んでいるページに入ったスクリプトから、
// 全消去やθの書き換えをさせない)
export const PAGE_ONLY = new Set([
  Msg.START_SESSION,
  Msg.END_SESSION,
  Msg.SET_THETA,
  Msg.COMPLETE_ONBOARDING,
  Msg.SET_GOAL,
  Msg.WIPE_ALL,
  Msg.GET_LIBRARY,
  Msg.GET_MIRROR,
  Msg.SET_TELEMETRY,
  Msg.FORGET_TELEMETRY,
]);

/** いま計測中のセッション(終える途中のものは入れない)。 */
async function measuring() {
  const current = await getCurrent();
  return current?.state === SessionState.ENDED ? null : current;
}

/**
 * 生成の依頼は、いま計測中の本の窓からだけ受ける(セッション外・別の窓からは何も作らない —
 * 終わった後に届いた先読みも含めて)。条件に合わなければ null。
 */
async function sessionOf({ from, session, alive = () => true }) {
  const current = await getCurrent();
  if (!current || current.state === SessionState.ENDED || from == null || !alive()) return null;
  if (session !== undefined && session !== current.session_id) return null;
  return from === current.tab_id ? current : null;
}

/**
 * @param {{ store?: boolean }} opts store: ストア版(App Store・Chrome ウェブストア)か。開発用の頼みを断る
 */
export function createHandlers({ store = false } = {}) {
  /** 環境の行(hello)の中身(#28)。版・ストア版か・端末のメジャー版・θ の初期値・目標・うんちくの同意だけ。 */
  async function helloNow() {
    const state = await getState();
    return helloRow({
      ext: ports.env.version(),
      store,
      userAgent: ports.env.userAgent(),
      theta0: state.theta0,
      goal: state.goal,
      trivia: await readServerConsent(),
    });
  }

  /**
   * 使われ方の要約を送る(#28・server.js)。読書中は送らない(読書を遅くしない・計測の範囲を広げない)。
   * 同意が無ければ、消してほしい ID だけを送る。届かなければ送り待ちに残り、次の機会に送り直す。
   */
  async function sendTelemetry() {
    if (await getCurrent()) return;
    await flushTelemetry({ hello: helloNow });
  }
  const sendTelemetryLater = () => {
    sendTelemetry().catch(() => {});
  };

  /** 頼みごと1つに返事を返す。投げたときは { ok:false, error } にする。 */
  async function handle(msg, ctx = {}) {
    try {
      return await handleImpl(msg, ctx);
    } catch (err) {
      return { ok: false, error: String(err?.message ?? err) };
    }
  }

  async function handleImpl(msg, ctx) {
    if (PAGE_ONLY.has(msg?.type) && !ctx.page) return { ok: false, error: 'forbidden' };
    const alive = ctx.alive ?? (() => true);
    switch (msg?.type) {
      case Msg.START_SESSION: {
        const session = await startSession(msg.tabId ?? ctx.from);
        // 画面から始めた本は、終えたあとにめくっても「計測しますか?」とたずねない
        await Promise.resolve(ctx.onStarted?.(session)).catch(() => {});
        return { ok: true, session };
      }
      case Msg.START_PROMPTED: {
        // 本を開いたときの「計測しますか?」の「はい」(#32)。殻の画面以外から受ける開始は、これだけ。
        // 送り元を殻が確かめていて、最初の設定が済んでいるときだけ。セッションがあれば何もしない
        // (本の上の絵からほかのセッションを終わらせない)
        if (!ctx.prompted || ctx.from == null || !(await getState()).onboarded_at) {
          return { ok: false, error: 'forbidden' };
        }
        const session = await startSessionIfIdle(ctx.from);
        if (!session) return { ok: false, error: 'ほかの本で計測しています' };
        await Promise.resolve(ctx.onStarted?.(session)).catch(() => {});
        return { ok: true };
      }
      case Msg.END_SESSION: {
        const ended = await endSession(msg.reason);
        return { ok: true, session: ended };
      }
      case Msg.REPORT:
        await onReport(msg.event, msg.payload ?? {}, ctx.from ?? null, ctx.session);
        return { ok: true };

      case Msg.GET_STATUS:
        return { ok: true, session: await measuring(), state: await getState() };

      case Msg.GET_LIBRARY:
        return { ok: true, library: await buildLibrary() };

      case Msg.SET_THETA:
        // 開発用(θの手動上書き)。ストア版では受けない — θを動かすのは読書の実績だけ
        if (store) {
          return { ok: false, error: 'forbidden' };
        }
        return { ok: true, ...(await setTheta(msg.theta)) };

      case Msg.COMPLETE_ONBOARDING: {
        // 診断スコア→初期θのルックアップと保存。
        // 既にセッション実績かオンボーディング完了があるプロファイルでは、θを上書き
        // しない(進行中の漸減を診断のやり直しで壊さない)。目標と回答は常に更新する。
        // 各問 0〜2 点の整数に丸める(小数や範囲外で θ の表引きが壊れないように)
        const answers = Array.isArray(msg.answers)
          ? msg.answers.slice(0, 4).map((v) => Math.min(2, Math.max(0, Math.round(Number(v) || 0))))
          : [];
        const score = answers.reduce((a, v) => a + v, 0);
        const state = await getState();
        const sessions = await getAllSessions();
        const fresh = sessions.length === 0 && !state.onboarded_at;
        if (fresh) {
          const table = DIAGNOSIS.thetaByScore;
          state.theta = table[Math.min(Math.max(score, 0), table.length - 1)];
          state.day_start_theta = state.theta;
          state.theta0 = state.theta; // 診断で置いた初期値(使われ方の要約の hello に載せる。制御器は読まない)
        }
        state.diag_answers = answers;
        if (typeof msg.goal === 'string' && msg.goal in GOALS) state.goal = msg.goal;
        state.onboarded_at = state.onboarded_at ?? Date.now();
        await putState(state);
        // 外へ送るかどうかは本人が最後の画面で選んだもの(本文を AI のサーバに送る・使われ方の要約)
        if (typeof msg.text === 'boolean') await writeTextConsent(msg.text);
        if (typeof msg.trivia === 'boolean') await writeServerConsent(msg.trivia);
        if (typeof msg.telemetry === 'boolean') await writeTelemetryConsent(msg.telemetry);
        if (msg.telemetry === false) await dropTelemetryOutbox();
        // θ の初期値と目標が決まったので、環境の行(hello)を積み直して送る(同意があれば)
        await resetTelemetryHello();
        sendTelemetryLater();
        return { ok: true, theta_applied: fresh };
      }

      case Msg.SET_GOAL: {
        // 週次目標(評価レイヤー)。stateへの書き込みはSW経由に揃える(制御器との競合回避)。
        // 制御器はgoalを読まないので、θの力学には一切影響しない。
        const goal = typeof msg.goal === 'string' && msg.goal in GOALS ? msg.goal : null;
        const state = await getState();
        state.goal = goal;
        await putState(state);
        return { ok: true, goal };
      }

      case Msg.GET_MIRROR:
        return { ok: true, mirror: await buildMirror() };

      case Msg.QUIZ_REQUEST: {
        // クイズ生成。読み終えたページの本文からサーバで作る — 本人が「本文を AI のサーバに送る」を
        // オンにしたときだけ。作れなければ静かに諦め、content 側は何も出さない — クイズの都合で読書を壊さない。
        const current = await sessionOf(ctx);
        const text = (msg.paragraph_text ?? '').trim().slice(0, 2000);
        if (!current || text.length < 60) {
          return { ok: false, error: 'no-material' };
        }
        // 同じ段落から作って出したことのあるクイズがあれば、それをもう一度出す(作り直さない)
        const hash = await sha256Hex(text);
        const existing = await getQuizByHash(hash).catch(() => null);
        const focus = String(msg.focus_text ?? '').trim().slice(0, 600);
        if (!existing && !(await readTextConsent())) {
          return { ok: false, error: 'text-off' };
        }
        const quiz = existing ? acceptQuiz(existing) : await serverQuiz(text, focus, alive);
        if (!quiz || !alive()) {
          return { ok: false, error: 'unavailable' };
        }
        // 記録はまだしない: 先に作っておくだけで、出さずに終わることがある。出したときに QUIZ_SHOWN で残す
        return { ok: true, quiz, source: existing ? 'saved' : 'server' };
      }

      case Msg.QUIZ_SHOWN: {
        // 突然クイズを出した。ここで初めて記録層に残す(出した時点の本のページと一緒に)。
        // 回答の記録(QUIZ_ANSWERED)は返した quiz_id に付く
        const current = await sessionOf(ctx);
        const text = (msg.paragraph_text ?? '').trim().slice(0, 2000);
        const quiz = acceptQuiz(msg.quiz);
        if (!current || !quiz || text.length < 60) {
          return { ok: false, error: 'no-material' };
        }
        const hash = await sha256Hex(text);
        const existing = await getQuizByHash(hash).catch(() => null);
        if (existing) {
          return { ok: true, quiz_id: existing.quiz_id };
        }
        const pos = await getBookPosition();
        if (!alive()) return { ok: false, error: 'no-session' };
        const quizId = await addQuiz({
          page_id: current.page_id ?? null,
          paragraph_hash: hash,
          paragraph_excerpt: text.slice(0, 80),
          // 出したときのページと総ページ数(総ページ数は倍率で変わる。本棚で今の尺度に換算する・#33)
          book_page: pos?.page ?? null,
          book_total: pos?.total ?? null,
          question: quiz.question,
          choices: quiz.choices,
          answer_index: quiz.answer_index,
          created_at: Date.now(),
        });
        return { ok: true, quiz_id: quizId };
      }

      case Msg.ASK_REQUEST: {
        // 自分からの問い(道具カテゴリ・1問1答)。答えはサーバで作る — 本人が「本文を AI のサーバに送る」を
        // オンにしたときだけ。回答に演出はつけない(質問をレバーにしない)。制御器にも一切入れない。
        const current = await sessionOf(ctx);
        if (!current) {
          return { ok: false, error: 'no-session' };
        }
        const question = String(msg.question ?? '').slice(0, 300);
        const selection = String(msg.selection ?? '').slice(0, 500);
        const context = Array.isArray(msg.context)
          ? msg.context
              .slice(0, 8)
              .map((c) => ({ i: Number(c?.i) || 0, text: String(c?.text ?? '').slice(0, 800) }))
          : [];
        if (!question.trim()) {
          return { ok: false, error: 'empty' };
        }
        if (!(await readTextConsent())) {
          return { ok: false, error: 'text-off' };
        }
        // 本文を選んで問うた・問いの言葉が本文と重なるなら、本についての問い。そうでなければ、
        // 本と関係のない頼みごとか(コードを書いて等)を、答えと同じ1回の呼び出しでサーバに決めさせる
        const known = Boolean(selection.trim()) || sharesTermWith(question, context.map((c) => c.text).join('\n'));
        const res = await serverAnswer({ question, selection, context, judge: !known, alive });
        if (!res || !alive()) {
          return { ok: false, error: 'unavailable' };
        }
        if (res.off_topic) {
          // 本と関係のない頼みごと(コードを書いて等)には答えない。問いの記録にも復習にも入れない
          return { ok: false, error: 'off-topic' };
        }
        // 計測層には文字数だけ(層の分離: 文面は記録層のquestionsにのみ置く)
        try {
          await appendEvent(current.session_id, EventType.QUESTION_ASKED, {
            chars: question.length,
          });
          const pos = await getBookPosition();
          await addQuestion({
            page_id: current.page_id ?? null,
            session_id: current.session_id,
            // 問いを投げた時点の本のページ(と総ページ数)と、選んでいた箇所(本人が指したところ)
            book_page: pos?.page ?? null,
            book_total: pos?.total ?? null,
            selection: selection.trim() || null,
            question,
            answer: res.answer,
            created_at: Date.now(),
          });
        } catch {
          /* 記録失敗は回答を妨げない */
        }
        return { ok: true, answer: res.answer, source_index: res.source_index };
      }

      case Msg.TRIVIA_REQUEST: {
        // くまのうんちく(読み終えたページから・道具ではなく演出の一部)。
        // 本人の同意(うんちくの単語・本文を AI のサーバに送る のどちらか。単語は本文より少ない)があれば、
        // 端末で本文から選んだ「単語の候補」だけをサーバへ送り、辞書・事典の知識が確かなモデルに話させる
        // (本文・書名・URL は送らない)。同意が無い・サーバが黙った・届かないときは ok:false で何も出さない。
        // 文面は記録層にも計測層にも残さない(出したことだけを content 側が計測層に報告する)。
        const current = await sessionOf(ctx);
        const text = (msg.paragraph_text ?? '').trim().slice(0, 2000);
        if (!current || text.length < 60) {
          return { ok: false, error: 'no-material' };
        }
        const trivia = (await readServerConsent()) || (await readTextConsent())
          ? await serverTrivia(pickTerms(text, { max: SERVER.maxTerms, maxChars: SERVER.maxTermChars }), alive)
          : null;
        return trivia && alive() ? { ok: true, trivia } : { ok: false, error: 'unavailable' };
      }

      case Msg.SET_TELEMETRY: {
        // 使われ方の要約を送るか(ダッシュボード)。オフにしたら、積んでいたものも送らない
        const on = msg.on === true;
        await writeTelemetryConsent(on);
        if (on) sendTelemetryLater();
        else await dropTelemetryOutbox();
        return { ok: true, on };
      }

      case Msg.FORGET_TELEMETRY:
        // 送ったものを消す(ダッシュボード)。サーバの行を消し、次からは新しい ID で送る
        return { ok: true, deleted: await forgetTelemetry() };

      case Msg.WIPE_ALL: {
        // 終了処理が失敗しても(記録の書き込みエラー等)、消去はやり切る。サーバに送った使われ方の要約も消す
        // (届かなければ、消してほしい ID だけを残して、次の起動で送り直す)
        const deleted = await forgetTelemetry(async () => {
          await endSession('manual').catch(() => {});
          await wipeAll();
          await resetInstallId().catch(() => {});
        });
        return { ok: true, deleted };
      }

      default:
        return { ok: false, error: 'unknown message' };
    }
  }

  return { handle, sendTelemetryLater, helloNow };
}
