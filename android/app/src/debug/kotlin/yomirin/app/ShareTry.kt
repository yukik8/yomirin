// 開発版だけの、「共有の試し」(#79)。本物の読書アプリを「1つのアプリ」の共有で撮れるかを、端末で確かめる。
// 本番と同じ道(ShareActivity → ScreenCapture → 計測)を通し、外に出すのは数だけ: 共有のしかた・撮れた絵の枚数と大きさ・真っ黒か・
// 列の数・めくりの数。**絵も、絵から読んだ字も、残さない。** 字はそもそも読まない。
//
// 計測を1回始めるので、開発版の記録に、時間・離脱・めくりがふつうに残る。

package yomirin.app

import android.app.Activity
import android.media.Image
import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import yomirin.shell.BodyInsets
import yomirin.shell.GrayFrame
import yomirin.shell.PageColumns
import yomirin.shell.PageFrames
import yomirin.shell.PageTracker
import yomirin.shell.SessionDriver.Start
import yomirin.shell.ShareProbe

internal object ShareTry {
  private const val ASK_MS = 60_000L // 共有の画面で、人がアプリを選ぶまで
  private const val FRONT_MS = 12_000L // 許しは、計測を始めないと 15 秒ほどで手放される(CaptureGate.START_MS)
  private const val EVERY_MS = 5_000L

  val log = MutableStateFlow("")
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
  private var job: Job? = null

  /** メインスレッドから。試している途中なら、そう言うだけ。 */
  fun start(from: Activity) {
    if (job?.isActive == true) return say("まだ試している途中(共有の画面でやめたときは、1分ほどで終わる)")
    log.value = ""
    job = scope.launch {
      val shell = from.shell
      val seen = Seen()
      try {
        run(from, shell, seen)
      } catch (e: CancellationException) {
        throw e
      } catch (e: Exception) {
        say("試せなかった: ${e.javaClass.simpleName}")
      } finally {
        shell.onFoundForTest = null
        shell.capture.onLookForTry = null
        // 計測を始められなかったら、許しを持ったまま待たない(計測が終わったときは、もう手放してある)
        if (runCatching { shell.run { it.live == null } }.getOrDefault(true)) shell.capture.measuring(null)
        say("終わり")
      }
    }
  }

  /** 画面とログの両方へ。数だけで、書名も本の字も入らない。 */
  private fun say(s: String) {
    Log.i("yomirin", "共有の試し: $s")
    log.value += s + "\n"
  }

  private suspend fun run(from: Activity, shell: Shell, seen: Seen) {
    say("${android.os.Build.MODEL} / Android ${android.os.Build.VERSION.RELEASE}")
    missing(shell)?.let { return say(it) }
    shell.onFoundForTest = { events -> seen.turns += events.count { it == PageTracker.Event.Turn } }
    shell.capture.onLookForTry = seen::look

    say("共有の画面で「1つのアプリ」と、読書アプリを選んでください")
    val kind = coroutineScope {
      val answer = async(start = CoroutineStart.UNDISPATCHED) { withTimeoutOrNull(ASK_MS) { shell.checked.first() } }
      from.startActivity(ShareActivity.intent(from))
      answer.await()
    }
    say("共有のしかた: ${name(kind)}")
    if (kind != ShareProbe.Kind.APP) return

    coroutineScope {
      val later = launch { shell.checked.collect { say("共有を手放した: ${name(it)}") } }
      try {
        measure(shell, seen)
      } finally {
        later.cancel()
      }
    }
  }

  private suspend fun missing(shell: Shell): String? = when {
    !shell.capture.shareable -> "この Android では共有をたずねない(15 から)"
    !shell.device.canSeeUsage() || !shell.device.canOverlay() -> "許可が足りない(使用状況へのアクセス・他のアプリの上に重ねて表示)"
    !shell.run { it.onboarded() } -> "「はじめに」がまだ"
    !shell.state.value.watching -> "「見張り」が切れている"
    shell.run { it.live != null } -> "計測中。「終える」を押してから"
    else -> null
  }

