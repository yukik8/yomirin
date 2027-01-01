// 計測中に、読書アプリの画面に触れたことだけを知る(#78)。画面の隅に 1px の窓を置き、「窓の外に触れた」の知らせを受ける。
// 窓には何も描かない。ただし画面の共有が始まった直後だけ、共有のしかたを見分けるために、地の色に近い色を塗る(ShareProbe・#79)。
//Android はほかのアプリへの触れた場所を渡さない(どれも 0,0 で来る)ので、分かるのは「触れた」ことと時刻だけ。
// 触れたものはそのまま読書アプリへ届く。置くのは、計測中の読書アプリが前にある間だけ。

package yomirin.app

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager

/** メインスレッドから呼ぶ。 */
class TouchWatch(private val context: Context, private val onTouch: () -> Unit) {
  private val windows = context.getSystemService(WindowManager::class.java)
  private var view: View? = null

  /** 確かに画面に出た、窓の場所と色(null は塗っていない)。窓が無い・まだ出ていないなら null。どのスレッドから見てもよい。 */
  class Shown(val x: Int, val y: Int, val color: Int?)

  @Volatile var shown: Shown? = null
    private set

  /** 窓に [color](0xRRGGBB)を塗る。null なら何も描かない窓に戻す。 */
  fun paint(color: Int?) {
    val v = view ?: return
    shown = null
    v.setBackgroundColor(color?.let { it or (0xff shl 24) } ?: Color.TRANSPARENT)
    v.invalidate()
    v.viewTreeObserver.registerFrameCommitCallback {
      v.post { // 描いたものが画面へ渡ったあと
        if (view === v) shown = IntArray(2).also(v::getLocationOnScreen).let { Shown(it[0], it[1], color) }
      }
    }
  }

  internal val isOn: Boolean get() = view != null

  fun show(on: Boolean) {
    if (on == (view != null)) return
    val old = view
    if (old != null) {
      view = null
      shown = null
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
    if (runCatching { windows.addView(v, params) }.isSuccess) {
      view = v
      v.post { if (view === v) paint(null) }
    }
  }

  private inner class Watcher(context: Context) : View(context) {
    @SuppressLint("ClickableViewAccessibility") // 押すものではない
    override fun onTouchEvent(event: MotionEvent): Boolean {
      if (event.actionMasked == MotionEvent.ACTION_OUTSIDE) onTouch()
      return false
    }
  }
}
