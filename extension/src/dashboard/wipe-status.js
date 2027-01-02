// 「データを全部消す」のあとに見せる文(#87)。消しきれなかったのに黙っていると、消えたと思われてしまう。
// 失敗の返り方は2通りある: 送る所が例外を投げる(res は null にして渡す)か、{ ok: false } が返る。

/** @param {{ ok?: boolean, deleted?: boolean } | null | undefined} res WIPE_ALL の返事 */
export function wipeStatus(res) {
  // 記録は表を1つずつ消すので、途中で失敗すると一部だけ残ることがある
  if (res?.ok !== true) return '消しきれませんでした。記録が残っているかもしれません。もう一度「データを全部消す」を押してください。';
  if (res.deleted !== true) {
    return 'この端末の記録は消しました。サーバに送った要約には、いまは届かず消せませんでした。次によみりんが起動したときなどに、もう一度消しにいきます。';
  }
  return '';
}
