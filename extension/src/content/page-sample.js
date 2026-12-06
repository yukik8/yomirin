// 読む速さの標本(page_read)の、1ページ分の語数と滞在時間(#65)。
//
// めくりの合図(SW からの rs_page_turn)は、タブの URL の変化から来るので、新しいページが出たあとに届くことがある。
// そのときには前のページの段落はもう見えておらず、新しいページの段落もまだ監視に入っていない。届いた瞬間に見えて
// いる段落で数えると 0 語になり、本物の Play ブックスでは標本が一つも残らなかった。
// だから、見えている段落が変わるたびに控えておき、めくりの合図では「そのページでいちばん長く見えていた段落」の
// 語数を使う。最大の語数にしないのは、前後のページが一瞬重なって見える間(数十ms)の語数を拾わないため。
// 合図が早く届いても遅く届いても、ページの切れ目の前後に挟まる一瞬は、読んでいた十数秒に負ける。
// DOM にも chrome にも触らない(node でテストできる)

/**
 * @param {() => number} now 時刻(ms)。テストでは差し替える
 */
export function createPageSampler(now = Date.now) {
  let startedAt = now(); // このページを開いた時刻(前のめくりの合図)
  let interrupted = false; // このページの間に、タブが隠れたか(離脱を挟んだページは標本にしない)
  let cur = { at: startedAt, words: 0, idxs: [] }; // いま見えている段落と、そう見え始めた時刻
  let held = new Map(); // 語数 → { ms, idxs }: このページの間に、その段落が見えていた時間の合計

  function close(t) {
    if (cur.words <= 0) return;
    const h = held.get(cur.words);
    if (h) h.ms += t - cur.at;
    else held.set(cur.words, { ms: t - cur.at, idxs: cur.idxs });
  }

  return {
    /** このページを開いた時刻(読む速さに合わせた出し方の起点)。 */
    get startedAt() {
      return startedAt;
    },

    /**
     * 見えている段落が変わった。
     * @param {number} words いま見えている段落の語数
     * @param {number[]} idxs いま見えている段落の番号(難しさを後で測る)
     */
    see(words, idxs) {
      const t = now();
      close(t);
      cur = { at: t, words, idxs };
    },

    /** タブが隠れた。 */
    hide() {
      interrupted = true;
    },

    /**
     * めくった。前のページの標本を返し、次のページを始める。いま見えている段落は、次のページの最初の様子として
     * 数え直す(合図が新しいページより先に届いたときは、少しの間だけ前のページが残る)。
     * @returns {{ words: number, ms: number, idxs: number[], heldMs: number, interrupted: boolean }}
     *   words: いちばん長く見えていた段落の語数(見えた段落が無ければ 0)/ ms: 前のめくりからの時間 /
     *   heldMs: その段落が見えていた時間
     */
    cut() {
      const t = now();
      close(t);
      let best = null;
      for (const [words, h] of held) {
        if (!best || h.ms > best.heldMs) best = { words, heldMs: h.ms, idxs: h.idxs };
      }
      const sample = {
        words: best?.words ?? 0,
        ms: t - startedAt,
        idxs: best?.idxs ?? [],
        heldMs: best?.heldMs ?? 0,
        interrupted,
      };
      startedAt = t;
      interrupted = false;
      held = new Map();
      cur = { ...cur, at: t };
      return sample;
    },
  };
}
