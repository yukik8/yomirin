// 本の窓に重ねる窓(#74・アーキテクチャの ㉑㉒)。核からの合図は、殻が __overlay(msg) で渡す
// (拡張の chrome.runtime.onMessage にあたる)。
// いまは何も描かない。いまの演出(docs/style.md §7: 本文の外の余白にだけ描く・文字のカードは出さない)は
// 本文の枠の位置が要るので、撮って読む段3(#75)で、拡張の margin.js をそのまま載せる。
// ここで受けるのは終わりの合図(rs_stop)だけで、受けたら畳む合図を、どのセッションの終わりかと一緒に殻へ返す。

globalThis.__overlay = (msg) => {
  if (msg?.type !== 'rs_stop') return;
  globalThis.__native?.call('overlay.done', msg.session ?? '').catch(() => {});
};
