// 開発版だけの、「共有の試し」を始める画面(#79)。することは ShareTry。adb からも始められる。

package yomirin.app

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.view.WindowInsets
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class ShareTryActivity : Activity() {
  private val ui = CoroutineScope(SupervisorJob() + Dispatchers.Main)

  override fun onCreate(saved: Bundle?) {
    super.onCreate(saved)
    val out = TextView(this).apply { setTextIsSelectable(true) }
    val column = LinearLayout(this).apply {
      orientation = LinearLayout.VERTICAL
      setPadding(40, 40, 40, 40)
      addView(TextView(context).apply { text = "共有の試し(開発版だけ)。読書アプリを「1つのアプリ」で共有し、撮れた枚数・真っ黒か・列の数・めくりの数だけを出します。絵も字も残しません。計測を1回始めます。ふつうの計測と同じに記録に残り、「使われ方」を送る設定なら要約も送ります。" })
      addView(Button(context).apply { text = "始める"; setOnClickListener { ShareTry.start(this@ShareTryActivity) } })
      addView(Button(context).apply { text = "終える"; setOnClickListener { ui.launch { shell.end() } } })
      addView(out)
    }
    setContentView(ScrollView(this).apply {
      addView(column)
      setOnApplyWindowInsetsListener { v, insets ->
        insets.getInsets(WindowInsets.Type.systemBars()).let { v.setPadding(it.left, it.top, it.right, it.bottom) }
        WindowInsets.CONSUMED
      }
    })
    ui.launch { ShareTry.log.collect { out.text = it } }
    if (saved == null) asked(intent)
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    asked(intent)
  }

  /** adb からの頼み(--ez run true)。 */
  private fun asked(i: Intent) {
    if (i.getBooleanExtra("run", false)) ShareTry.start(this)
  }

  override fun onDestroy() {
    ui.cancel()
    super.onDestroy()
  }
}
