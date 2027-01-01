// ダッシュボードと「はじめに」(#78)。拡張の画面のファイルを、そのまま WebView で開く(Mac の PageWindow にあたる)。
// 読むのはアプリに同梱したファイルだけで、ネットへは出ない。chrome.runtime.sendMessage の代わりに口(ui.send)で核へ頼む。

package yomirin.app

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.ViewGroup
import android.view.WindowInsets
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.Toast
import java.io.ByteArrayInputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import yomirin.shell.CoreHost
import yomirin.shell.WebFiles

class PageActivity : Activity() {
  private val ui = CoroutineScope(SupervisorJob() + Dispatchers.Main)
  internal lateinit var web: WebView // テストからも見る
    private set
  private var saving: String? = null // 書き出す中身(置き場を選んでもらう間だけ)

  @SuppressLint("SetJavaScriptEnabled")
  override fun onCreate(saved: Bundle?) {
    super.onCreate(saved)
    val page = intent.getStringExtra(PAGE).takeIf { it in PAGES } ?: DASHBOARD
    web = WebView(this).apply {
      settings.javaScriptEnabled = true
      settings.blockNetworkLoads = true
      settings.allowFileAccess = false
      settings.allowContentAccess = false
      setBackgroundColor(getColor(R.color.bg))
      addJavascriptInterface(Bridge(), "__bridge")
      webViewClient = Client()
      webChromeClient = object : WebChromeClient() { // confirm() を出す
        override fun onCloseWindow(window: WebView) = finish()
      }
    }
    val frame = FrameLayout(this).apply {
      addView(web, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
      setOnApplyWindowInsetsListener { v, insets ->
        val i = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
        v.setPadding(i.left, i.top, i.right, i.bottom)
        WindowInsets.CONSUMED
      }
    }
    setContentView(frame)
    web.loadUrl("${WebFiles.ORIGIN}/extension/src/$page/$page.html")
  }

  override fun onDestroy() {
    ui.cancel()
    web.destroy()
    super.onDestroy()
  }

  private inner class Client : WebViewClient() {
    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
      val path = WebFiles.asset(request.url.toString())
      val bytes = path?.let { runCatching { assets.open(it).use { f -> f.readBytes() } }.getOrNull() }
        ?: return WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
      // 口は、画面の JS が動く前に置く(head の一番上)
      val body = if (path.endsWith(".html")) bytes.decodeToString().replaceFirst("<head>", "<head>$PHONE<script>$BOOT</script>").toByteArray() else bytes
      return WebResourceResponse(WebFiles.mime(path), "utf-8", 200, "OK", mapOf("Cache-Control" to "no-cache"), ByteArrayInputStream(body))
    }

    /** 描画のプロセスが落ちた(裏にある間のメモリ不足など)。真を返さないと、計測ごとアプリが落ちる。 */
    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
      Shell.debug("画面の描画が落ちた")
      finish()
      return true
    }

