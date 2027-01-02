// 計測中に、読書アプリの画面に触れたことだけを知る(#78)。画面の隅に 1px の何も描かない窓を置き、「窓の外に触れた」の知らせを
// 受ける。Android はほかのアプリへの触れた場所を渡さない(どれも 0,0 で来る)ので、分かるのは「触れた」ことと時刻だけ。
// 触れたものはそのまま読書アプリへ届く。置くのは、計測中の読書アプリが前にある間だけ。

package yomirin.app

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.PixelFormat
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager

/** メインスレッドから呼ぶ。 */
class TouchWatch(private val context: Context, private val onTouch: () -> Unit) {
  private val windows = context.getSystemService(WindowManager::class.java)
  private var view: View? = null
  internal val isOn: Boolean get() = view != null

  fun show(on: Boolean) {
    if (on == (view != null)) return
    val old = view
    if (old != null) {
      view = null
      runCatching { windows.removeView(old) }
      return
    }
    val v = Watcher(context)
    val params = WindowManager.LayoutParams(
      1, 1,
      WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
      WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
        WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
        WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
      PixelFormat.TRANSLUCENT,
    ).apply { gravity = Gravity.TOP or Gravity.START }
    // 許可が無い・途中で切れたなら置けない。そのときは操作が分からないままにする(読んだ時間に数えない)
    if (runCatching { windows.addView(v, params) }.isSuccess) view = v
  }

  private inner class Watcher(context: Context) : View(context) {
    @SuppressLint("ClickableViewAccessibility") // 押すものではない
    override fun onTouchEvent(event: MotionEvent): Boolean {
      if (event.actionMasked == MotionEvent.ACTION_OUTSIDE) onTouch()
      return false
    }
  }
}
