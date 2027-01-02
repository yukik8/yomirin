// アプリの WebView(ダッシュボード・オンボーディング・重ねる窓)から殻(Swift・Kotlin)を呼ぶ口(#74)。
// 殻は文書の読み込みの最初に globalThis.__native = { call(method, ...args) → Promise } と、
// globalThis.__yomirin = { version, store, userAgent, app } を置く。ここはその上の薄い包みだけ。

import { sqlitePorts } from '../sqlite-ports.js';

export const call = (method, ...args) => {
  const n = globalThis.__native;
  if (!n?.call) return Promise.reject(new Error('殻がつながっていない(__native が無い)'));
  return n.call(method, ...args);
};

export const env = () => globalThis.__yomirin ?? {};

// 記録の表と設定の置き場は、殻の SQLite を SQL の口で直に使う(核を動かしている所と同じファイル)。
// 使う画面(ダッシュボード・オンボーディング)で初めて作る(核を動かす所は app-shell.js が自分で作る)
let shared = null;
export const sqlite = () => (shared ??= sqlitePorts((statement, params, mode) => call('sql', statement, params, mode)));
