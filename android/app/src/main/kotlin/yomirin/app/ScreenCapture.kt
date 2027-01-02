// 読書アプリの画面を撮る、ただ1つの入口(#79)。MediaProjection(画面の共有)を使うのはこのファイルだけ。
//
// 撮ってよいかは CaptureGate が決める(計測中で、始めた読書アプリが前の間だけ)。よくない間は、端末からの絵の受け口そのものを外す。
// 絵はメモリの中の最後の1枚だけで、次の1枚が来たら捨てる。ファイルにもサーバにも出さない(約束 11)。
//
// 撮るのは「1つのアプリ」の共有だけ。画面全体の共有だと分かったとき・どちらか分からないときは、共有を手放す(ShareProbe)。
// 見分けるには、端末に写し始めてもらう必要がある。その間の受け口は 1×1 画素で、届いた絵は一度も取り出さずに捨てる。
//
// 絵は画面が変わったときにだけ届く。届いたらすぐ受け取り、いちばん新しい1枚を持っておく(受け取らずにためると、ためる場所が
// いっぱいになったあとの変化を落とし、めくりの途中の絵のまま止まる)。見るのは 0.4 秒ごとで、変わっていなければ前のコマを使う。

package yomirin.app

import android.content.Context
import android.graphics.PixelFormat
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.WindowManager
import java.util.function.Consumer
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine
import yomirin.shell.BodyInsets
import yomirin.shell.CaptureGate
import yomirin.shell.GrayFrame
import yomirin.shell.PageTracker
import yomirin.shell.PageWatcher
import yomirin.shell.ShareProbe
import yomirin.shell.Shrink

