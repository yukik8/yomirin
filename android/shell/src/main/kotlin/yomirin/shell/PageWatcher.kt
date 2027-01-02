// 計測中に撮ったコマを順に見て、めくりと新しいページを知らせる(#79)。Mac の PageWatcher にあたる。撮るのは app の ScreenCapture。
//
// 知らせるのは「画面がこう変わった」ことだけで、それが始めた本のページかは、まだ確かめていない。確かめて渡すのは PageFlow。
// 共有されているのが始めた読書アプリだと決まる(CaptureGate.right)までに見つけたことは、手元に置く。決まったら渡し、決まる前に
// 離れた・見えなくなったら捨てて、初めから見直す(ほかのアプリの画面かもしれない)。

package yomirin.shell

class PageWatcher(private val gate: CaptureGate, private val insets: BodyInsets, private val onEvents: (CaptureGate.Pass, List<PageTracker.Event>) -> Unit) {
  private var pass: CaptureGate.Pass? = null
  private var tracker = PageTracker(insets)
  private val held = ArrayList<PageTracker.Event>()

  /**
   * 見回り(INTERVAL_MS ごと)。[frame] は、その印で撮った、いま見えている画面。画面が変わっていなければ、前と同じコマを渡す
   * (同じコマが続くことで「落ち着いた」と分かる)。まだ1枚も撮れていなければ null。
   */
  fun step(p: CaptureGate.Pass, frame: GrayFrame?, nowMs: Long) {
    if (p !== pass) { // 次の計測
      restart()
      pass = p
    }
    if (!gate.accepts(p)) return if (gate.right) tracker.lost() else restart() // 離れている間に替わったページは、めくりに数えない
    held += tracker.feed(frame, nowMs)
    if (!gate.right || held.isEmpty()) return
    val events = held.toList()
    held.clear()
    onEvents(p, events)
  }

  /** 計測が終わった。前のページのコマも捨てる。 */
  fun stop() {
    pass = null
    restart()
  }

  private fun restart() {
    tracker = PageTracker(insets)
    held.clear()
  }

  companion object {
    /** 「変わった → 落ち着いた」を見るので、1ページが 0.8 秒より短く見えただけなら、めくりを1回落とすことがある(Mac と同じ)。 */
    const val INTERVAL_MS = 400L
  }
}
