// 本の窓に重ねる窓(#74・アーキテクチャの ㉑㉒)。拡張の演出の部品(content/overlay.js)を、そのまま透明な WebView に載せる。
// 核からの合図は、殻が __overlay(msg) で渡す(拡張の chrome.runtime.onMessage にあたる)。
// いまは終わりの合図(rs_stop)だけ: 読めた回なら「N 分読んだ」を出してから畳む。めくりの演出は段3(#75)から。

import { createOverlay } from '../../../extension/src/content/overlay.js';

const CELEBRATE_MS = 2_800; // 拡張の stop() と同じ
let overlay = createOverlay();
let closing = null;

function done() {
  closing = null;
  overlay.destroy();
  overlay = createOverlay();
  globalThis.__native?.call('overlay.done').catch(() => {});
}

globalThis.__overlay = (msg) => {
  if (msg?.type !== 'rs_stop' || closing) return;
  if (msg.celebrate === true) {
    overlay.celebrate(Number(msg.read_min) || 0);
    closing = setTimeout(done, CELEBRATE_MS);
  } else {
    done();
  }
};
