// 前面アプリの出来事の列を、「読書アプリが前に来た」「読書アプリから離れた」に直す(#78)。Mac の FrontWindowWatcher
// (#74)にあたる。Android の API には触らない: UsageStatsManager の出来事を FrontEvent に直すのは UsageFeed と app の口。
//
// 分からないときの決まり: 離脱も戻りも知らせない。読書アプリが前だと知らせたあとで分からなくなったら、そのことだけを
// 1回知らせる(Unsure)。分かったら、前と同じ読書アプリでももう1回知らせる。
//   - 離脱と戻りは S(読書安定度)の材料になる(session.js の escape・returnFromEscape が、離れた回数・離れた時間・
//     すぐ戻った回数を数える)。推測で離脱を作ると、起きていない離脱が記録に残る
//   - 分からない間を「読んでいる」とも言わない。共有の app-shell.js は、最後に知らせた本が前にあるとして読書時間と
//     めくりを数え続けるので、黙っているだけでは止まらない。殻は Unsure を受けたら、次の知らせまで数えさせないこと
//   - 画面と鍵の状態も、渡されるまでは分からない(始めと、取りこぼしの後と、画面・鍵の出来事が遅れて届いた後)
//   - どれだけ続いたら離脱とみなすか(時間切れ)は、ここでは決めない
//
// 見ないもの・残さないもの: 読書アプリでないアプリの名前は、対になる出来事を突き合わせる間だけ手元に持ち、知らせにも
// front にも文字列表現にも出さない(不変条件 2。Mac と同じく、ほかのアプリの名前は殻で捨てる)。

package yomirin.shell

/** 殻が渡す出来事。[atMs] は出来事の時刻(受け取った時刻ではない)。 */
sealed class FrontEvent {
  abstract val atMs: Long

  /** 画面(Activity)が前に出た。[activity] は同じアプリの中の画面を見分ける名前。 */
  class Resumed(override val atMs: Long, internal val packageName: String, internal val activity: String) : FrontEvent()

  /** 画面が前から退いた。 */
  class Paused(override val atMs: Long, internal val packageName: String, internal val activity: String) : FrontEvent()

  /**
   * 画面が止まった。ふつうは「退いた」の後に来る。アプリが落ちた・止められたときは「退いた」が無く、これだけが来る
   * (2027-01-02 にエミュレータの Android 15 で見た)。
   */
  class Stopped(override val atMs: Long, internal val packageName: String, internal val activity: String) : FrontEvent()

  class ScreenOff(override val atMs: Long) : FrontEvent()

  class ScreenOn(override val atMs: Long) : FrontEvent()

  class Locked(override val atMs: Long) : FrontEvent()

  class Unlocked(override val atMs: Long) : FrontEvent()

  /**
   * 出来事を取りこぼしたかもしれない(許可が切れた・殻が止まっていた・読み出しに失敗した・端末の時計が変わった)。
   * 見始めた時と同じに戻す: 殻はこの後に、画面(ScreenOn / ScreenOff)と鍵(Locked / Unlocked)のいまの状態を両方渡す。
   * [atMs] は新しい時刻の基準になる。前の出来事より前の時刻でもよい(時計が戻ったとき、ここからしか持ち直せない)。
   */
  class Gap(override val atMs: Long) : FrontEvent()

  /** アプリの名前を記録やログに出さない。 */
  final override fun toString(): String = "FrontEvent.${this::class.java.simpleName}($atMs)"
}

/** いま前にあるもの。 */
sealed class Front {
  /** 読書アプリが前にある(本を開いているとは限らない)。 */
  class Reading internal constructor(val app: ReadingApp) : Front() {
    override fun toString(): String = "Front.Reading(${app.site})"
  }

  /** 読書アプリは前にない。何が前かは言わない。 */
  object Elsewhere : Front() {
    override fun toString(): String = "Front.Elsewhere"
  }

  /** 分からない。 */
  class Unknown internal constructor(val why: Why) : Front() {
    override fun toString(): String = "Front.Unknown($why)"
  }

  enum class Why {
    /** まだ何も前に出ていない(見始めた直後)。 */
    NOT_SEEN,

    /** 前の画面が退き、次の画面がまだ出ていない。 */
    BETWEEN,

    /** 読書アプリと、ほかのアプリが同時に前にある(分割画面など)。どちらを見ているかは分からない。 */
    SIDE_BY_SIDE,

