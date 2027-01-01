// 共有されたのが「1つのアプリ」か「画面全体」かを見分ける(#79)。端末は教えてくれない。端末の API には触らない。
//
// 全体の共有では、ほかのアプリや通知も、よみりん自身の絵も撮れてしまうので、撮らない。1つのアプリの共有には、よみりんの窓は写らない。
// そこで、触れたことを見る 1px の窓を、そこの地の色からほんの少しだけずらして塗り、撮った絵のその画素が変わるかを見る。
//
// 1枚では決めない。「塗って、変わったか → 消して、戻ったか」を1回とし、続けて SAME_ROUNDS 回変わらなければ1つのアプリ、
// SAW_ROUNDS 回変われば全体とする。地の色が動いた(めくりの途中など)回は数えない。LIMIT_MS で決まらなければ UNKNOWN で、
// 呼ぶ側は全体と同じに扱う(撮らない側に倒す)。

package yomirin.shell

import kotlin.math.abs

/** 1回の共有に1つ。1本の列から呼ぶ。 */
class ShareProbe {
  enum class Kind { APP, WHOLE, UNKNOWN }

  private enum class Phase { LOOK, PAINTED, CLEARED }

  /** いま窓に塗っておく色(0xRRGGBB)。null は塗らない。 */
  var paint: Int? = null
    private set

  /** 答え。決まるまで null。 */
  var answer: Kind? = null
    private set

  /** 変わらなかった・変わった・数えなかった回数と、かかった時間。 */
  var same = 0
    private set
  var saw = 0
    private set
  var unclear = 0
    private set
  var spentMs = 0L
    private set

  private var phase = Phase.LOOK
  private var base: Int? = null
  private var since: Long? = null
  private var last: Long? = null
  private var inRow = 0
  private var changed = false

  /**
   * [pixel]: 撮った、いちばん新しい絵の、窓のある所の色。撮れていなければ null。
   * [shown]: [paint] のとおりの窓が、確かに画面に出ているか。
   */
  fun step(pixel: Int?, shown: Boolean, nowMs: Long) {
    if (answer != null) return
    spentMs += last?.let { nowMs - it } ?: 0
    last = nowMs
    if (spentMs > LIMIT_MS) return finish(Kind.UNKNOWN)
    if (pixel == null || !shown) {
      since = null
      return
    }
    when (phase) {
      Phase.LOOK -> {
        if (pixel != base) since = null
        base = pixel
        if (waited(nowMs) >= STILL_MS) go(Phase.PAINTED, near(pixel))
      }
      Phase.PAINTED -> when {
        pixel == base -> if (waited(nowMs) >= SEEN_MS) clear(false)
        isPainted(pixel) -> clear(true)
        else -> round(null)
      }
      Phase.CLEARED -> when {
        pixel == base -> if (waited(nowMs) >= STILL_MS) round(changed)
        !changed || waited(nowMs) >= SEEN_MS -> round(null)
      }
    }
  }

  /** 離れた・画面が消えた。途中の回は捨て、戻ったら続ける。 */
  fun pause() {
    last = null
    go(Phase.LOOK, null)
  }

  private fun waited(nowMs: Long) = nowMs - (since ?: nowMs.also { since = it })

  private fun clear(saw: Boolean) {
    changed = saw
    go(Phase.CLEARED, null)
  }

  private fun go(to: Phase, color: Int?) {
    phase = to
    paint = color
    since = null
    if (to == Phase.LOOK) base = null
  }

  /** 1回終わった。null は、地の色が動いて分からなかった。 */
  private fun round(changed: Boolean?) {
    when (changed) {
      null -> unclear++
      true -> saw++
      false -> same++
    }
    inRow = if (changed == false) inRow + 1 else 0
    go(Phase.LOOK, null)
    if (saw >= SAW_ROUNDS) finish(Kind.WHOLE) else if (inRow >= SAME_ROUNDS) finish(Kind.APP)
  }

  private fun finish(k: Kind) {
    paint = null
    answer = k
  }

  /** 塗った色のほうへ、塗った分より大きくなく動いたか(端末が窓を薄めて重ねるので、塗ったとおりの色にはならない)。 */
  private fun isPainted(pixel: Int): Boolean {
    val (b, p) = (base ?: return false) to (paint ?: return false)
    return CHANNELS.all { c ->
      val want = (p shr c and 0xff) - (b shr c and 0xff)
      val got = (pixel shr c and 0xff) - (b shr c and 0xff)
      got != 0 && (got > 0) == (want > 0) && abs(got) <= abs(want)
    }
  }

  companion object {
    const val SAME_ROUNDS = 3
    const val SAW_ROUNDS = 2

    /** 見ている時間の合計がこれを超えたら、分からないとする。 */
    const val LIMIT_MS = 12_000L

    /** 塗ってから、撮った絵に出るまで待つ長さ。 */
    const val SEEN_MS = 500L

    /** これだけ続けて同じ色なら、動いていない。 */
    const val STILL_MS = 150L

    /** 地の色からずらす量(各色 0〜255 のうち)。 */
    const val SHIFT = 8
    private val CHANNELS = intArrayOf(16, 8, 0)

    private fun near(c: Int) = CHANNELS.fold(0) { a, s -> val v = c shr s and 0xff; a or ((if (v >= 128) v - SHIFT else v + SHIFT) shl s) }
  }
}
