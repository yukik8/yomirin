// めくるたびの突然クイズの抽選(#60)。出る確率は「0.25 × θ/8」だけでは決まらない。ストックがあるか・前のクイズから
// 2 分空いたか・めくりの回数・ほかの演出が開いていないか、でも決まる。めくるたびに、実際に使った確率と、0 のときの
// 理由を記録に残す(クイズの正誤を、問いを作ったページの様子と比べるときに、どのめくりで問いが出えたかが分かるように)。
// DOM にも chrome にも触らない(node でテストできる)

/**
 * そのめくりで、クイズが出る確率と、0 のときの理由(events.js の DRAW_WHY。この順に見る)。
 * @param {{ theta: number, busy: boolean, turns: number, minTurns: number, stock: boolean,
 *           sinceQuizMs: number, minGapMs: number, maxP: number, scale: number }} s
 *   busy: ほかの演出が開いている・大きな演出の最中 / turns: このセッションのめくりの回数 /
 *   stock: 出せる問いがあるか / scale: θ/θmax(デモは ×2)
 * @returns {{ p: number, why: string|null }}
 */
export function quizOdds(s) {
  if (!(s.theta > 0)) return { p: 0, why: 'theta0' };
  if (s.busy) return { p: 0, why: 'busy' };
  if (s.turns <= s.minTurns) return { p: 0, why: 'early' };
  if (!s.stock) return { p: 0, why: 'no_stock' };
  if (s.sinceQuizMs < s.minGapMs) return { p: 0, why: 'gap' };
  return { p: Math.min(1, s.maxP * s.scale), why: null };
}

/**
 * 作っている間にめくられたうんちくをどうするか(#106)。そのめくりの抽選はもう済んでいるので、次のめくりまで
 * 持ち越すと「さっきのページ」でなくなる。1回だけめくられたのなら、いま出す。
 * 頼んだあとに、ほかのくま・章や読了の演出が出た(lastBearAt が頼んだ時と違う)か、本を離れた(leftAt)なら割り込まない。
 * @param {{ turned: number, carryTurns: number, free: boolean, item: { bearAt: number, askedAt: number }, lastBearAt: number, leftAt: number }} s
 *   turned: 頼んでからのめくりの回数 / free: いま出してよいか(ほかの演出・クイズの直後・離脱中でない)
 * @returns {'carry'|'show'|'drop'}
 */
export function lateTrivia(s) {
  if (s.turned < 1) return 'carry';
  const quiet = s.lastBearAt === s.item.bearAt && s.leftAt <= s.item.askedAt;
  return s.free && quiet && s.turned <= s.carryTurns ? 'show' : 'drop';
}
