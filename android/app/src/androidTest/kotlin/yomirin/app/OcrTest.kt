package yomirin.app

import android.net.TrafficStats
import android.os.ParcelFileDescriptor
import android.os.Process
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import yomirin.shell.PageReader

/** 端末の中で字を読む部品を、端末で動かす(#79)。読むのは自作の文だけ。 */
@RunWith(AndroidJUnit4::class)
class OcrTest {
  private val inst = InstrumentationRegistry.getInstrumentation()
  private val app = inst.targetContext

  private fun sh(c: String) = ParcelFileDescriptor.AutoCloseInputStream(inst.uiAutomation.executeShellCommand(c)).use { it.readBytes().decodeToString() }

  private fun sent() = TrafficStats.getUidTxBytes(Process.myUid())

  @Test fun 通信を切っても読め_どこにも送らない() {
    sh("cmd connectivity airplane-mode enable")
    try {
      Thread.sleep(2_000)
      val before = sent()
      val pages = DrawnPage(app, app.assets.open("ocr-text.txt").use { it.readBytes().decodeToString() }, sizeDp = 18, ruby = true)
      OcrBench.model(app, file = null, threads = 2).use { m ->
        repeat(2) {
          val made = pages.next()
          val page = PageReader(m).vertical(made.frame)!!
          val want = OcrBench.norm(made.text)
          val wrong = OcrBench.distance(OcrBench.norm(page.lines.joinToString("") { it.text }), want)
          Log.i("FLOW", "読んだ: ${want.length} 字で誤り $wrong、確かさ ${page.sure}")
          assertTrue("${want.length} 字で誤り $wrong", wrong <= want.length / 50)
        }
      }
      Thread.sleep(3_000)
      assertEquals("読んだあとに、どこかへ送った", before, sent())
    } finally {
      sh("cmd connectivity airplane-mode disable")
    }
  }
}
