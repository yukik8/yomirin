// 核を動かす所の入口(#74)。Mac は JavaScriptCore(JSContext)で動かす: 作るときに tools/apps/bundle.mjs が、ここから
// 読み込みをたどって1つのスクリプトにまとめ、殻が前置き(jsc-prelude.js)のあとで読む。
// 殻の __native.call を、apps/shared/app-shell.js の native にそろえ、できたものを globalThis.yomirin に置く。
// 殻は yomirin.onFront(book)・tick()・onClosed(id)・onTurn(id, session)・fromPage(msg)・fromOverlay(msg, id, session)・
// fromMenu(book)・fromPrompt(id, key)・onUnsure(id)・onBookChanged(id)・start()・end()・onWatchdog()・recover()・overlaySettings() を呼び、返る Promise の値を受け取る。

import { createAppShell } from '../app-shell.js';
import { SESSION } from '../../../extension/src/core/config.js';
import { call, env } from './native.js';
import { nativeFetch } from './fetch.js';

// サーバへの通信は殻から送る(WebView から直に送ると CORS で断られる。殻はよみりんのサーバ以外へ送らない)
globalThis.fetch = nativeFetch;

const app = createAppShell({
  sql: (statement, params, mode) => call('sql', statement, params, mode),
  overlay: {
    attach: (windowId, sessionId) => call('overlay.attach', windowId, sessionId),
    send: (windowId, msg) => call('overlay.send', windowId, msg),
  },
  windowAlive: (windowId) => call('windowAlive', windowId),
  watchdog: (on) => call('watchdog', on),
  indicator: (on) => call('indicator', on),
  idleSeconds: () => call('idleSeconds'),
  version: () => env().version ?? '0.0.0',
  userAgent: () => env().userAgent ?? 'yomirin-app',
  store: env().store,
});

// 殻が最初に1回呼ぶ: 表を作り、前に閉じたときに残っていたセッションを最後の記録の時点で閉じ、
// 鼓動の見回り(tick)を呼ぶ間隔を返す
app.boot = async () => {
  await app.ready;
  // 書けなくても起動はする(今までの記録は見られる)。残りは、次に前の窓が替わったときか、始めるときに閉じる
  // (Android の核に console は無い)
  await app.recover().catch(() => {});
  app.sendLater(); // 待たない(サーバに届かなくても、起動は遅れない)
  return { tickMs: SESSION.dwellTickMs };
};
globalThis.yomirin = app;