    /** 画面の中の移動は同梱のページだけ。https のリンクは、ふだんのブラウザで開く。 */
    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
      if (WebFiles.asset(request.url.toString()) != null) return false
      openOutside(request.url)
      return true
    }
  }

  private inner class Bridge {
    // WebView のスレッドから来る
    @JavascriptInterface
    fun env(): String = shell.env.toString()

    @JavascriptInterface
    fun call(id: Int, method: String, args: String) {
      ui.launch {
        val code = try {
          "__reply($id, ${CoreHost.json(CoreHost.json(ask(method, JSONArray(args))))}, null)"
        } catch (e: Exception) {
          "__reply($id, null, ${JSONObject.quote(e.message ?: "?")})"
        }
        web.evaluateJavascript(code, null)
      }
    }
  }

  private suspend fun ask(method: String, args: JSONArray): Any? = when (method) {
    "ui.openUrl" -> openOutside(Uri.parse(args.optString(0)))
    "ui.openPage" -> args.optString(0).takeIf { it in PAGES }?.let { startActivity(intent(this, it)) }
    "ui.close" -> finish()
    "ui.save" -> save(args.optString(0), args.optString(1))
    "log" -> Shell.debug("画面: ${args.optString(0)}")
    else -> shell.pageAsks(method, args)
  }

  /** 本棚の本・説明のページ。https だけ。 */
  private fun openOutside(url: Uri) {
    if (url.scheme == "https") runCatching { startActivity(Intent(Intent.ACTION_VIEW, url)) }
  }

  // MARK: 書き出し(ダッシュボードの「書き出す」)。本人が選んだ場所にだけ書く

  private fun save(name: String, text: String) {
    saving = text
    val i = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/json").putExtra(Intent.EXTRA_TITLE, name)
    @Suppress("DEPRECATION") // androidx.activity を足さない
    runCatching { startActivityForResult(i, SAVE) }.onFailure { saved(false) }
  }

  @Deprecated("androidx.activity を足さない")
  override fun onActivityResult(request: Int, result: Int, data: Intent?) {
    val text = saving.also { saving = null }
    val to = data?.data?.takeIf { request == SAVE && result == RESULT_OK } ?: return // 本人がやめた
    // 場所を選ぶ間に画面が作り直されると、中身が残っていない(text が null)。空のファイルを、書けたことにしない
    saved(text != null && runCatching { checkNotNull(contentResolver.openOutputStream(to, "wt")).use { it.write(text.toByteArray()) } }.isSuccess)
  }

  private fun saved(ok: Boolean) =
    Toast.makeText(this, if (ok) "書き出しました" else "書き出せませんでした。もう一度試してください", Toast.LENGTH_LONG).show()

  companion object {
    const val DASHBOARD = "dashboard"
    const val ONBOARDING = "onboarding"
    private val PAGES = setOf(DASHBOARD, ONBOARDING)
    private const val PAGE = "page"
    private const val SAVE = 1

    fun intent(c: Context, page: String): Intent = Intent(c, PageActivity::class.java).putExtra(PAGE, page)

    /** 拡張の画面は広い窓のつもりで書いてあるので、電話の幅に収める(中身の幅で列が広がらないように)。 */
    private const val PHONE =
      """<meta name="viewport" content="width=device-width, initial-scale=1"><style>main { grid-template-columns: minmax(0, 1fr); } select { min-width: 0; }</style>"""

    /** 画面に置く口(apps/shared/shell/native.js が使う __native と __yomirin)。エラーは文言だけを殻の記録へ。 */
    private val BOOT = """
      (() => {
        const b = globalThis.__bridge, asked = new Map();
        let next = 1;
        globalThis.__yomirin = Object.freeze(JSON.parse(b.env()));
        globalThis.__native = Object.freeze({
          call: (method, ...args) => new Promise((ok, no) => {
            const id = next++;
            asked.set(id, [ok, no]);
            b.call(id, String(method), JSON.stringify(args));
          }),
        });
        globalThis.__reply = (id, json, error) => {
          const pair = asked.get(id);
          asked.delete(id);
          if (!pair) return;
          if (error == null) pair[0](JSON.parse(json)); else pair[1](new Error(error));
        };
        globalThis.close = () => __native.call('ui.close');
        const click = HTMLAnchorElement.prototype.click;
        HTMLAnchorElement.prototype.click = function () {
          if (!this.download || !this.href.startsWith('blob:')) return click.call(this);
          const name = this.download;
          fetch(this.href).then((r) => r.text()).then((text) => __native.call('ui.save', name, text));
        };
        const report = (m) => void __native.call('log', String(m).slice(0, 300)).catch(() => {});
        addEventListener('error', (e) => report(e.message + ' @ ' + (e.filename || '').split('/').pop() + ':' + e.lineno));
        addEventListener('unhandledrejection', (e) => report('unhandled: ' + (e.reason?.message ?? e.reason)));
      })();
    """.trimIndent()
  }
}
