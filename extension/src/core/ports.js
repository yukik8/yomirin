// 核が外に触る口(#73)。核(このフォルダ)は chrome・IndexedDB・ページの DOM に触らず、端末で替わるものは
// ここに差し込まれた口だけを通して使う。差し込むのは端末ごとの殻 — 拡張は src/shell/ports.js と
// background/session.js、Mac・Android のアプリはブリッジ。口はすべて async(ブリッジの向こうでも同じ形で動く)。
//
// 口に入れないもの: Web の標準の機能(fetch・setTimeout・URL・crypto・TextEncoder・structuredClone)は核から
// そのまま使う。Chrome の Service Worker も、アプリの WebView も、テストの Node も持っている。
//
//   db   記録の表(いまの background/store.js の関数。appendEvent・putSession・getState …)。中身は core/db.js。
//        commit は、いくつかの表と kv をまとめて書く(計測の始まりと終わりが途中までで止まらないように・#87)
//   kv   小さな値の置き場(セッションの現在値・本の位置・設定・送り待ち)。get(key | keys) → { key: value }・
//        set({ key: value })・remove(key | keys)。chrome.storage.local と同じ形
//   host 本を開いている窓(拡張ではタブ)の操作。open(target) → 本の見分け { key, page_url, title, domain,
//        site, window_id }(本でなければ投げる)・attach(target, sessionId)(重ねた絵をつなぐ)・send(target, msg)・
//        alive(target) → 真偽・watchdog(on)(30 秒ごとの見張り → onWatchdog)・indicator(on)(計測中の印)
//   zoom 1ページの長さ(#33。Play ブックスのタブの倍率)。apply・retune・reapply・restore・restoreLater・
//        flushRestore。アプリには無い(何もしない)
//   env  殻の素性。version()・userAgent()・app()(extension・mac・android。画面の案内の言葉だけに使う)
//   ui   画面(ダッシュボード・オンボーディング)からの頼みごと。send(msg) → 返事(拡張は Service Worker へ)・
//        openUrl(url)・openPage(name)。核のモジュールは使わない

export const ports = {};

/** 殻が起動の最初に呼ぶ。渡した口だけを置き換える(何度呼んでもよい)。 */
export function installPorts(p) {
  Object.assign(ports, p);
}

/** 拡大の口が無い殻(アプリ)では、何もしない。 */
export const NO_ZOOM = Object.freeze({
  apply: async () => null,
  retune: async (_target, zoom) => zoom ?? null,
  reapply: async () => {},
  restore: async () => {},
  restoreLater: async () => {},
  flushRestore: async () => {},
});
