// アプリ(Mac・Android)の殻が共有する JS(#74)。殻(Swift・Kotlin)は端末の出来事をここへ渡すだけにし、
// 核の離脱・戻り・鼓動・終わりと「計測しますか?」への直し方は、ここで1つに決める(拡張の background/session.js に
// あたる所)。核の口(db・kv・host・env)もここで差し込む。
//
// 殻から来るもの(アーキテクチャの API):
//   ① onFront(book)       前の窓が替わった。book は本の窓 { window_id, site, title, key } か null(本でない。題は渡さない)
//   ⑭ 鼓動の見回り        計測中で本の窓が前のときだけ、殻に「最後の操作からの秒」をたずねる(セッションの外では聞かない)
//      onClosed(window_id, at) 本の窓が閉じた。at は閉じた時刻(ms。無ければいま)
//      onTurn(window_id, session_id) 本の窓でめくった(殻が撮ったコマで見つけ、始めた本のままだと確かめた・#75)。
//                          計測中の窓なら、記録してから本の上の絵に知らせる。Android は、始めた本のままかを
//                          まだ確かめずに渡す(だから、めくりの記録は時間・離脱・θ などに使わない・#79)
//      overlaySettings()   本の上の絵が始めにたずねる、θ 以外の設定(デモ・めくりの演出の置き場所)
//      onUnsure(window_id) 計測中の窓の本が、始めた本のままか確かめられない(次の onFront まで数えない。離脱にもしない)
//      onBookChanged(window_id) 計測中の窓で別の本を開いた(前の本の計測を終える)
//      fromMenu(book)      メニューの「読む」/ fromPrompt(window_id, key) 「計測しますか?」の「はい」(どちらも最初の設定のあとだけ)
//      fromPage(msg)       画面(ダッシュボード・オンボーディング)からの頼み
//      fromOverlay(msg, window_id, session_id) 本の上の絵から。前のセッションの絵から遅れて届いたものは受けない
//
// 殻に頼むもの(native):
//   sql(statement, params, mode)          SQLite(sqlite-ports.js)
//   overlay.attach(window_id, session_id)  本の窓に重ねる窓を出す / overlay.send(window_id, msg) 合図を送る
//   windowAlive(window_id) → 真偽          / watchdog(on) 30 秒ごとに onWatchdog を呼ぶ / indicator(on) 計測中の印
//   idleSeconds() → 最後の操作からの秒(分からなければ null。その間は数えない)/ version() / userAgent()

import { installPorts } from '../../extension/src/core/ports.js';
import * as core from '../../extension/src/core/session.js';
import { EventType, EndReason, SessionState, Msg } from '../../extension/src/core/events.js';
import { createHandlers } from '../../extension/src/core/handlers.js';
import { SESSION, readStartPrompt, readDemoFlag, readTurnFxMode } from '../../extension/src/core/config.js';
import { sqlitePorts } from './sqlite-ports.js';
import { importExtensionExport } from './import.js';

