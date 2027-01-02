// 拡張の殻が、核(core/)の口に chrome の中身を差し込む(#73)。読み込むだけで差し込まれる。
// ここは設定の置き場(kv)・殻の素性(env)・画面からの頼みごと(ui)だけ。Service Worker・ダッシュボード・ポップアップ・
// オンボーディング・内容スクリプトの入口が、最初に読み込む。記録の表(db)は shell/db.js(内容スクリプトは記録を読まない)、
// 本の窓の操作(host)と拡大(zoom)は Service Worker の background/session.js が差し込む。
//
// chrome は呼ぶたびに globalThis から読む(テストが chrome を差し替えられるように。tests/extension/lib/fake-chrome.mjs)。

import { installPorts } from '../core/ports.js';

const local = () => chrome.storage.local;

installPorts({
  kv: {
    get: (keys) => local().get(keys),
    set: (items) => local().set(items),
    remove: (keys) => local().remove(keys),
  },
  env: {
    version: () => chrome.runtime.getManifest().version,
    userAgent: () => navigator.userAgent,
    app: () => 'extension',
  },
  // 画面(ダッシュボード・オンボーディング)からの頼みごと
  ui: {
    send: (msg) => chrome.runtime.sendMessage(msg),
    openUrl: (url) => chrome.tabs.create({ url }),
    openPage: (name) => chrome.tabs.create({ url: chrome.runtime.getURL(`src/${name}/${name}.html`) }),
  },
});
