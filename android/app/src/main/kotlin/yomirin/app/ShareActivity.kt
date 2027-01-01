// 端末の「画面の共有」の画面を開き、許しを見張りのサービスへ渡すだけの、何も描かない画面(#79)。許しは計測ごとに1回もらう。
// **まだ、どのボタンからも開かない。** 撮った画面が始めた本のものかを確かめられるようになったら(文字認識が決まったら)、
// 「はい」と「読む」のあとに開く。

package yomirin.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Bundle

class ShareActivity : Activity() {
  override fun onCreate(saved: Bundle?) {
    super.onCreate(saved)
    if (saved == null) startActivityForResult(getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent(), ASK)
  }

  @Deprecated("素の Activity の受け方")
  override fun onActivityResult(request: Int, result: Int, data: Intent?) {
    if (request == ASK && result == RESULT_OK && data != null) WatchService.share(this, data)
    finish()
  }

  companion object {
    private const val ASK = 1

    fun intent(c: Context) = Intent(c, ShareActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
  }
}
