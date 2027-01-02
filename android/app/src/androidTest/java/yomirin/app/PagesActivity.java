package yomirin.app;

import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.os.Bundle;
import android.view.MotionEvent;
import android.view.View;

/**
 * 読書アプリの代わりの画面: 縦の列が並ぶ、作りもののページ。触れるとめくれる。字は線の集まりで、文ではない。
 * 共有の画面で選べるように、ランチャーに出す(マニフェスト)。Java で書く理由は UnderActivity と同じ。
 */
public class PagesActivity extends Activity {
  static int page = 0;

  @Override protected void onCreate(Bundle saved) {
    super.onCreate(saved);
    // ほかのアプリの窓を隠す画面(支払い・パスワードの画面などにある)のつもり
    if (getIntent().getBooleanExtra("hide", false)) getWindow().setHideOverlayWindows(true);
    // 画面を撮らせないアプリのつもり
    if (getIntent().getBooleanExtra("secure", false)) getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
    setContentView(new Pages(this));
  }

  private static class Pages extends View {
    private final Paint ink = new Paint();

    Pages(Context c) {
      super(c);
      ink.setColor(0xff202020);
    }

    @Override public boolean onTouchEvent(MotionEvent e) {
      if (e.getActionMasked() == MotionEvent.ACTION_DOWN) {
        page++;
        invalidate();
      }
      return true;
    }

    @Override protected void onDraw(Canvas c) {
      c.drawColor(0xfffdfaf3);
      float k = getResources().getDisplayMetrics().density, size = 18 * k, pitch = 30 * k;
      java.util.Random r = new java.util.Random(page * 7919L + 1);
      for (float x = getWidth() - 40 * k; x > 30 * k; x -= pitch) {
        for (float y = 120 * k; y < getHeight() - 100 * k; y += size) {
          for (int i = 0; i < 5; i++) {
            float a = r.nextFloat() * size * 0.8f, t = 2 * k;
            if (i % 2 == 0) c.drawRect(x, y + a, x + size * 0.9f, y + a + t, ink); else c.drawRect(x + a, y, x + a + t, y + size * 0.9f, ink);
          }
        }
      }
    }
  }
}
