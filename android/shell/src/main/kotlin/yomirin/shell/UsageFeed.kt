// UsageStatsManager の出来事を読み足して、FrontTracker に渡す(#78)。端末の API は source と device の口の向こうに置く。
//
//   - 始めと、信じられなくなったとき(許可が切れた・時計が変わった・出来事が前後した)は、少し前からの出来事を読み直して
//     組み立て直す
//   - 画面と鍵は、読むたびに端末にもいまの状態をたずね、出来事と違えば端末の方に合わせる(出来事が抜けることがある)
//   - 遅れて書き込まれる出来事を落とさないように、読むたびに少し前から重ねて読み、見たものは飛ばす
//   - 読めない(許可が無い・失敗した)ときは「分からない」と知らせる。前のアプリを、前のまま信じない

package yomirin.shell

/** 端末が残した出来事1つ。アプリの名前は文字列にしない(記録やログに出さない)。 */
class RawEvent(val atMs: Long, val kind: Kind, val packageName: String = "", val activity: String = "") {
  enum class Kind { RESUMED, PAUSED, STOPPED, SCREEN_ON, SCREEN_OFF, LOCKED, UNLOCKED, BOOTED }

  override fun toString(): String = "RawEvent($kind, $atMs)"
}

class UsageFeed(
  private val apps: ReadingApps,
  /** 2つの時刻の間の出来事。読めなければ null。 */
  private val source: (fromMs: Long, toMs: Long) -> List<RawEvent>?,
  private val device: () -> Device,
) {
  /** 画面が点いているか・鍵がかかっているか(いまの状態)。 */
  class Device(val screenOn: Boolean, val locked: Boolean)

  private var tracker: FrontTracker? = null
  private var seen = HashSet<String>()
  private var lastMs = 0L
  private var clockGap = 0L

  /** 読書アプリが前だと知らせたまま、まだ取り消していないもの。 */
  private var told: ReadingApp? = null

  val front: Front get() = tracker?.front ?: Front.Unknown(Front.Why.NOT_SEEN)

  /**
   * 前に読んだときから今までの出来事を読む。[wallMs] は端末の時計、[upMs] は起動からの時間(時計が変わったのを見つける)。
   * 返すのは届いた順の知らせ。途中の「分からない」は、後に分かったものが続くなら省く(画面が切り替わる間の一瞬)。省いた結果、
   * 前に言ったのと同じ読書アプリのままなら、何も返さない(読書アプリの中で画面が替わっただけ)。
   */
  fun poll(wallMs: Long, upMs: Long): List<FrontSignal> {
    val gap = wallMs - upMs
    val jumped = tracker != null && kotlin.math.abs(gap - clockGap) > CLOCK_JUMP_MS
    clockGap = gap
    if (jumped) tracker = null
    val t = tracker ?: return settle(start(wallMs), wallMs)
    val list = source(lastMs - OVERLAP_MS, wallMs + OVERLAP_MS)
    if (list == null) {
      tracker = null // 次に読めたときに組み立て直す
      return settle(null, wallMs)
    }
    val out = fresh(list).flatMap { raw -> event(raw)?.let { listOfNotNull(t.feed(it)) } ?: emptyList() }.toMutableList()
    val why = (t.front as? Front.Unknown)?.why
    // 並びを信じられなくなった: 端末に残っている出来事を時刻の順に読み直せば分かる
    if (why == Front.Why.OUT_OF_ORDER || why == Front.Why.SCREEN_NOT_TOLD || why == Front.Why.GAP) {
      start(wallMs)?.let { out += it } ?: return settle(null, wallMs)
    } else {
      val now = device()
      t.correct(now.screenOn, now.locked)?.let { out += it }
    }
    return settle(out, wallMs)
  }

  /** 少し前からの出来事で組み立て直す。読めなければ null。 */
  private fun start(nowMs: Long): List<FrontSignal>? {
    tracker = null
    seen.clear()
    val list = source(nowMs - LOOK_BACK_MS, nowMs) ?: return null
    val t = FrontTracker(apps)
    val history = fresh(list)
    lastMs = nowMs
    // 画面と鍵を渡すまでは、昔の出来事で知らせは出ない(SCREEN_NOT_TOLD)
    for (raw in history) if (raw.kind in ACTIVITIES) event(raw)?.let(t::feed)
    val at = maxOf(nowMs, history.lastOrNull()?.atMs ?: nowMs)
    val now = device()
    tracker = t
    return listOfNotNull(
      t.feed(if (now.screenOn) FrontEvent.ScreenOn(at) else FrontEvent.ScreenOff(at)),
      t.feed(if (now.locked) FrontEvent.Locked(at) else FrontEvent.Unlocked(at)),
    )
  }

  /** まだ見ていない出来事を、時刻の順に(同じ時刻なら届いた順に)。 */
  private fun fresh(list: List<RawEvent>): List<RawEvent> {
    val now = HashSet<String>()
    val out = list.filter { e ->
      var n = 0
      var k: String
      do k = "${e.atMs} ${e.kind} ${e.packageName}/${e.activity} ${n++}" while (!now.add(k)) // 同じものが2つあれば2つとも
      k !in seen
    }
    seen = now // 重ねて読む範囲より前のものは、もう読まない
    lastMs = maxOf(lastMs, list.maxOfOrNull { it.atMs } ?: 0)
    return out.sortedBy { it.atMs }
  }

  /** 知らせを整える。読めなかった(null)・組み立て直したら分からなくなったなら、前に言ったことを取り消す。 */
  private fun settle(signals: List<FrontSignal>?, atMs: Long): List<FrontSignal> {
    val out = ArrayList<FrontSignal>()
    for (s in signals ?: emptyList()) {
      if (out.lastOrNull() is FrontSignal.Unsure) out.removeAt(out.lastIndex)
      out += s
    }
    val before = told
    if (before != null && front is Front.Unknown && out.isEmpty()) out += FrontSignal.Unsure(atMs, before)
    return out.filter { s ->
      val app = (s as? FrontSignal.ReadingAppInFront)?.app
      (app == null || app !== told).also { told = app }
    }
  }

  private fun event(raw: RawEvent): FrontEvent? = when (raw.kind) {
    RawEvent.Kind.RESUMED -> FrontEvent.Resumed(raw.atMs, raw.packageName, raw.activity)
    RawEvent.Kind.PAUSED -> FrontEvent.Paused(raw.atMs, raw.packageName, raw.activity)
    RawEvent.Kind.STOPPED -> FrontEvent.Stopped(raw.atMs, raw.packageName, raw.activity)
    RawEvent.Kind.SCREEN_ON -> FrontEvent.ScreenOn(raw.atMs)
    RawEvent.Kind.SCREEN_OFF -> FrontEvent.ScreenOff(raw.atMs)
    RawEvent.Kind.LOCKED -> FrontEvent.Locked(raw.atMs)
    RawEvent.Kind.UNLOCKED -> FrontEvent.Unlocked(raw.atMs)
    RawEvent.Kind.BOOTED -> FrontEvent.Gap(raw.atMs)
  }

  companion object {
    const val LOOK_BACK_MS = 6 * 3_600_000L
    const val OVERLAP_MS = 3_000L
    const val CLOCK_JUMP_MS = 2_000L
    private val ACTIVITIES = setOf(RawEvent.Kind.RESUMED, RawEvent.Kind.PAUSED, RawEvent.Kind.STOPPED, RawEvent.Kind.BOOTED)
  }
}
