// アプリの殻の差し込み口(拡張の extension/src/shell/ports.js にあたる・#74)。読み込むだけで、核の口に
// 設定の置き場(kv)・殻の素性(env)・画面からの頼みごと(ui)を差し込む。アプリの .app を組むとき、
// extension/src/shell/ports.js の道にこのファイルを読み込むだけの1行を置く(mac/scripts/copy-web.sh)。

import { installPorts } from '../../../extension/src/core/ports.js';
import { call, env, sqlite } from './native.js';

installPorts({
  kv: sqlite().kv,
  env: {
    version: () => env().version ?? '0.0.0',
    userAgent: () => env().userAgent ?? 'yomirin-app',
    app: () => env().app ?? 'mac', // Android の殻は名乗る。Mac の殻は名乗らない
  },
  ui: {
    // 拡張の Service Worker へのメッセージにあたる。殻が核へ渡し、返事を返す
    send: (msg) => call('ui.send', msg),
    openUrl: (url) => call('ui.openUrl', url),
    openPage: (name) => call('ui.openPage', name),
  },
});
