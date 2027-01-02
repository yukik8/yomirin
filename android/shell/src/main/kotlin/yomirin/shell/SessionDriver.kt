// 計測の始まりから終わりまでの境(#78)。前のアプリの知らせ・「はい」「読む」・鼓動・終わりを、核に渡す前にここで受ける。
// Mac の SessionDriver にあたる。画面にも端末の API にも触らないので、本物の核につないで JVM でテストできる。
//
//   - 始まりは本人の操作だけ。本を選んであり、その読書アプリがいま前にあると分かっているときだけ始める
//   - 読書アプリが前か分からない間は、核に onUnsure を伝えて数えさせない(離脱にも戻りにもしない)
//   - 待っている間に前のアプリが替わった結果は捨てる
//
// 呼ぶのは1本のスレッドから。核を待つ間にほかの呼び出しが入ることはある。

package yomirin.shell

import org.json.JSONObject

class SessionDriver(
  private val apps: ReadingApps,
  private val books: BookChoice,
  private val clock: TouchClock,
  private val front: () -> Front,
  /** 計測中に、読書アプリの画面に触れたかを見られるか(重ねて表示の許可)。 */
  private val seesTouch: () -> Boolean,
  private val core: suspend (fn: String, args: Array<Any?>) -> Any?,
) {
  enum class Start { STARTED, NEEDS_ONBOARDING, NO_BOOK, NOT_IN_FRONT, NO_TOUCH, BUSY, FAILED }

  /** 計測中の本(核がセッションを持っている間だけ)。 */
  var live: Book? = null
    private set
  val measuring: Boolean get() = live != null && started
  private var started = false
  private var starting = false

  /** 始めているセッションを、核が作り終えて、絵をつなげと言ってきたか。 */
  private var attached = false

  /** 計測中のセッションの番号(核が作る)。 */
  var session: String? = null
    private set

  /** 前のアプリの知らせが来るたびに増やす(待っている間に替わった結果を捨てる)。 */
  private var number = 0

  /** たずねて、まだ答えていない本。核は同じ本を2回たずねないので、画面が消えて引っ込めた問いは、ここから出し直す。 */
  private var unanswered: Book? = null

  /** 「計測しますか?」を出す(null なら引っ込める)。 */
  var onPrompt: (Book?) -> Unit = {}

  /** 計測中かどうかが替わった。 */
  var onMeasuring: (Boolean) -> Unit = {}

  // MARK: 前のアプリ

  suspend fun frontChanged(signal: FrontSignal) {
    number += 1
    onPrompt(null)
    when (signal) {
      is FrontSignal.ReadingAppInFront -> {
        val n = number
        // 計測中の読書アプリに戻ったなら、始めた本のまま(別の本を選び直したときは chose で終えている)
        val book = live?.takeIf { it.site == signal.app.site } ?: books.current(signal.app)
        val reply = core("onFront", arrayOf(book?.json())) as? JSONObject
        if (n != number || live != null || starting) return
        if (reply?.optJSONObject("prompt") != null || unanswered?.key != book?.key) unanswered = book.takeIf { reply?.optJSONObject("prompt") != null }
        unanswered?.let(onPrompt)
      }
      is FrontSignal.NoReadingAppInFront -> {
        unanswered = null // 離れたら、その問いは終わり(「読む」からは始められる)
        core("onFront", arrayOf(null))
      }
      is FrontSignal.Unsure -> core("onUnsure", arrayOf(apps.windowId(signal.app)))
    }
  }

  /** いま前にある読書アプリと、そこで読む本。分からない・選んでいないなら null。 */
  private fun bookInFront(): Book? = (front() as? Front.Reading)?.let { books.current(it.app) }

  /** 「いいえ」。 */
  fun answeredNo() {
    unanswered = null
    onPrompt(null)
  }

  // MARK: 始める

  /** 通知の「読む」。 */
  suspend fun read(): Start = begin { book -> "fromMenu" to arrayOf<Any?>(book.json()) }

  /** 「計測しますか?」の「はい」。たずねた本([key])が、まだ前にあるときだけ。 */
  suspend fun answeredYes(key: String): Start = begin(key) { book -> "fromPrompt" to arrayOf<Any?>(book.windowId, book.key) }

  private suspend fun begin(key: String? = null, call: (Book) -> Pair<String, Array<Any?>>): Start {
    if (starting || live != null) return Start.BUSY
    starting = true
    try {
      unanswered = null
      onPrompt(null)
      if (!onboarded()) return Start.NEEDS_ONBOARDING // 最初の設定の前は測らない
      if (front() !is Front.Reading) return Start.NOT_IN_FRONT
      val book = bookInFront() ?: return Start.NO_BOOK
      if (key != null && key != book.key) return Start.NOT_IN_FRONT
      // 触れたことが分からないと、読んでいても無操作とみなされて 80 秒で数えるのをやめ、失敗に数えて θ が上がる
      if (!seesTouch()) return Start.NO_TOUCH
      live = book
      attached = false
      clock.touched() // 始めるのに押した
      val (fn, args) = call(book)
      if ((core(fn, args) as? JSONObject)?.optBoolean("ok") == true) return Start.STARTED
      finish() // 始め損ねたセッションは核が残さない(計測にも θ にも入らない・#87)
      return Start.FAILED
    } catch (e: CoreHost.JsError) {
      finish()
      return Start.FAILED
    } finally {
      starting = false
    }
  }

  suspend fun onboarded(): Boolean {
    val r = core("fromPage", arrayOf(JSONObject().put("type", "get_status"))) as? JSONObject
    return r?.optJSONObject("state")?.let { !it.isNull("onboarded_at") } ?: false
  }

  /** 核が、本の上の絵をつなげと言ってきた(セッションを作ったところ)。本人が始めた本でなければ断る。 */
  fun attach(windowId: Int, session: String) {
    check(live?.windowId == windowId) { "始めていない本" }
    this.session = session
    attached = true
  }

  /** 核から: 計測中の印。 */
  fun indicator(on: Boolean) {
    if (on) {
      if (live == null) return
      started = true
      onMeasuring(true)
    } else if (!starting || attached) { // 始めている途中に、つなぐより先に届いたのは、前の計測の残りの片付け。いま始めている本を消さない
      finish()
    }
  }

  // MARK: 終わる

  suspend fun end() {
    core("end", emptyArray())
  }

  private fun finish() {
    live = null
    session = null
    clock.forget()
    if (started) {
      started = false
      onMeasuring(false)
    }
  }

  /** 本人が「いま読む本」を選んだ。計測中の読書アプリで別の本にしたなら、前の本の計測を終える。 */
  suspend fun chose(app: ReadingApp, title: String?): Book? {
    val book = books.choose(app, title)
    val before = live // 書けるのを待つ間に、替わっていることがある
    if (before != null && before.site == app.site && before.key != book?.key) core("onBookChanged", arrayOf(before.windowId))
    return book
  }

  // MARK: 計測の間

  /** 計測中の読書アプリが、いま前にあると分かっているか。 */
  val reading: Boolean get() = measuring && (front() as? Front.Reading)?.app?.site == live?.site

  /** 鼓動の見回り。 */
  suspend fun tick(): Boolean = reading && core("tick", emptyArray()) == true

  /**
   * 撮った画面でめくりを見つけた([session] は、撮ったときの計測)。始めた本の画面かは、まだ確かめていない(#79)。
   *
   * 直近に画面に触れていなければ渡さない。めくりは無操作 3 分の時計を戻すので、勝手に動く画面(動画など)をめくりと見ると、だれも
   * 読んでいない計測が終わらなくなる。長さは、読んだ時間に数える条件と同じ。
   */
  suspend fun turned(session: String): Boolean {
    val windowId = live?.windowId
    if (!reading || windowId == null || session != this.session) return false
    val idle = clock.seconds() ?: return false
    if (idle > TURN_TOUCH_S) return false
    return core("onTurn", arrayOf(windowId, session)) == true
  }

  /**
   * 核から本の上の絵への合図を、渡してよいか。めくりは渡さない: 絵は、本文が無くても、めくりだけでくまや章の区切りの演出を出し、補助に数える
   * (いまは本文の枠を渡していないので窓も無いが、枠だけが先に届いても出ないように)。始めた本の画面だと確かめられるようになったら、本文の枠と一緒に渡す(#79)。
   */
  fun forOverlay(msg: JSONObject): Boolean = msg.optString("type") != "rs_page_turn"

  /**
   * 見回りが止まっていた(端末が眠っていた)あと、前のアプリの知らせより先に呼ぶ。無操作 3 分を過ぎていれば、ここで終わる
   * (先に知らせを渡すと、眠る前のセッションの続きになる)。
   */
  suspend fun woke() {
    if (live != null) core("onWatchdog", emptyArray())
  }

  companion object {
    /** 読んだ時間に数える条件(config.js の SESSION.pagedActivityWindowMs)と同じ。 */
    const val TURN_TOUCH_S = 90.0
  }
}
