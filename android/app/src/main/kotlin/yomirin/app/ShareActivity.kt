// 端末の「画面の共有」の画面を開き、許しを見張りのサービスへ渡す(#79)。許しは計測ごとに1回もらう。
// 許しをもらうまでは透き通った画面で、下の本を隠さない。もらったあと1秒ほど、不透明にして本を覆う。その間に、共有が
// 「1つのアプリ」か「画面全体」かを端末に聞くため(ShareProbe)。
// 分かったら閉じる。その間に本人がホームなどへ行ったら、引き戻さずに、共有を手放して閉じる。
// 1つのアプリの共有なら、下にその本が出ている。見分けきれない Android 14 では、たずねずに閉じる。
// **まだ、どのボタンからも開かない。** 撮った画面が始めた本のものかを確かめられるようになったら(文字認識が決まったら)、
// 「はい」と「読む」のあとに開く。

package yomirin.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.drawable.ColorDrawable
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import android.view.Gravity
import android.widget.TextView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import yomirin.shell.ShareProbe

class ShareActivity : Activity() {
  private val ui = CoroutineScope(SupervisorJob() + Dispatchers.Main)
  private var inFront = false
  private var checking = false

  override fun onCreate(saved: Bundle?) {
    super.onCreate(saved)
    if (!shell.capture.shareable) return finish()
    if (saved == null) startActivityForResult(getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent(), ASK)
  }

  @Deprecated("素の Activity の受け方")
  override fun onActivityResult(request: Int, result: Int, data: Intent?) {
    if (request != ASK) return
    if (result != RESULT_OK || data == null) return finish()
    checking = true
    setTranslucent(false) // 透き通っていると、下の本は「見えている」ままで、共有のしかたを見分けられない
    window.setBackgroundDrawable(ColorDrawable(getColor(R.color.paper)))
    setContentView(TextView(this).apply {
      text = "共有のしかたを確かめています"
      gravity = Gravity.CENTER
      setTextColor(getColor(R.color.ink))
    })
    // 1つのアプリを選ぶと、そのアプリがこの画面より前に出てくる。覆えるまで、前に出し直す
    val front = ui.launch {
      while (true) {
        if (!inFront) startActivity(intent(this@ShareActivity))
        delay(FRONT_MS)
      }
    }
    ui.launch {
      withTimeoutOrNull(ShareProbe.LIMIT_MS + 2_000) { shell.checked.first() }
      checking = false
      front.cancel()
      finish()
    }
    WatchService.share(this, data)
  }

  /** 本人が、ホームや履歴などへ行った。共有に選んだアプリが前に出てきただけのときは、呼ばれない(エミュレータの API 35 で確かめた)。 */
  override fun onUserLeaveHint() {
    super.onUserLeaveHint()
    if (!checking || isFinishing) return
    checking = false
    ui.cancel()
    shell.capture.left()
    finish()
  }

  override fun onResume() {
    super.onResume()
    inFront = true
    shell.capture.covered(checking) // たずねている間は透き通っていて、覆っていない
  }

  override fun onPause() {
    inFront = false
    shell.capture.covered(false)
    super.onPause()
  }

  override fun onDestroy() {
    ui.cancel()
    super.onDestroy()
  }

  companion object {
    private const val ASK = 1
    private const val FRONT_MS = 250L

    fun intent(c: Context) = Intent(c, ShareActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
  }
}
