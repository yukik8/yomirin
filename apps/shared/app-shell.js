// アプリ(Mac・Android)の殻が共有する JS(#74)。殻(Swift・Kotlin)は端末の出来事をここへ渡すだけにし、
// 核の離脱・戻り・鼓動・終わりと「計測しますか?」への直し方は、ここで1つに決める(拡張の background/session.js に
// あたる所)。核の口(db・kv・host・env)もここで差し込む。
//
// 殻から来るもの(アーキテクチャの API):
//   ① onFront(book)       前の窓が替わった。book は本の窓 { window_id, site, title, key } か null(本でない。題は渡さない)
//   ⑭ 鼓動の見回り        計測中で本の窓が前のときだけ、殻に「最後の操作からの秒」をたずねる(セッションの外では聞かない)
//      onClosed(window_id) 本の窓が閉じた
//      start(window_id)    メニューの「読む」・「計測しますか?」の「はい」
//
// 殻に頼むもの(native):
//   sql(statement, params, mode)          SQLite(sqlite-ports.js)
//   overlay.attach(window_id, session_id)  本の窓に重ねる窓を出す / overlay.send(window_id, msg) 合図を送る
//   windowAlive(window_id) → 真偽          / watchdog(on) 30 秒ごとに onWatchdog を呼ぶ / indicator(on) 計測中の印
//   idleSeconds() → 最後の操作からの秒      / version() / userAgent()

import { installPorts } from '../../extension/src/core/ports.js';
import * as core from '../../extension/src/core/session.js';
import { EventType, EndReason, SessionState } from '../../extension/src/core/events.js';
import { SESSION, readStartPrompt } from '../../extension/src/core/config.js';
import { sqlitePorts } from './sqlite-ports.js';

export function createAppShell(native) {
  const { db, kv, ready } = sqlitePorts(native.sql);
  const books = new Map(); // 窓 id → 本(このアプリの起動の間だけ。題は端末の外へ出ない)
  const asked = new Set(); // 「計測しますか?」をたずねた本(起動ごとに1回。拡張の storage.session と同じ)
  let front = null; // 前にある本の窓 id(本でなければ null)

  installPorts({
    db,
    kv,
    host: {
      open: async (target) => {
        const b = books.get(target);
        if (!b) throw new Error('本を前に出してから始めてください');
        return { key: b.key, page_url: b.key, title: b.title, domain: null, site: b.site, window_id: target };
      },
      attach: (target, sessionId) => native.overlay.attach(target, sessionId),
      send: (target, msg) => native.overlay.send(target, msg),
      alive: (target) => native.windowAlive(target),
      watchdog: (on) => native.watchdog(on),
      indicator: (on) => native.indicator(on),
    },
    env: { version: () => native.version(), userAgent: () => native.userAgent() },
  });

  /**
   * ① 前の窓が替わった。計測中なら、セッションの窓に戻れば戻り、ほかへ移れば離脱(行き先は記録しない)。
   * 計測していなければ、本の窓が初めて前に来たときだけ { prompt: 本 } を返す(殻が「計測しますか?」を出す)。
   */
  const onFront = core.serial(async (book) => {
    if (book) books.set(book.window_id, book);
    front = book?.window_id ?? null;
    const s = await core.inner.getCurrent();
    if (s && s.state !== SessionState.ENDED) {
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
    if (!s || s.state !== SessionState.ACTIVE || front !== s.tab_id) return false;
    const idle = Number(await native.idleSeconds());
    if (!(idle * 1000 <= SESSION.pagedActivityWindowMs)) return false;
    await core.onReport(EventType.DWELL_TICK, {}, s.tab_id);
    return true;
  }

  /** 本の窓が閉じた。計測中の窓なら終わる。 */
  const onClosed = core.serial(async (windowId) => {
    books.delete(windowId);
    if (front === windowId) front = null;
    const s = await core.inner.getCurrent();
    if (s && s.state !== SessionState.ENDED && s.tab_id === windowId) await core.inner.endSession(EndReason.CLOSE);
  });

  return {
    ready,
    onFront,
    tick,
    onClosed,
    /** メニューの「読む」(前の本の窓で始める。前が本でなければ投げる)・「計測しますか?」の「はい」。 */
    start: (windowId = front) => {
      if (windowId == null) return Promise.reject(new Error('本を前に出してから始めてください'));
      return core.startSession(windowId);
    },
    startIfIdle: (windowId) => core.startSessionIfIdle(windowId),
    end: () => core.endSession(EndReason.MANUAL),
    onWatchdog: () => core.onWatchdog(),
    recover: () => core.recoverSession(),
    /** 重ねた絵からの報告(クイズの答え・演出を出した …)。from はその絵の窓 id。 */
    report: (event, payload, from) => core.onReport(event, payload, from),
    getCurrent: () => core.getCurrent(),
    setTheta: (value) => core.setTheta(value),
    db,
    kv,
  };
}