    SCREEN_OFF,
    LOCKED,

    /** 画面か鍵の状態を、まだ渡されていない(始めと、取りこぼしの後と、画面・鍵の出来事が遅れて届いた後)。 */
    SCREEN_NOT_TOLD,

    /** 取りこぼしたかもしれない。次に画面が前に出るまで分からない。 */
    GAP,

    /**
     * 出来事の時刻が前後した。次に画面が前に出るまで分からない。時計が戻ったのか、遅れて届いただけかは見分けられない。
     * 自分で基準を戻すと、遅れた出来事が2つ続いたときに離脱を作ってしまうので、時計が戻ったなら殻が Gap を渡す。
     * 遅れたのが画面か鍵の出来事なら、その状態も渡し直されるまで分からない(SCREEN_NOT_TOLD)。
     */
    OUT_OF_ORDER,
  }
}

/** 殻への知らせ。[atMs] は、替わったと分かった出来事の時刻(遅れて届いた出来事で分からなくなったときは、その前の出来事の時刻)。 */
sealed class FrontSignal {
  abstract val atMs: Long

  /** 読書アプリが前に来た(初めて・戻った・別の読書アプリから移った)。どれかは核が決める。 */
  class ReadingAppInFront internal constructor(override val atMs: Long, val app: ReadingApp) : FrontSignal() {
    override fun toString(): String = "ReadingAppInFront(${app.site}, $atMs)"
  }

  /** 読書アプリでないものが前に来た。 */
  class NoReadingAppInFront internal constructor(override val atMs: Long) : FrontSignal() {
    override fun toString(): String = "NoReadingAppInFront($atMs)"
  }

  /**
   * 読書アプリ [app] が前だと知らせたあとで、分からなくなった。離脱ではない。次の知らせまで、読書時間もめくりも数えない。
   */
  class Unsure internal constructor(override val atMs: Long, val app: ReadingApp) : FrontSignal() {
    override fun toString(): String = "Unsure(${app.site}, $atMs)"
  }
}

/** 1本の列から呼ぶ(スレッドをまたいで同時に呼ばない)。 */
class FrontTracker(private val apps: ReadingApps) {
  private data class Screen(val packageName: String, val activity: String)

  private val resumed = LinkedHashSet<Screen>()

  /**
   * 「退いた」が来て、「止まった」がまだの画面と、退いた時刻。遅れて届く古い画面の「止まった」を、いまの画面のものと取り違えない。
   * 透ける画面を重ねて戻っただけなら「止まった」は来ないので、STOP_WAIT_MS を過ぎたら待たない。
   */
  private val leaving = HashMap<Screen, ArrayDeque<Long>>()

  /**
   * 前に出ているが、待っている間に「止まった」が来た画面。古い画面のものか、この画面が落ちたのかは分からない。前のままとするが、
   * 退いたと言わずに次の画面が出たら、落ちていたとみなして外す(残すと、次のアプリと並んでいるように見え続ける)。
   */
  private val doubtful = HashSet<Screen>()
  private var screenOff: Boolean? = null // null は、まだ渡されていない
  private var locked: Boolean? = null
  private var lost: Front.Why = Front.Why.NOT_SEEN
  private var lastMs = Long.MIN_VALUE
  private var told: Told? = null

  /** 最後に知らせたもの。app が null なら「読書アプリは前にない」。Unsure を知らせたら忘れる(次は必ず知らせる)。 */
  private class Told(val app: ReadingApp?)

  /** いま前にあるもの。分からなければ Unknown(最後に知らせたものを、いまの答えとして使わない)。 */
  var front: Front = Front.Unknown(Front.Why.NOT_SEEN)
    private set

