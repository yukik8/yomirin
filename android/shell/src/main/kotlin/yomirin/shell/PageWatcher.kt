// 計測中に撮ったコマを順に見て、めくりと新しいページを知らせる(#79)。Mac の PageWatcher にあたる。撮るのは app の ScreenCapture。
//
// **ここが、いまの出口。** 知らせるのは「画面がこう変わった」ことだけで、それが始めた本のページかは、まだ確かめていない。確かめるには
// 上下の帯の字を読む必要がある(文字認識は選んでいる途中)。確かめられるまで、ページと枠は核にも本の上の絵にも渡さず、
// めくりだけを、回数として核に渡す(SessionDriver.turned)。

package yomirin.shell

class PageWatcher(private val gate: CaptureGate, private val insets: BodyInsets, private val onEvents: (CaptureGate.Pass, List<PageTracker.Event>) -> Unit) {
  private var pass: CaptureGate.Pass? = null
  private var tracker = PageTracker(insets)

  /**
   * 見回り(INTERVAL_MS ごと)。[frame] は、その印で撮った、いま見えている画面。画面が変わっていなければ、前と同じコマを渡す
   * (同じコマが続くことで「落ち着いた」と分かる)。まだ1枚も撮れていなければ null。
   */
  fun step(p: CaptureGate.Pass, frame: GrayFrame?, nowMs: Long) {
    if (p !== pass) { // 次の計測
      pass = p
      tracker = PageTracker(insets)
    }
    if (!gate.accepts(p)) return tracker.lost() // 離れている間に替わったページは、めくりに数えない
    val events = tracker.feed(frame, nowMs)
    if (events.isNotEmpty()) onEvents(p, events)
  }

  /** 計測が終わった。前のページのコマも捨てる。 */
  fun stop() {
    pass = null
    tracker = PageTracker(insets)
  }

  companion object {
    /** 「変わった → 落ち着いた」を見るので、1ページが 0.8 秒より短く見えただけなら、めくりを1回落とすことがある(Mac と同じ)。 */
    const val INTERVAL_MS = 400L
  }
}
