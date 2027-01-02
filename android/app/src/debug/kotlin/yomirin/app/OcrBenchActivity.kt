// 開発版だけの、読み取りを端末で測る画面(#79)。測るのは OcrBench。adb からも始められる(docs/design.md の「字を読む部品」)。

package yomirin.app

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.Button
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class OcrBenchActivity : Activity() {
  private val ui = CoroutineScope(SupervisorJob() + Dispatchers.Main)

  override fun onCreate(saved: Bundle?) {
    super.onCreate(saved)
    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    val out = TextView(this).apply { setTextIsSelectable(true) }
    val image = ImageView(this).apply { adjustViewBounds = true }
    val column = LinearLayout(this).apply {
      orientation = LinearLayout.VERTICAL
      setPadding(40, 40, 40, 40)
      addView(TextView(context).apply { text = "読み取りの試し(開発版だけ)。自作の文を読んで、秒・メモリ・誤りを測ります。" })
      fun button(label: String, tap: () -> Unit) = addView(Button(context).apply { text = label; setOnClickListener { tap() } })
      button("5ページずつ測る") { OcrBench.start(context, OcrBench.Plan()) }
      button("10分続けて測る(30秒に1ページ)") { OcrBench.start(context, OcrBench.Plan(minutes = 10)) }
      button("やめる") { OcrBench.stop() }
      addView(out)
      addView(image)
      addView(TextView(context).apply { text = assets.open("NOTICE.txt").use { it.readBytes().decodeToString() } })
    }
    setContentView(ScrollView(this).apply {
      addView(column)
      setOnApplyWindowInsetsListener { v, insets ->
        insets.getInsets(WindowInsets.Type.systemBars()).let { v.setPadding(it.left, it.top, it.right, it.bottom) }
        WindowInsets.CONSUMED
      }
    })
    ui.launch { OcrBench.log.collect { out.text = it } }
    ui.launch { OcrBench.page.collect { image.setImageBitmap(it) } }
    if (saved == null) asked(intent)
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    asked(intent)
  }

  /** adb からの頼み(--ez run true)。 */
  private fun asked(i: Intent) {
    if (!i.getBooleanExtra("run", false)) return
    val p = OcrBench.Plan()
    OcrBench.start(
      this,
      OcrBench.Plan(
        i.getIntExtra("size", p.sizeDp), i.getBooleanExtra("ruby", p.ruby), i.getIntExtra("pages", p.pages), i.getIntExtra("minutes", p.minutes),
        i.getIntExtra("every", p.everyS), i.getIntExtra("threads", p.threads), i.getStringExtra("model"),
      ),
    )
  }

  override fun onResume() {
    super.onResume()
    OcrBench.inFront = true
  }

  override fun onPause() {
    OcrBench.inFront = false
    super.onPause()
  }

  override fun onDestroy() {
    ui.cancel()
    super.onDestroy()
  }
}
