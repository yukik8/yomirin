// 画面を撮ってよいか(#79)。端末の API に触らない。Mac の CaptureGate にあたる。
//
// 守ること: **撮るのは、計測中で、始めた読書アプリが前にある間だけ**(不変条件 2・約束 11)。画面の共有の許しが生きていても、
// それ以外の間は絵を受け取らない。迷ったら撮らない側に倒す。
//   - 「1つのアプリ」の共有だと確かめるまで(ShareProbe)は、計測中でも1枚も受け取らない
//   - 共有の許しは、計測を始める前にもらう(「はい」→ 共有の画面 → 計測)。もらったのに計測が始まらなければ、START_MS で手放す
//   - 計測が終わったら、共有ごと終わらせる
//   - 共有が切れた(本人が止めた・画面のロック・ほかのアプリの共有)ら、撮るのをやめる。計測は続く(時間と離脱だけ)。同じ許しでは
//     撮り直せないので、次の計測まで戻らない
//   - 初めに断られたときも、計測は同じ形で始まる
//   - 共有に選ばれたのが、始めた読書アプリとは限らない(端末は教えてくれない)。その読書アプリが前なのに、WRONG_MS たっても絵を
//     持てなければ、ほかのアプリが選ばれたとみなして手放す。何も撮れないのに「共有中」の印だけが残らないように

package yomirin.shell

class CaptureGate(private val upMs: () -> Long) {
  /** 1回の計測の印。前の計測の絵が、次の計測に混ざらないようにする。 */
  class Pass internal constructor()

  private var grantedAt: Long? = null
  private var reading = false
  private var visible = true
  private var confirmed = false

  /** 共有されているのが、始めた読書アプリだと決まったか。決まるまで、絵から見つけたことは外へ渡さない(PageWatcher)。 */
  var right = false
    private set

  /** 始めた読書アプリが前にあると、最後に確かめた時刻。 */
  private var readAt = 0L
  private var waitingSince: Long? = null
  private var heldSince: Long? = null

  /** 開いている印。計測が始まっていない・共有が無いなら null。 */
  var pass: Pass? = null
    private set

  /** 共有を持っているか(持っていれば、端末には「共有中」の印が出ている)。 */
  val sharing: Boolean get() = grantedAt != null || pass != null

  /** 端末に、絵の受け口を渡しておいてよいか。 */
  val open: Boolean get() = pass != null && confirmed && reading

  /** いま、絵を受け取ってよいか。 */
  val shooting: Boolean get() = open && visible

  /** 本人が共有を許した。計測はこのあと始まる。 */
  fun granted() {
    pass = null
    visible = true
    confirmed = false
    right = false
    waitingSince = null
    heldSince = null
    grantedAt = upMs()
  }

  /** 「1つのアプリ」の共有だと確かめた。 */
  fun confirmed() {
    confirmed = sharing
  }

  /** 計測が始まった。許しがあれば、印を出す。 */
  fun started(): Pass? {
    if (grantedAt == null) return null
    grantedAt = null
    return Pass().also { pass = it }
  }

  /** 始めた読書アプリが前にあると、いま分かっているか。[atMs] は、前のアプリを端末から読んだ時刻。 */
  fun reading(on: Boolean, atMs: Long = upMs()) {
    reading = on
    if (on) readAt = atMs else heldSince = null
  }

  /**
   * 共有しているアプリが見えているか(1つのアプリだけを共有しているとき、端末が知らせる)。受け口を渡していない間は知らせが来ない
   * ので、渡し直すときは見えているとみなす(違えば、端末がすぐ知らせる)。見えない間も受け口は外さない。
   */
  fun visible(on: Boolean) {
    visible = on
    if (!on) heldSince = null
  }

  /** 写しているものの大きさが替わった。持っていた絵は捨てるので、初めの1枚から待ち直す。 */
  fun resized() {
    waitingSince = null
    heldSince = null
  }

  /**
   * ほかのアプリが選ばれていそうか。見回りのたびに、絵を持っているか([holding])を添えて聞く。
   * 絵を持ってから HELD_MS より後に読んでも、始めた読書アプリが前にあったら、その共有だと決める([right])。そのあとは、見えない間が
   * 続いても違うとは言わない。1枚届いた・しばらく持てた、だけでは決めない:
   *   - 受け口を付けた直後は、「見えない」という知らせより先に、選ばれたほかのアプリの絵が1枚届くことがある
   *   - 選ばれたほかのアプリへ本人が移ると、離れたと分かるまでの1秒ほど、そのアプリの絵が続けて届く
   */
  fun wrong(holding: Boolean): Boolean {
    if (right || !open) {
      waitingSince = null
      heldSince = null
      return false
    }
    val now = upMs()
    val since = waitingSince ?: now.also { waitingSince = it }
    if (holding && visible) {
      if (readAt - (heldSince ?: now.also { heldSince = it }) >= HELD_MS) right = true
      return false
    }
    heldSince = null
    return now - since >= WRONG_MS
  }

  /** 計測が終わった・始められなかった・共有が切れた。真なら、持っていた共有を手放す。 */
  fun close(): Boolean = sharing.also {
    grantedAt = null
    pass = null
    confirmed = false
    right = false
  }

  /** 許しをもらったまま、計測が始まらない。手放すべきなら真。 */
  fun overdue(): Boolean = grantedAt?.let { upMs() - it > START_MS } == true

  /** この印で撮った絵を、いま使ってよいか(撮ってから縮めるまでの間に、終わった・離れた・次の計測になったものは捨てる)。 */
  fun accepts(p: Pass): Boolean = p === pass && shooting

  companion object {
    /** 共有の画面を閉じてから、読書アプリが前に戻り、計測が始まるまで待つ長さ。 */
    const val START_MS = 15_000L

    /** 読書アプリが前に出てから、初めの1枚を待つ長さ。動かない画面でも、受け口を渡せば1枚は届く。 */
    const val WRONG_MS = 4_000L

    /** 絵を持ってから、これより後に前のアプリを読んで、始めた読書アプリの共有だと決める。端末の「前のアプリ」が遅れて届く分より長く。 */
    const val HELD_MS = 1_500L
  }
}