  /** 出来事を1つ渡す。確かに替わったときと、読書アプリが前かが分からなくなったときだけ知らせを返す。 */
  fun feed(event: FrontEvent): FrontSignal? {
    if (event !is FrontEvent.Gap && event.atMs < lastMs) {
      // 遅れて届いた出来事は、いまの状態に当てはめない。それまでの並びも信じない
      forget(Front.Why.OUT_OF_ORDER)
      // 画面と鍵の、いま覚えている状態も信じない。「開いている」を使い続けると、鍵の画面の上に出たほかのアプリを離脱にする。
      // 遅れた出来事の言う状態も使わない(その後に替わっているかもしれない)
      when (event) {
        is FrontEvent.ScreenOff, is FrontEvent.ScreenOn -> screenOff = null
        is FrontEvent.Locked, is FrontEvent.Unlocked -> locked = null
        else -> {}
      }
    } else {
      lastMs = event.atMs
      when (event) {
        is FrontEvent.Resumed -> {
          val screen = Screen(event.packageName, event.activity)
          doubtful.remove(screen)
          resumed.removeAll(doubtful)
          doubtful.clear()
          resumed.add(screen)
        }
        is FrontEvent.Paused -> {
          val screen = Screen(event.packageName, event.activity)
          leaving.getOrPut(screen) { ArrayDeque() }.addLast(event.atMs)
          doubtful.remove(screen)
          if (resumed.remove(screen)) lost = Front.Why.BETWEEN
        }
        is FrontEvent.Stopped -> {
          val screen = Screen(event.packageName, event.activity)
          // 「退いた」と対になる「止まった」は、もう退いた画面のもの。対が無ければ、前にあるまま落ちた
          if (waited(screen, event.atMs)) {
            if (screen in resumed) doubtful.add(screen)
          } else if (resumed.remove(screen)) {
            lost = Front.Why.BETWEEN
          }
        }
        is FrontEvent.ScreenOff -> screenOff = true
        is FrontEvent.ScreenOn -> screenOff = false
        is FrontEvent.Locked -> locked = true
        is FrontEvent.Unlocked -> locked = false
        is FrontEvent.Gap -> {
          screenOff = null
          locked = null
          forget(Front.Why.GAP)
        }
      }
    }
    front = look()
    return tell(lastMs)
  }

  /**
   * 端末にたずねた、いまの画面と鍵の状態に合わせる。出来事が抜けても、鍵の画面の間を読書に数え続けない。時刻は進めない
   * (この後に、少し前の出来事が届いてもよい)。
   */
  fun correct(screenOn: Boolean, locked: Boolean): FrontSignal? {
    screenOff = !screenOn
    this.locked = locked
    front = look()
    return tell(lastMs)
  }

  /** この画面の「止まった」を待っていたか。待っていたら、いちばん古い1つを済みにする。 */
  private fun waited(screen: Screen, atMs: Long): Boolean {
    val since = leaving[screen] ?: return false
    while (since.isNotEmpty() && atMs - since.first() > STOP_WAIT_MS) since.removeFirst()
    val found = since.removeFirstOrNull() != null
    if (since.isEmpty()) leaving.remove(screen)
    return found
  }

  private fun forget(why: Front.Why) {
    resumed.clear()
    leaving.clear()
    doubtful.clear()
    lost = why
  }

  private fun look(): Front {
    if (screenOff == true) return Front.Unknown(Front.Why.SCREEN_OFF)
    if (locked == true) return Front.Unknown(Front.Why.LOCKED)
    if (resumed.isEmpty()) return Front.Unknown(lost)
    if (screenOff == null || locked == null) return Front.Unknown(Front.Why.SCREEN_NOT_TOLD)
    val seen = resumed.mapTo(HashSet()) { apps.find(it.packageName) }
    val only = seen.singleOrNull()
    return when {
      seen.size > 1 -> Front.Unknown(Front.Why.SIDE_BY_SIDE)
      only != null -> Front.Reading(only)
      else -> Front.Elsewhere // 読書アプリでないものだけ(いくつあっても)
    }
  }

  private fun tell(atMs: Long): FrontSignal? {
    val app = when (val f = front) {
      is Front.Unknown -> {
        val reading = told?.app ?: return null // 読書アプリが前だと言っていなければ、止めるものが無い
        told = null
        return FrontSignal.Unsure(atMs, reading)
      }
      is Front.Reading -> f.app
      Front.Elsewhere -> null
    }
    told?.let { if (it.app === app) return null }
    told = Told(app)
    return if (app != null) FrontSignal.ReadingAppInFront(atMs, app) else FrontSignal.NoReadingAppInFront(atMs)
  }

  companion object {
    /**
     * 「退いた」から「止まった」までを待つ長さ。Android は次の画面が落ち着いてから止め、落ち着かなくても 10 秒で止めるので、それより
     * 少し長くする。これより遅れたら「分からない」になるだけで、離脱は作らない。
     */
    const val STOP_WAIT_MS = 15_000L
  }
}
