// 同梱した画面を WebView で開くときの共通の所(#78): ファイルを返す・ネットワークを塞ぐ・JS の口(__native と __yomirin)。
// ダッシュボード(PageActivity)と、本の上の絵(OverlayWindow)が使う。受ける頼みは、それぞれが決める。

package yomirin.app

import android.annotation.SuppressLint
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import java.io.ByteArrayInputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import yomirin.shell.CoreHost
import yomirin.shell.WebFiles

/** メインスレッドから使う。[head] は、画面の JS より先に入れるもの(HTML)。 */
class WebHost(
  private val web: WebView,
  env: JSONObject,
  private val scope: CoroutineScope,
  private val head: String,
  private val ask: suspend (method: String, args: JSONArray) -> Any?,
  private val onGone: () -> Unit,
  private val onLink: (android.net.Uri) -> Unit = {},
  private val onLoaded: () -> Unit = {},
) {
  private val envJson = env.toString()
  private val assets = web.context.assets

  init {
    @SuppressLint("SetJavaScriptEnabled")
    web.settings.javaScriptEnabled = true
    web.settings.blockNetworkLoads = true
    web.settings.allowFileAccess = false
    web.settings.allowContentAccess = false
    web.addJavascriptInterface(Bridge(), "__bridge")
    web.webViewClient = Client()
  }

  private inner class Client : WebViewClient() {
    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
      val path = WebFiles.asset(request.url.toString())
      val bytes = path?.let { runCatching { assets.open(it).use { f -> f.readBytes() } }.getOrNull() }
        ?: return WebResourceResponse("text/plain", "utf-8", 404, "Not Found", emptyMap(), ByteArrayInputStream(ByteArray(0)))
      // 口は、画面の JS が動く前に置く(head の一番上)
      val body = if (path.endsWith(".html")) bytes.decodeToString().replaceFirst("<head>", "<head><script>$BOOT</script>$head").toByteArray() else bytes
      return WebResourceResponse(WebFiles.mime(path), "utf-8", 200, "OK", mapOf("Cache-Control" to "no-cache"), ByteArrayInputStream(body))
    }

    /** 画面の中の移動は同梱のページだけ。 */
    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
      if (WebFiles.asset(request.url.toString()) != null) return false
      onLink(request.url)
      return true
    }

    override fun onPageFinished(view: WebView, url: String) = onLoaded()

    /** 描画のプロセスが落ちた(メモリ不足など)。真を返さないと、アプリごと落ちる。 */
    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
      Shell.debug("WebView の描画が落ちた")
      onGone()
      return true
    }
  }

  private inner class Bridge {
    // WebView のスレッドから来る
    @JavascriptInterface
    fun env(): String = envJson

    @JavascriptInterface
    fun call(id: Int, method: String, args: String) {
      scope.launch {
        val code = try {
          "__reply($id, ${CoreHost.json(CoreHost.json(ask(method, JSONArray(args))))}, null)"
        } catch (e: Exception) {
          "__reply($id, null, ${JSONObject.quote(e.message ?: "?")})"
        }
        web.evaluateJavascript(code, null)
      }
    }
  }

  private companion object {
    /** 画面に置く口(apps/shared/shell/native.js が使う __native と __yomirin)。エラーは文言だけを殻の記録へ。 */
    val BOOT = """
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
        const report = (m) => void __native.call('log', String(m).slice(0, 300)).catch(() => {});
        addEventListener('error', (e) => report(e.message + ' @ ' + (e.filename || '').split('/').pop() + ':' + e.lineno));
        addEventListener('unhandledrejection', (e) => report('unhandled: ' + (e.reason?.message ?? e.reason)));
      })();
    """.trimIndent()
  }
}
