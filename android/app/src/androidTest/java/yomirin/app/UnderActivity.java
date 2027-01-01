package yomirin.app;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import android.view.MotionEvent;
import android.view.View;

/** 触れられたら、その場所を logcat に書くだけの画面。テストの APK の別プロセスで動くので、Kotlin の標準の部品が無い(Java で書く)。 */
public class UnderActivity extends Activity {
  @Override protected void onCreate(Bundle saved) {
    super.onCreate(saved);
    View v = new View(this);
    v.setBackgroundColor(0xfffdfaf3);
    setContentView(v);
  }

  @Override public boolean dispatchTouchEvent(MotionEvent e) {
    if (e.getActionMasked() == MotionEvent.ACTION_DOWN) Log.i("UNDER", "down " + (int) e.getRawX() + "," + (int) e.getRawY());
    return super.dispatchTouchEvent(e);
  }
}