  /** 選んだ読書アプリが前に出たら計測を始め、終わるまで数を出す。終えるのは、いつもの「終える」。 */
  private suspend fun measure(shell: Shell, seen: Seen) {
    var start = Start.NOT_IN_FRONT
    withTimeoutOrNull(FRONT_MS) {
      while (start == Start.NOT_IN_FRONT) {
        start = shell.run { shell.poll(); it.read() }
        if (start == Start.NOT_IN_FRONT) delay(500)
      }
    }
    if (start != Start.STARTED) {
      return say(
        when (start) {
          Start.NOT_IN_FRONT -> "読書アプリが前に出なかった"
          Start.NO_BOOK -> "その読書アプリの「いま読む本」を選んでいない"
          else -> "計測を始められなかった($start)"
        },
      )
    }
    say("計測を始めた。めくってみてください。終わりは、通知の「終える」")
    var last = ""
    while (true) {
      val going = shell.run { it.live != null }
      val now = seen.toString()
      if (now != last || !going) say(now)
      last = now
      if (!going) return
      delay(EVERY_MS)
    }
  }

  private fun name(kind: ShareProbe.Kind?) = when (kind) {
    ShareProbe.Kind.APP -> "1つのアプリ"
    ShareProbe.Kind.WHOLE -> "画面全体(撮らない)"
    ShareProbe.Kind.OTHER -> "始めた読書アプリではない、または絵が届かない"
    ShareProbe.Kind.UNKNOWN -> "確かめられない(撮らない)"
    null -> "共有を選ばなかった"
  }

  /** 見えた絵の数。絵は持たない。look は撮るスレッドから、文にするのは別のスレッドから。 */
  internal class Seen {
    private var still = 0
    @Volatile private var looks = 0
    @Volatile private var size = ""
    @Volatile private var black = 0
    @Volatile private var lines = "列はまだ"
    @Volatile var turns = 0 // 足すのは撮るスレッドだけ

    /** 0.4 秒ごとに、いま持っている1枚で呼ばれる。[fresh]: 前のときから替わった。[small]: それを縮めたコマ。 */
    fun look(image: Image, small: GrayFrame?, fresh: Boolean) {
      if (fresh) {
        still = 0
        looks++
        size = "${image.width}×${image.height}"
        if (isBlack(image)) black++
      } else if (++still == 2) { // 画面が止まっているときに1回だけ(めくりを見るのを遅らせない)
        lines = small?.let { columns(image, it) } ?: "列が無い"
      }
    }

    override fun toString() = if (looks == 0) "絵がまだ届かない" else "絵 $looks 枚($size)・真っ黒 $black 枚・$lines・めくり $turns"
  }

  /** どこも真っ黒か(撮らせないアプリの絵)。暗い配色の本は、字が明るいので当たらない。 */
  private fun isBlack(image: Image): Boolean {
    val p = image.planes[0]
    val b = p.buffer
    for (y in 0 until image.height step 4) {
      for (x in 0 until image.width step 4) {
        val i = y * p.rowStride + x * p.pixelStride
        for (c in 0..2) if ((b.get(i + c).toInt() and 0xff) > 8) return false
      }
    }
    return true
  }

  /** 本文の枠の中の、縦書きの列の数。枠が無ければ null。 */
  private fun columns(image: Image, small: GrayFrame): String? {
    val rect = PageFrames.textRect(small, BodyInsets(0.0, 0.0)) ?: return null
    if (!rect.vertical) return "横書き(列は数えない)"
    val k = image.width / (small.width / small.scale) // 1dp の px
    val left = (rect.left * k).toInt().coerceIn(0, image.width - 1)
    val top = (rect.top * k).toInt().coerceIn(0, image.height - 1)
    val w = (rect.right * k).toInt().coerceIn(left + 1, image.width) - left
    val h = (rect.bottom * k).toInt().coerceIn(top + 1, image.height) - top
    val p = image.planes[0]
    val rows = p.buffer.duplicate()
    val row = ByteArray((w - 1) * p.pixelStride + 3)
    val gray = ByteArray(w * h)
    for (y in 0 until h) {
      rows.position((top + y) * p.rowStride + left * p.pixelStride)
      rows.get(row)
      for (x in 0 until w) {
        val i = x * p.pixelStride
        gray[y * w + x] = ((299 * (row[i].toInt() and 0xff) + 587 * (row[i + 1].toInt() and 0xff) + 114 * (row[i + 2].toInt() and 0xff)) / 1000).toByte()
      }
    }
    return "縦書き ${PageColumns.columns(PageColumns.bands(GrayFrame(w, h, gray, k))).cols.size} 列"
  }
}
