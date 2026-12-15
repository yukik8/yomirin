// アプリの殻の差し込み口(拡張の extension/src/shell/build.js にあたる・#74)。App Store に出す版かどうか。
// 開発用の機能(θの手動上書き・デモ・デモデータ投入)は、出す版では出さない。

export const IS_STORE_BUILD = Boolean(globalThis.__yomirin?.store);