export function createAppShell(native) {
  const { db, kv, ready, restore } = sqlitePorts(native.sql);
  const books = new Map(); // 窓 id → 本(このアプリの起動の間だけ。題は端末の外へ出ない)
  const asked = new Set(); // 「計測しますか?」をたずねた本(起動ごとに1回。拡張の storage.session と同じ)
  let front = null; // 前にある本の窓 id(本でなければ null)
  let unsure = null; // 本を確かめられない窓 id(確かめられるまで数えない)
  let mine = null; // この起動で始めた、いちばん新しいセッションの id(終えたあとも持つ。これと違えば、前の起動の残り)
  let live = null; // いま計測中のセッションの id。終わりを頼まれたら、片付けを待たずに null(遅れた送信を止める)
  // 始めた本は、終えたあとに前へ戻しても「計測しますか?」とたずねない
  const markAsked = (session) => void asked.add(session.page_url);

  installPorts({
    db,
    kv,
    host: {
      open: async (target) => {
        const b = books.get(target);
        if (!b) throw new Error('本を前に出してから始めてください');
        return { key: b.key, page_url: b.key, title: b.title, domain: null, site: b.site, window_id: target };
      },
      attach: async (target, sessionId) => {
        await native.overlay.attach(target, sessionId); // 殻が断れば投げ、核はセッションを残さない
        live = sessionId;
        mine = sessionId;
      },
      send: (target, msg) => native.overlay.send(target, msg),
      alive: (target) => native.windowAlive(target),
      watchdog: (on) => native.watchdog(on),
      indicator: (on) => {
        if (!on) live = null;
        return native.indicator(on);
      },
    },
    env: { version: () => native.version(), userAgent: () => native.userAgent() },
  });

  // 頼みごとの中身は核(core/handlers.js)。ここは送り元を分けて渡すだけ
  const { handle, sendTelemetryLater } = createHandlers({ store: Boolean(native.store) });
  // 閉じたあと: 使われ方の要約を送る(同意があれば)。無操作で閉じたら、また前に来たときにたずねる(#32)
  core.onSessionEnded((session, reason) => {
    if (reason === EndReason.IDLE) asked.delete(session.page_url);
    sendTelemetryLater();
  });

  /**
   * 前の起動で計測したまま残ったセッションを、最後の記録の時点で閉じる。ふつうは起動のとき(recover)に済んでいて、
   * そこで失敗したときだけ残る。残すと「ほかの本で計測しています」と断り続け、いまの離脱も付く。
   */
  const closeLeftover = async () => {
    const s = await core.inner.getCurrent();
    // 終える途中で止まったもの(記録できなかった)は、いつのものでも続きを済ませる。まだ書けなければ、次の機会に残す
    if (s?.state === SessionState.ENDED) return void (await core.inner.endSession(EndReason.CLOSE).catch(() => {}));
    if (!s || s.session_id === mine) return;
    await core.inner.endSession(EndReason.CLOSE, { at: s.last_event_at, notify: false });
  };

  /**
   * ① 前の窓が替わった。計測中なら、セッションの窓に戻れば戻り、ほかへ移れば離脱(行き先は記録しない)。
   * 同じ窓でも本が替わっていれば、前の本の計測を終える(拡張で、計測中のタブが別の本へ移ったときと同じ)。
   * 計測していなければ、本の窓が初めて前に来たときだけ { prompt: 本 } を返す(殻が「計測しますか?」を出す)。
   */
  const onFront = core.serial(async (book) => {
    if (book) books.set(book.window_id, book);
    front = book?.window_id ?? null;
    unsure = null;
    await closeLeftover();
    const s = await core.inner.getCurrent();
    if (s && s.state !== SessionState.ENDED && book && front === s.tab_id && book.key !== s.page_url) {
      live = null;
      await core.inner.endSession(EndReason.CLOSE);
    } else if (s && s.state !== SessionState.ENDED) {
      if (front != null && front === s.tab_id) await core.inner.returnFromEscape(s);
      else await core.inner.escape(s, null);
      return null;
    }
    if (!book || asked.has(book.key) || !(await readStartPrompt())) return null;
    asked.add(book.key);
    return { prompt: { window_id: book.window_id, title: book.title } };
  });

  /**
   * ⑭ 鼓動の見回り(SESSION.dwellTickMs ごと)。読書時間の操作的定義は Play ブックスと同じ: 本の窓が前にあり、
   * 直近 SESSION.pagedActivityWindowMs 以内に操作がある間。殻に操作からの秒をたずねるのは、計測中で本の窓が前のときだけ。
   */
  async function tick() {
    const s = await core.getCurrent();
    if (!s || s.state !== SessionState.ACTIVE || front !== s.tab_id || unsure === s.tab_id) return false;
    const idle = await native.idleSeconds();
    // null は「分からない」(Number(null) は 0 = 「いま操作した」になってしまう)
    if (idle == null || !(Number(idle) * 1000 <= SESSION.pagedActivityWindowMs)) return false;
    if (unsure === s.tab_id) return false; // たずねている間に、確かめられなくなった
    await core.onReport(EventType.DWELL_TICK, {}, s.tab_id);
    return true;
  }

  /** 本の窓が閉じた。計測中の窓なら終わる。 */
  const onClosed = core.serial(async (windowId, at = Date.now()) => {
    books.delete(windowId);
    if (front === windowId) front = null;
    const s = await core.inner.getCurrent();
    if (!s || s.state === SessionState.ENDED || s.tab_id !== windowId) return;
    live = null;
    await core.inner.endSession(EndReason.CLOSE, { at });
  });

  /**
   * めくった(#75)。拡張で Play ブックスのページ送りを見たときと同じく、無操作の判定を延ばして記録し、
   * 本の上の絵に rs_page_turn を送る。計測中の窓が前にあるときだけ(離脱中・本を確かめられない間のめくりは数えない)。
   */
  const onTurn = core.serial(async (windowId, sessionId) => {
    const s = await core.inner.getCurrent();
    if (!s || s.state !== SessionState.ACTIVE || s.tab_id !== windowId || front !== windowId || unsure === windowId) return false;
    if (sessionId !== undefined && (s.session_id !== sessionId || live !== sessionId)) return false;
    await core.inner.pageTurn(s);
    return true;
  });

  /** 計測中の窓の本が確かめられない。次の onFront まで数えない(推し量って前の本に付けない)。 */
  const onUnsure = core.serial(async (windowId) => {
    unsure = windowId;
  });

  /** 計測中の窓で別の本を開いた(新しい本が何かは渡さない)。前の本の計測を終える。 */
  const onBookChanged = core.serial(async (windowId) => {
    books.delete(windowId);
    if (front === windowId) front = null;
    const s = await core.inner.getCurrent();
    if (!s || s.state === SessionState.ENDED || s.tab_id !== windowId) return false;
    live = null;
    await core.inner.endSession(EndReason.CLOSE);
    return true;
  });

  /** 始めるのは、最初の設定が済んでいて、たずねた本がまだ前にあり、ほかに計測していないときだけ。 */
  const fromPrompt = async (windowId, key) => {
    await core.serial(closeLeftover)();
    const b = books.get(windowId);
    const s = await core.getCurrent(); // 終える途中のものは、始めるときに核が済ませる
    if ((!s || s.state === SessionState.ENDED) && (front !== windowId || !b || (key != null && b.key !== key))) {
      return { ok: false, error: 'not-front' };
    }
    return handle({ type: Msg.START_PROMPTED }, { from: windowId, prompted: true, onStarted: markAsked });
  };

  return {
    ready,
    onFront,
    onUnsure,
    onBookChanged,
    onTurn,
    overlaySettings: async () => ({ demo: await readDemoFlag(), turn_mode: await readTurnFxMode() }),
    tick,
    onClosed,
    /** メニューの「読む」。book は殻が見分けた、前の本の窓。 */
    fromMenu: (book) => {
      books.set(book.window_id, book);
      front = book.window_id;
      unsure = null;
      return fromPrompt(book.window_id, book.key);
    },
    /** 前の本の窓で始める(前が本でなければ投げる)。 */
    start: async (windowId = front) => {
      if (windowId == null) throw new Error('本を前に出してから始めてください');
      await core.serial(closeLeftover)();
      const session = await core.startSession(windowId);
      markAsked(session);
      return session;
    },
    /** 「計測しますか?」の「はい」。 */
    fromPrompt,
    /** 画面(ダッシュボード・オンボーディング)からの頼み。拡張のページからのメッセージにあたる。 */
    fromPage: (msg) => handle(msg, { page: true, from: null, onStarted: markAsked }),
    /** 本の上の絵(重ねる窓)からの頼み。全消去・θ の書き換え・開始は受けない。生成の依頼は計測中の窓からだけ。 */
    fromOverlay: (msg, windowId, sessionId) =>
      handle(msg, {
        page: false,
        from: windowId,
        ...(sessionId === undefined ? {} : { session: sessionId, alive: () => live === sessionId }),
      }),
    end: () => {
      live = null;
      return core.endSession(EndReason.MANUAL);
    },
    onWatchdog: () => core.onWatchdog(),
    recover: () => core.recoverSession(),
    /** 起動のとき: 届かなかった使われ方の要約と、サーバの行を消す頼みを送り直す(拡張の onStartup と同じ)。 */
    sendLater: () => sendTelemetryLater(),
    getCurrent: () => core.getCurrent(),
    /** 拡張の書き出しを取り込む(計測中は断る。アプリに記録があれば断る)。 */
    importExport: core.serial(async (data) => {
      // 核の処理と同じ列に並べる(取り込みの transaction の間に計測が始まって、その記録が巻き込まれないように)
      if (await core.inner.getCurrent()) return { ok: false, error: 'measuring' };
      return importExtensionExport({ db, restore }, data);
    }),
    setTheta: (value) => core.setTheta(value),
    db,
    kv,
  };
}
