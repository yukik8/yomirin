// ダッシュボードと「はじめに」(#78)。拡張の画面のファイルを、そのまま WebView で開く(Mac の PageWindow にあたる)。
// 読むのはアプリに同梱したファイルだけで、ネットへは出ない。chrome.runtime.sendMessage の代わりに口(ui.send)で核へ頼む。

package yomirin.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.ViewGroup
import android.view.WindowInsets
import android.webkit.WebChromeClient
import android.webkit.WebView
import android.widget.FrameLayout
import android.widget.Toast
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.json.JSONArray
import yomirin.shell.WebFiles

class PageActivity : Activity() {
  private val ui = CoroutineScope(SupervisorJob() + Dispatchers.Main)
  internal lateinit var web: WebView // テストからも見る
    private set
  private var saving: String? = null // 書き出す中身(置き場を選んでもらう間だけ)

  override fun onCreate(saved: Bundle?) {
    super.onCreate(saved)
    val page = intent.getStringExtra(PAGE).takeIf { it in PAGES } ?: DASHBOARD
    web = WebView(this).apply {
      setBackgroundColor(getColor(R.color.bg))
      webChromeClient = WebChromeClient() // confirm() を出す
    }
    WebHost(web, shell.env, ui, head = "$PHONE<script>$EXTRAS</script>", ask = ::ask, onGone = ::finish, onLink = ::openOutside)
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

    /** 窓を閉じる・書き出しを、殻に頼む形に替える。 */
    private val EXTRAS = """
      (() => {
        globalThis.close = () => __native.call('ui.close');
        const click = HTMLAnchorElement.prototype.click;
        HTMLAnchorElement.prototype.click = function () {
          if (!this.download || !this.href.startsWith('blob:')) return click.call(this);
          const name = this.download;
          fetch(this.href).then((r) => r.text()).then((text) => __native.call('ui.save', name, text));
        };
      })();
    """.trimIndent()
  }
}
