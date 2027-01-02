// 画面(ダッシュボード・オンボーディング)の言葉のうち、端末で替わるもの(開き方・始め方の案内)を出し分ける。
// HTML に data-app="extension"・"mac"・"android" の版を並べて hidden にしておき、自分の版だけを見せる(「extension mac」のように
// 並べて書けば、両方に見せる)。
// どの端末かは、殻が差し込んだ口(ports.env.app)が答える。

import { ports } from '../core/ports.js';

export function showForApp(root = document) {
  const app = ports.env.app();
  for (const el of root.querySelectorAll('[data-app]')) el.hidden = !el.dataset.app.split(' ').includes(app);
}
