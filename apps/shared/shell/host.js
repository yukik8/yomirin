// 核を動かす所の入口(#74)。殻(Swift・Kotlin)が、核を動かす JS の場所(隠した WebView か JSContext)で最初に読み込む。
// 殻の __native.call を、apps/shared/app-shell.js の native にそろえ、できたものを globalThis.yomirin に置く。
// 殻は yomirin.onFront(book)・tick()・onClosed(id)・fromPage(msg)・fromOverlay(msg, id)・fromPrompt(id)・start()・
// end()・onWatchdog()・recover() を呼び、返る Promise の値を受け取る。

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

// 殻が鼓動の見回り(tick)を呼ぶ間隔
app.tickMs = SESSION.dwellTickMs;
globalThis.yomirin = app;
export default app;
