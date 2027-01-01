// 本の上に重ねる窓を、いつ出し、どこで触れるようにするか(#78)。端末の API に触らない。
//
// 守ること: **触れない画面を残さない。** 触れるようにするのは、絵が「押せる所」を知らせてきて、窓が見えていて、絵が
// 生きていると確かめられている間だけ。迷ったら触れない(下の読書アプリへ通す)側に倒す。
//   - 本文の枠を知らない間は出さない(どこが余白か分からない)。枠は測ったときの画面の大きさと組で覚え、画面が回って
//     大きさが替わったら、いまの大きさで測った枠が来るまで隠す(知らせの届く順番によらない)
//   - 読書アプリが前だと分かっている間だけ見せる
//   - 絵が答えなくなった(固まった)・落ちた・許可が切れたら、窓ごと外す。そのセッションでは出し直さない
//   - 終わりを伝えたら、その場で触れなくし、片付けの知らせが来なくても STOP_MS で外す

package yomirin.shell

/** 窓の中の四角(px・左上が原点)。 */
data class Box(val left: Int, val top: Int, val right: Int, val bottom: Int)

class OverlayGate(
  /** 下のアプリへ操作を通せる、窓の不透明度の上限(Android 12 から。ふつう 0.8)。 */
  private val through: Float,
  /** 眠っている間は進まない時計(ms)。 */
  private val now: () -> Long,
) {
  var session: String? = null
    private set
  private var front = false
  private var textSize: Pair<Int, Int>? = null
  private var dead = false
  private var stoppedAt: Long? = null
  private var askedAt: Long? = null
  private var hits: List<Box> = emptyList()
  private var width = 0
  private var height = 0

  val stopping: Boolean get() = stoppedAt != null

  /** 余白がどこか分かっているか(いまの画面の大きさで測った枠がある)。 */
  val knowsText: Boolean get() = width > 0 && textSize == width to height

  /** この窓へ合図を送ってよいか。 */
  val alive: Boolean get() = session != null && !dead
  val visible: Boolean get() = alive && front && knowsText

  /** 触れる所。空なら、すべて下へ通す。 */
  val touchable: List<Box> get() = if (visible && !stopping) hits else emptyList()

  /** 窓の全体が触れる(クイズ・フィナーレの間)か。 */
  private val whole: Boolean get() = touchable.any { it.left <= 0 && it.top <= 0 && it.right >= width && it.bottom >= height }

  /** 窓の不透明度。下へ通す所があるうちは通せる濃さまで、見せない間は 0(下のアプリからも「覆われている」と見えない)。 */
  val alpha: Float get() = if (!visible) 0f else if (whole) 1f else through

  /** 窓を置いておくか(大きさを知るには、見せる前から置く必要がある)。 */
  val placed: Boolean get() = alive && front

  fun attach(session: String) {
    reset()
    this.session = session
  }

  fun front(on: Boolean) {
    front = on
  }

  /** 本文の枠が届いた。[width]・[height] は、測ったときの画面の大きさ(px)。 */
  fun text(width: Int, height: Int) {
    if (alive) textSize = width to height
  }

  fun resized(width: Int, height: Int) {
    if (width == this.width && height == this.height) return
    this.width = width
    this.height = height
    hits = emptyList()
  }

  /** 絵が知らせてきた、押せる所。前のセッションの絵・片付けの最中のものは受けない。 */
  fun hits(session: String, areas: List<Box>) {
    if (session != this.session || stopping || dead) return
    hits = areas.map { Box(maxOf(0, it.left), maxOf(0, it.top), minOf(width, it.right), minOf(height, it.bottom)) }
      .filter { it.right > it.left && it.bottom > it.top }
  }

  fun stop() {
    if (stoppedAt == null) stoppedAt = now()
    hits = emptyList()
  }

  /** 片付けた。いまのセッションの絵なら真(窓を外す)。 */
  fun done(session: String): Boolean = (session == this.session).also { if (it) reset() }

  /** 落ちた・固まった・許可が切れた。次のセッションまで出さない。 */
  fun died() {
    dead = true
    hits = emptyList()
  }

  // MARK: 絵が生きているか

  fun asked() {
    if (askedAt == null) askedAt = now()
  }

  fun answered() {
    askedAt = null
  }

  /** 見回り。窓を外すべきなら真。 */
  fun overdue(): Boolean {
    val t = now()
    return askedAt?.let { t - it > HANG_MS } == true || stoppedAt?.let { t - it > STOP_MS } == true
  }

  private fun reset() {
    session = null
    textSize = null
    dead = false
    stoppedAt = null
    askedAt = null
    hits = emptyList()
    width = 0
    height = 0
  }

  companion object {
    const val HANG_MS = 2_500L
    const val STOP_MS = 10_000L // 終わりのお祝いは長くて 7.5 秒(overlay.js)
  }
}
