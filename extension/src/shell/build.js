// ストア版(Chrome Web Store から入れたもの)の manifest には update_url が付き、
// 開発中(パッケージ化されていない拡張)には付かない。ビルドなしで本番と開発を切り替える目印。
// 開発用の機能(θの手動上書き・デモ・デモデータ投入・開始通知のθ表示)はストア版では出さない。
// 拡張の殻の素性なので、核(core/)ではなくここに置く(#73)。
export const IS_STORE_BUILD = (() => {
  try {
    return 'update_url' in chrome.runtime.getManifest();
  } catch {
    return false;
  }
})();