/** どのスレッドから呼んでもよい。[onEvents] と [onSharing] は、撮るためのスレッドから呼ぶ。[onEvents] には、撮った計測の番号を添える。 */
class ScreenCapture(
  private val context: Context,
  /** 本文を探す範囲から外す上下の帯。読書アプリごとの値は、本物の画面を見てから決める(#79)。 */
  insets: BodyInsets = BodyInsets(0.0, 0.0),
  private val onEvents: (session: String, List<PageTracker.Event>) -> Unit,
  /** 共有を持っているかが替わった。 */
  private val onSharing: (Boolean) -> Unit,
  /** 共有のしかたが分かった。APP でなければ、もう手放してある(計測は始められるし、続く)。APP のあとで、もう1度 OTHER を呼ぶことがある。 */
  private val onChecked: (ShareProbe.Kind) -> Unit,
) {
  private val eyes = Handler(HandlerThread("yomirin-eyes").apply { start() }.looper)
  private val gate = CaptureGate(SystemClock::elapsedRealtime)
  private val watcher = PageWatcher(gate, insets) { _, events -> share?.session?.let { onEvents(it, events) } }
  private var share: Share? = null
  private var ticking = false

  /** いまの共有と、絵の受け口。 */
  private class Share(val projection: MediaProjection, val probe: ShareProbe) {
    var display: VirtualDisplay? = null
    var reader: ImageReader? = null
    var receiving = false

    /** 受け口を付けたあとで、見えなくなったと知らされたか。 */
    var away = false

    /** 読書アプリが出てくる動きが終わるのを待っているか(受け口は外してある)。[settles] は、待ち始めた回数。 */
    var settling = false
    var settles = 0
    var last: Image? = null
    var fresh = false
    var frame: GrayFrame? = null
    var width = 0
    var height = 0

    /** この共有で撮っている計測(1つの共有は、1回の計測にだけ使う)。 */
    var session: String? = null
  }

  private val windows = context.getSystemService(WindowManager::class.java)
  private val recorded = Consumer<Int> { told(it) }

  /**
   * 共有をたずねてよい端末か。Android 14 は、よみりんの画面が録られているかを答えられず、画面全体の共有を見分けきれないので、
   * たずねない(計測は、時間と離脱だけ)。替えるのはテストだけ(14 でも、許しの画面から先を通して確かめる)。
   */
  @Volatile internal var shareable = Build.VERSION.SDK_INT >= 35

  /** 全体の共有でも撮るか(テスト用。離れた先の画面が届く形で、撮らないことを確かめる)。 */
  @Volatile internal var takesWholeForTest = false

  /** 共有のしかたを決めるのを待たせる(テスト用。確かめている間に起きることを、間合いに左右されずに試す)。 */
  @Volatile internal var holdForTest = false

  /** 縮める1行ごとに呼ぶ(テスト用。遅い端末の代わりに待たせる)。 */
  @Volatile internal var onRowForTest: (() -> Unit)? = null

  /** 持っている1枚を見るたびに呼ぶ(開発版の「共有の試し」だけが使う。数を数えるだけで、絵は渡したあとすぐ手放す)。 */
  @Volatile internal var onLookForTry: ((image: Image, small: GrayFrame?, fresh: Boolean) -> Unit)? = null

  /** 何枚受け取ったか・いまのコマ(テスト用)。 */
  @Volatile internal var received = 0
    private set
  @Volatile internal var seen: GrayFrame? = null
    private set

  /**
   * 本人がもう1度許した。新しい共有を始める**前に**、いまの共有を手放し、終わるまで待つ(WatchService が呼ぶ)。始めると端末が前の
   * 共有を止め、その知らせ(onStop)が granted より先に届いて、「共有が終わった」と知らせてしまうため。戻ったあと、granted まで
   * 「終わった」は出ない。
   */
  suspend fun replacing() = suspendCancellableCoroutine { done ->
    eyes.post {
      drop(next = true)
      done.resume(Unit)
    }
  }

  /** 新しい共有を始められなかった。replacing で知らせなかった「終わった」を知らせる。 */
  fun notReplaced() {
    eyes.post { if (share == null) onSharing(false) }
  }

  /** 本人が共有を許した(WatchService が、前面サービスを「画面の共有」の種類にしてから呼ぶ)。 */
  fun granted(projection: MediaProjection) {
    eyes.post {
      drop(next = true)
      val s = Share(projection, ShareProbe(SystemClock.elapsedRealtime()))
      share = s
      projection.registerCallback(object : MediaProjection.Callback() {
        override fun onStop() { // 本人が止めた・画面のロック・ほかの共有
          if (share === s) drop()
        }

        override fun onCapturedContentResize(width: Int, height: Int) {
          if (share === s && width > 0 && height > 0) resized(s, width, height)
        }

        override fun onCapturedContentVisibilityChanged(isVisible: Boolean) {
          if (share !== s) return
          s.probe.visible(isVisible)
          if (!s.receiving || s.settling) return // 受け口を付けたときに、いまの様子をあらためて知らせてくる
          if (!isVisible) {
            s.away = true
            gate.visible(false)
            forget(s)
          } else if (s.away) {
            settle(s)
          }
        }
      }, eyes)
      gate.granted()
      onSharing(true)
      if (!open(s)) {
        drop()
        return@post onChecked(ShareProbe.Kind.UNKNOWN)
      }
      check(s)
      eyes.postDelayed({ if (share === s && gate.overdue()) drop() }, CaptureGate.START_MS + 1_000)
    }
  }

  /** よみりんの不透明な画面が、いちばん前に出た・引いた(ShareActivity)。 */
  fun covered(on: Boolean) {
    covered = on
    eyes.post { share?.probe?.covered(on) }
  }

  /** 確かめている間に、本人がほかへ行った。確かめようが無いので、知らせずに手放す(計測は始められる)。 */
  fun left() {
    eyes.post { if (share?.probe?.answer == null) drop() }
  }

  @Volatile private var covered = false

  /** 計測が始まった([session] はその番号)・終わった(null)。 */
  fun measuring(session: String?) {
    eyes.post {
      if (session == null) return@post drop()
      if (gate.started() == null) return@post
      share?.session = session
      apply()
    }
  }

  /** 離れた印。撮るスレッドが手いっぱいでも(縮めている途中など)、頼みの順番を待たずに効かせる。 */
  @Volatile private var here = false

  /** 始めた読書アプリが前にあると、いま分かっているか。[atMs] は、前のアプリを端末から読んだ時刻(elapsedRealtime)。 */
  fun reading(on: Boolean, atMs: Long) {
    here = on
    if (!on) seen = null
    eyes.post {
      gate.reading(on, atMs)
      apply()
    }
  }

  // MARK: 撮るためのスレッドの中

  /**
   * 読書アプリが出てきた(計測の始まり・離れて戻った・また見えるようになった)。出てくる動きの途中は、暗い絵や半分だけの絵が届き、
   * そのあと画面が動かなければ、次の絵は来ない。動きが終わるころに受け口を付けて、初めの1枚からちゃんとした絵をもらう。
   */
  private fun settle(s: Share) {
    val n = ++s.settles
    s.settling = true
    s.away = false
    gate.visible(false)
    s.display?.surface = null
    eyes.postDelayed({
      if (share !== s || !s.receiving || s.settles != n) return@postDelayed
      s.settling = false
      gate.visible(true)
      if (s.reader?.let { it.width == s.width && it.height == s.height } != true) fit(s)
      s.display?.surface = s.reader?.surface
    }, SETTLE_MS)
  }

  /** gate の決めたとおりに、受け口を付け外しする。 */
  private fun apply() {
    val s = share ?: return
    if (gate.open == s.receiving) return
    if (gate.open) {
      s.receiving = true
      settle(s)
    } else {
      s.receiving = false
      s.settling = false
      s.display?.surface = null
      forget(s)
    }
    if (!ticking) tick()
  }

  /**
   * 写し始めてもらう。1回の許しで作れるのは1つだけなので、共有の間は作り直さない(大きさは fit で替える)。受け口が無いと端末は
   * 「相手が見えるか」を知らせないので、見分けるまでは 1×1 画素の、だれも取り出さない受け口を付けておく。
   */
  private fun open(s: Share): Boolean = try {
    windows.maximumWindowMetrics.bounds.let { s.width = it.width(); s.height = it.height() }
    s.reader = ImageReader.newInstance(1, 1, PixelFormat.RGBA_8888, 2)
    s.display = s.projection.createVirtualDisplay("yomirin", 1, 1, dpi(), 0, s.reader?.surface, null, null)
    s.display != null
  } catch (e: RuntimeException) { // 許しを使い終えている・もう止まっている
    Log.w(TAG, "撮れない: ${e.javaClass.simpleName}")
    false
  }

  private fun dpi() = context.resources.configuration.densityDpi

  private fun reader(s: Share, w: Int, h: Int) = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 3).apply {
    setOnImageAvailableListener({ r ->
      val image = runCatching { r.acquireLatestImage() }.getOrNull() ?: return@setOnImageAvailableListener
      if (share !== s || s.reader !== r || !gate.shooting || !here) return@setOnImageAvailableListener image.close()
      s.last?.close()
      s.last = image
      s.fresh = true
      received++
    }, eyes)
  }

  /**
   * 共有のしかたが決まるまで、端末に聞く。「録られているか」は、知らせを待たずにその場で聞き直す(登録したときに返る答えが、
   * いまの答え。知らせが遅れても間違えない)。
   */
  private fun check(s: Share) {
    if (share !== s) return
    if (holdForTest) {
      eyes.postDelayed({ check(s) }, CHECK_MS)
      return
    }
    s.probe.covered(covered)
    if (covered) ask(s)
    s.probe.step(SystemClock.elapsedRealtime())
    when (val kind = s.probe.answer) {
      null -> eyes.postDelayed({ check(s) }, CHECK_MS)
      else -> answered(s, kind)
    }
  }

  private fun ask(s: Share) {
    if (Build.VERSION.SDK_INT < 35) return
    unlisten()
    runCatching { windows.addScreenRecordingCallback(eyes::post, recorded) }
      .onSuccess { s.probe.recorded(it == WindowManager.SCREEN_RECORDING_STATE_VISIBLE) }
  }

  private fun unlisten() {
    if (Build.VERSION.SDK_INT >= 35) runCatching { windows.removeScreenRecordingCallback(recorded) }
  }

  /** よみりんの画面が録られているかが替わった。決めたあとも、共有の間は聞き続ける。 */
  private fun told(state: Int) {
    val s = share ?: return
    if (Build.VERSION.SDK_INT < 35 || state != WindowManager.SCREEN_RECORDING_STATE_VISIBLE) return
    val before = s.probe.answer
    s.probe.recorded(true)
    if (before == ShareProbe.Kind.APP) other() // よみりんの画面が写る共有だった。まだ決まっていなければ、次の check が答える
  }

  private fun answered(s: Share, kind: ShareProbe.Kind) {
    Log.i(TAG, "共有: $kind")
    s.display?.surface = null // 1×1 の受け口を外す
    if (kind == ShareProbe.Kind.APP || takesWholeForTest) {
      gate.confirmed()
      apply()
    } else {
      drop()
    }
    onChecked(kind)
  }

  /** 1つのアプリの共有だが、始めた読書アプリではなかった。 */
  private fun other() {
    Log.i(TAG, "共有: ほかのアプリ")
    drop()
    onChecked(ShareProbe.Kind.OTHER)
  }

  private fun resized(s: Share, w: Int, h: Int) {
    s.width = w
    s.height = h
    if (s.receiving && !s.settling) fit(s) // 見分けている間・受け取っていない間は、次に受け取るときに合わせる
  }

  /** 受け口を、いま写しているものの大きさに作り直して付ける。 */
  private fun fit(s: Share) {
    val old = s.reader
    if (old != null && old.width == s.width && old.height == s.height) return
    forget(s)
    gate.resized()
    s.reader = reader(s, s.width, s.height)
    s.display?.resize(s.width, s.height, dpi())
    s.display?.surface = s.reader?.surface
    old?.close()
  }

  private fun tick() {
    val s = share
    val pass = gate.pass
    ticking = s != null && pass != null
    if (s == null || pass == null) return
    if (gate.wrong(holding = s.last != null)) {
      ticking = false
      return other()
    }
    if (gate.shooting && here) {
      val fresh = s.fresh
      if (fresh) s.frame = s.last?.let(::shrink)
      s.fresh = false
      seen = s.frame.takeIf { here }
      watcher.step(pass, s.frame.takeIf { here }, SystemClock.elapsedRealtime())
      if (share === s && here) onLookForTry?.let { look -> s.last?.let { look(it, s.frame, fresh) } }
    } else {
      watcher.step(pass, null, SystemClock.elapsedRealtime())
    }
    eyes.postDelayed(::tick, PageWatcher.INTERVAL_MS)
  }

  /** 途中で離れたら、やめて null。 */
  private fun shrink(image: Image): GrayFrame? {
    val p = image.planes[0]
    return Shrink.gray(p.buffer, image.width, image.height, p.pixelStride, p.rowStride, dpi() / 160.0) {
      onRowForTest?.invoke()
      here
    }
  }

  /** 持っている絵を捨てる。 */
  private fun forget(s: Share) {
    s.last?.close()
    s.last = null
    s.fresh = false
    s.frame = null
    seen = null
  }

  /**
   * 共有を手放す。計測は続いていてもよい(時間と離脱だけになる)。[next]: すぐ次の共有に替える。このときは「共有が終わった」と
   * 知らせない。知らせは遅れて届くので、次の共有のために前面サービスに付けた種類まで外してしまう。
   */
  private fun drop(next: Boolean = false) {
    val s = share ?: return
    share = null
    unlisten()
    gate.close()
    watcher.stop()
    forget(s)
    s.display?.release()
    s.reader?.close()
    runCatching { s.projection.stop() }
    if (!next) onSharing(false)
  }

  private companion object {
    const val TAG = "yomirin"
    const val CHECK_MS = 50L

    /** 読書アプリが出てくる動きが終わるまで待つ長さ。 */
    const val SETTLE_MS = 800L
  }
}
