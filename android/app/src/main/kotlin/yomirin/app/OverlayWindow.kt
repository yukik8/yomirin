// 本の上に重ねる窓(#78)。画面と同じ大きさの透明な窓(TYPE_APPLICATION_OVERLAY)に、Mac と同じ絵
// (apps/shared/overlay/)を WebView で載せる。Mac の OverlayPanel にあたる。読書アプリには何もしない(不変条件 1)。
//
// 出すか・どこで触れるかは OverlayGate が決める。ここは、それを窓に映すだけ。
//   - 窓は、本文の枠(rs_text)が届いて初めて作る。届かない間は WebView も作らない(描いてよい所が分からない)
//   - 触れる所は setTouchableRegion で切り出す。無いときは FLAG_NOT_TOUCHABLE で全部を下へ通す
//   - 絵が固まっていないかを 1 秒ごとにたずね、答えが無ければ窓ごと外す

package yomirin.app

import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Region
import android.hardware.display.DisplayManager
import android.hardware.input.InputManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.view.Display
import android.view.View
import android.view.WindowManager
import android.webkit.WebView
import android.widget.FrameLayout
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import org.json.JSONArray
import org.json.JSONObject
import yomirin.shell.Box
import yomirin.shell.OverlayGate
import yomirin.shell.WebFiles

