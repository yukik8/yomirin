// 読書アプリの画面を撮る、ただ1つの入口(#79)。MediaProjection(画面の共有)を使うのはこのファイルだけ。
//
// 撮ってよいかは CaptureGate が決める(計測中で、始めた読書アプリが前の間だけ)。よくない間は、端末からの絵の受け口そのものを外す。
// 絵はメモリの中の最後の1枚だけで、次の1枚が来たら捨てる。ファイルにもサーバにも出さない(約束 11)。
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
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.WindowManager
import yomirin.shell.BodyInsets
import yomirin.shell.CaptureGate
import yomirin.shell.GrayFrame
import yomirin.shell.PageTracker
import yomirin.shell.PageWatcher
import yomirin.shell.Shrink

/** どのスレッドから呼んでもよい。[onEvents] と [onSharing] は、撮るためのスレッドから呼ぶ。 */
class ScreenCapture(
  private val context: Context,
  /** 本文を探す範囲から外す上下の帯。読書アプリごとの値は、本物の画面を見てから決める(#79)。 */
  insets: BodyInsets = BodyInsets(0.0, 0.0),
  private val onEvents: (List<PageTracker.Event>) -> Unit,
  /** 共有を持っているかが替わった。 */
  private val onSharing: (Boolean) -> Unit,
) {
  private val eyes = Handler(HandlerThread("yomirin-eyes").apply { start() }.looper)
  private val gate = CaptureGate(SystemClock::elapsedRealtime)
  private val watcher = PageWatcher(gate, insets) { _, events -> onEvents(events) }
  private var share: Share? = null
  private var ticking = false

  /** いまの共有と、絵の受け口。 */
  private class Share(val projection: MediaProjection) {
    var display: VirtualDisplay? = null
    var reader: ImageReader? = null
    var receiving = false
    var last: Image? = null
    var fresh = false
    var frame: GrayFrame? = null
  }

  /** 何枚受け取ったか・いまのコマ(テスト用)。 */
  @Volatile internal var received = 0
    private set
  @Volatile internal var seen: GrayFrame? = null
    private set

  /** 本人が共有を許した(WatchService が、前面サービスを「画面の共有」の種類にしてから呼ぶ)。 */
  fun granted(projection: MediaProjection) {
    eyes.post {
      drop()
      val s = Share(projection)
      share = s
      projection.registerCallback(object : MediaProjection.Callback() {
        override fun onStop() { // 本人が止めた・画面のロック・ほかの共有
          if (share === s) drop()
        }

        override fun onCapturedContentResize(width: Int, height: Int) {
          if (share === s) resized(s, width, height)
        }

        override fun onCapturedContentVisibilityChanged(isVisible: Boolean) {
          if (share !== s) return
          gate.visible(isVisible)
          apply()
        }
      }, eyes)
      gate.granted()
      onSharing(true)
      eyes.postDelayed({ if (share === s && gate.overdue()) drop() }, CaptureGate.START_MS + 1_000)
    }
  }

  /** 計測が始まった・終わった。 */
  fun measuring(on: Boolean) {
    eyes.post {
      if (!on) return@post drop()
      if (gate.started() != null) apply()
    }
  }

  /** 始めた読書アプリが前にあると、いま分かっているか。 */
  fun reading(on: Boolean) {
    eyes.post {
      gate.reading(on)
      apply()
    }
  }

  // MARK: 撮るためのスレッドの中

  /** gate の決めたとおりに、受け口を付け外しする。 */
  private fun apply() {
    val s = share ?: return
    if (gate.shooting == s.receiving) return
    if (gate.shooting) {
      if (s.display == null && !open(s)) return drop()
      s.receiving = true
      s.display?.surface = s.reader?.surface
    } else {
      s.receiving = false
      s.display?.surface = null
      forget(s)
    }
    if (!ticking) tick()
  }

  /** 撮り始める。1回の許しで作れるのは1つだけなので、計測の間は作り直さない(大きさは resized で替える)。 */
  private fun open(s: Share): Boolean = try {
    val m = context.getSystemService(WindowManager::class.java).maximumWindowMetrics.bounds
    s.reader = reader(s, m.width(), m.height())
    s.display = s.projection.createVirtualDisplay("yomirin", m.width(), m.height(), dpi(), 0, null, null, null)
    s.display != null
  } catch (e: RuntimeException) { // 許しを使い終えている・もう止まっている
    Log.w(TAG, "撮れない: ${e.javaClass.simpleName}")
    false
  }

  private fun dpi() = context.resources.configuration.densityDpi

  private fun reader(s: Share, w: Int, h: Int) = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 3).apply {
    setOnImageAvailableListener({ r ->
      val image = runCatching { r.acquireLatestImage() }.getOrNull() ?: return@setOnImageAvailableListener
      if (share !== s || s.reader !== r || !gate.shooting) return@setOnImageAvailableListener image.close()
      s.last?.close()
      s.last = image
      s.fresh = true
      received++
    }, eyes)
  }

  private fun resized(s: Share, w: Int, h: Int) {
    val old = s.reader ?: return // まだ撮り始めていない
    if (w <= 0 || h <= 0 || (old.width == w && old.height == h)) return
    forget(s)
    s.reader = reader(s, w, h)
    s.display?.resize(w, h, dpi())
    s.display?.surface = if (s.receiving) s.reader?.surface else null
    old.close()
  }

  private fun tick() {
    val s = share
    val pass = gate.pass
    ticking = s != null && pass != null
    if (s == null || pass == null) return
    if (s.receiving) {
      if (s.fresh) s.frame = s.last?.let(::shrink)
      s.fresh = false
      seen = s.frame
      watcher.step(pass, s.frame, SystemClock.elapsedRealtime())
    } else {
      watcher.step(pass, null, SystemClock.elapsedRealtime())
    }
    eyes.postDelayed(::tick, PageWatcher.INTERVAL_MS)
  }

  private fun shrink(image: Image): GrayFrame {
    val p = image.planes[0]
    return Shrink.gray(p.buffer, image.width, image.height, p.pixelStride, p.rowStride, dpi() / 160.0)
  }

  /** 持っている絵を捨てる。 */
  private fun forget(s: Share) {
    s.last?.close()
    s.last = null
    s.fresh = false
    s.frame = null
    seen = null
  }

  /** 共有を手放す。計測は続いていてもよい(時間と離脱だけになる)。 */
  private fun drop() {
    val s = share ?: return
    share = null
    gate.close()
    watcher.stop()
    forget(s)
    s.display?.release()
    s.reader?.close()
    runCatching { s.projection.stop() }
    onSharing(false)
  }

  private companion object {
    const val TAG = "yomirin"
  }
}