/** メインスレッドから使う。[ask] は、絵からの頼みのうち、核に渡すもの(ui.send・settings)。 */
class OverlayWindow(
  private val context: Context,
  private val env: JSONObject,
  /** 下のアプリへ操作を通せる、窓の不透明度の上限。これより濃いと、Android が下への操作を止める。 */
  through: Float = context.getSystemService(InputManager::class.java).maximumObscuringOpacityForTouch,
  private val newWeb: (Context) -> WebView = ::WebView,
  private val ask: suspend (method: String, args: JSONArray, session: String) -> Any?,
) {
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
  private val main = Handler(Looper.getMainLooper())
  private val gate = OverlayGate(through, SystemClock::uptimeMillis)
  private val windowContext by lazy {
    val display = context.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)
    context.createDisplayContext(display).createWindowContext(WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, null)
  }
  private val windows by lazy { windowContext.getSystemService(WindowManager::class.java) }
  private var open: Open? = null
  private var text: JSONObject? = null

  /** 窓があるか・見えているか・触れる所(テスト用)。 */
  val isOpen: Boolean get() = open != null
  val isVisible: Boolean get() = open?.let { it.root.visibility == View.VISIBLE && it.params.alpha > 0 } == true
  val touchable: List<Box> get() = gate.touchable
  internal var closedBy: String? = null
    private set

  /** 絵の中で JS を動かす(テスト用)。 */
  internal fun evaluate(code: String, done: (String) -> Unit = {}) {
    open?.web?.evaluateJavascript(code) { done(it ?: "null") }
  }

  /** 描画のプロセスを落とす(テスト用)。 */
  internal fun crashForTest() {
    open?.web?.webViewRenderProcess?.terminate()
  }

  private class Open(val root: FrameLayout, val web: WebView, val params: WindowManager.LayoutParams) {
    var loaded = false
    val waiting = ArrayList<String>()
  }

  /** セッションが始まった。窓は、描いてよい所が分かってから作る。 */
  fun attach(session: String) {
    remove()
    text = null
    gate.attach(session)
  }

  /** 計測中の読書アプリが前か。 */
  fun follow(front: Boolean) {
    val before = gate.visible
    gate.front(front)
    if (open != null && !Settings.canDrawOverlays(context)) return die("重ねる許可が切れた")
    if (gate.visible != before) tellVisible()
    apply()
  }

  /** 核と、ページを読む所(#79)からの合図。rs_text の枠は、画面の左上からの dp。 */
  fun send(msg: JSONObject) {
    if (!gate.alive) return
    when (msg.optString("type")) {
      "rs_text" -> {
        if (gate.stopping) return // 終わったあとに遅れて届いた
        text = msg.optJSONObject("rect") ?: return
        val screen = windows.maximumWindowMetrics.bounds
        gate.text(screen.width(), screen.height())
        if (open == null && !create()) return
      }
      "rs_stop" -> {
        // 余白がどこか分からないときは、お祝いを描かない
        if (!gate.knowsText) msg.put("celebrate", false)
        stop()
      }
    }
    post(msg)
    apply()
  }

  /** 計測が終わった。その場で触れなくし、片付けの知らせが来なくても、しばらくで外す(OverlayGate)。 */
  fun stop() {
    if (!gate.alive) return
    if (open == null) return close()
    gate.stop()
    apply()
  }

  private fun tellVisible() = post(JSONObject().put("type", "rs_visible").put("on", gate.visible))

  private fun post(msg: JSONObject) {
    val o = open ?: return
    val code = "globalThis.__overlay?.(${msg.put("session", gate.session)})"
    if (o.loaded) o.web.evaluateJavascript(code, null) else o.waiting += code
  }

  // MARK: 窓

  private fun create(): Boolean {
    if (!Settings.canDrawOverlays(context)) return false
    val c = windowContext
    // 作れないことがある(WebView の更新の途中など)。そのときは、このセッションでは出さない
    val web = runCatching { newWeb(c) }.getOrElse {
      gate.died()
      return false
    }
    web.setBackgroundColor(Color.TRANSPARENT)
    val root = object : FrameLayout(c) {
      override fun onSizeChanged(w: Int, h: Int, oldW: Int, oldH: Int) {
        val before = gate.visible
        gate.resized(w, h)
        if (gate.visible != before) tellVisible()
        main.post(::apply)
      }

      override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        main.post(::apply)
      }
    }
    root.addView(web, WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT)
    val params = WindowManager.LayoutParams(
      WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT,
      WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, THROUGH, PixelFormat.TRANSLUCENT,
    ).apply {
      alpha = gate.alpha
      fitInsetsTypes = 0 // 画面の左上を原点にする(撮ったコマと同じ座標)
      layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
      title = "よみりん"
    }
    val o = Open(root, web, params)
    if (runCatching { windows.addView(root, params) }.isFailure) {
      web.destroy()
      gate.died()
      return false
    }
    open = o
    val session = gate.session!!
    WebHost(
      web, env, scope, head = "",
      ask = { method, args -> asked(session, method, args) },
      onGone = { if (open === o) die("絵が落ちた") },
      onLoaded = {
        o.loaded = true
        o.waiting.forEach { web.evaluateJavascript(it, null) }
        o.waiting.clear()
      },
    )
    web.loadUrl("${WebFiles.ORIGIN}/apps/shared/overlay/overlay.html?s=${Uri.encode(session)}")
    main.postDelayed(check, CHECK_MS)
    Shell.debug("重ねる窓を作った")
    return true
  }

  /** gate の決めたことを窓に映す。 */
  private fun apply() {
    val o = open ?: return
    val areas = gate.touchable
    val surface = o.root.rootSurfaceControl
    val region = Region().apply { for (b in areas) union(android.graphics.Rect(b.left, b.top, b.right, b.bottom)) }
    surface?.setTouchableRegion(region) // 触れるようにする前に、先に切り出す
    o.root.visibility = if (gate.placed) View.VISIBLE else View.GONE
    val flags = if (areas.isEmpty() || surface == null) THROUGH else THROUGH and WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE.inv()
    if (o.params.flags == flags && o.params.alpha == gate.alpha) return
    o.params.flags = flags
    o.params.alpha = gate.alpha
    if (runCatching { windows.updateViewLayout(o.root, o.params) }.isFailure) die("窓を直せない")
  }

  private val check = object : Runnable {
    override fun run() {
      val o = open ?: return
      if (gate.overdue()) return if (gate.stopping) close() else die("絵が答えない")
      if (!Settings.canDrawOverlays(context)) return die("重ねる許可が切れた")
      gate.asked()
      o.web.evaluateJavascript("1") { if (open === o) gate.answered() }
      main.postDelayed(this, CHECK_MS)
    }
  }

  private fun die(why: String) {
    closedBy = why
    Shell.debug("重ねた絵をやめる: $why")
    gate.died()
    remove()
  }

  fun close() {
    gate.session?.let(gate::done)
    remove()
  }

  private fun remove() {
    val o = open ?: return
    open = null
    main.removeCallbacks(check)
    runCatching { windows.removeViewImmediate(o.root) }
    o.root.removeAllViews()
    o.web.destroy()
  }

  // MARK: 絵からの頼み

  private suspend fun asked(session: String, method: String, args: JSONArray): Any? = when (method) {
    "overlay.hit" -> {
      if (args.optString(1) == session) hit(session, args.optJSONArray(0) ?: JSONArray())
      null
    }
    "overlay.done" -> {
      // いま返事を返している WebView を壊さないよう、あとで外す
      if (args.optString(0) == session) main.post { if (gate.done(session)) remove() }
      null
    }
    "settings" -> (ask(method, args, session) as? JSONObject ?: JSONObject()).put("text", text ?: JSONObject.NULL)
    "ui.send" -> ask(method, args, session)
    "log" -> Shell.debug("絵: ${args.optString(0)}")
    else -> throw IllegalArgumentException("その頼みは受けない: $method")
  }

  private fun hit(session: String, areas: JSONArray) {
    val k = context.resources.displayMetrics.density
    gate.hits(
      session,
      (0 until areas.length()).map(areas::getJSONObject).map {
        val x = it.optDouble("x", 0.0)
        val y = it.optDouble("y", 0.0)
        Box(
          Math.floor(x * k).toInt(), Math.floor(y * k).toInt(),
          Math.ceil((x + it.optDouble("w", 0.0)) * k).toInt(), Math.ceil((y + it.optDouble("h", 0.0)) * k).toInt(),
        )
      },
    )
    apply()
  }

  private companion object {
    const val CHECK_MS = 1_000L
    const val THROUGH = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
      WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
      WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
      WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
      WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED
  }
}
