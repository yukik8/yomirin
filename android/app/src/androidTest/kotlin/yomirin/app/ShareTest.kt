package yomirin.app

import android.content.ComponentName
import android.content.Intent
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import java.util.regex.Pattern
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import yomirin.shell.BodyInsets
import yomirin.shell.GrayFrame
import yomirin.shell.PageFrames
import yomirin.shell.PageTracker
import yomirin.shell.SessionDriver

/**
 * 画面の共有で撮る所を、端末の本物の共有の画面から通す。読書アプリの代わりは、テストの APK の、触れるとめくれる画面(PagesActivity)。
 * 共有の画面の言葉は英語の端末(Pixel の API 35 のエミュレータ)に合わせてある。
 */
@RunWith(AndroidJUnit4::class)
class ShareTest {
  private val inst = InstrumentationRegistry.getInstrumentation()
  private val app = inst.targetContext
  private val ui = UiDevice.getInstance(inst)
  private val shell get() = app.shell
  private val pages get() = shell.apps.bySite("pages")!!
  private val found = java.util.Collections.synchronizedList(ArrayList<PageTracker.Event>())
  private val body = BodyInsets(60.0, 60.0)

  private fun sh(c: String) = ParcelFileDescriptor.AutoCloseInputStream(inst.uiAutomation.executeShellCommand(c)).use { it.readBytes().decodeToString() }

  private fun waitFor(what: String, ms: Long = 8_000, ok: () -> Boolean) {
    val t = SystemClock.elapsedRealtime()
    while (!ok()) {
      assertTrue("待っても来ない: $what", SystemClock.elapsedRealtime() - t < ms)
      SystemClock.sleep(50)
    }
    Log.i("FLOW", "$what: ${SystemClock.elapsedRealtime() - t} ms")
  }

  private fun page(type: String, vararg extra: Pair<String, Any>) = runBlocking {
    shell.pageAsks("ui.send", JSONArray().put(JSONObject().put("type", type).apply { extra.forEach { (k, v) -> put(k, v) } })) as JSONObject
  }

  private fun session() = page("get_status").optJSONObject("session")

  private fun <T> main(body: () -> T): T {
    var out: Result<T>? = null
    inst.runOnMainSync { out = runCatching(body) }
    return out!!.getOrThrow()
  }

  private fun openPages() = inst.context.startActivity(
    Intent().setComponent(ComponentName(inst.context.packageName, PagesActivity::class.java.name)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
  )

  private fun turns() = synchronized(found) { found.count { it == PageTracker.Event.Turn } }
  private fun pages() = synchronized(found) { found.count { it is PageTracker.Event.Page } }

  @Before fun setUp() {
    page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false)
    runBlocking { shell.choose(pages, "めくりの試しの本") }
    shell.onFoundForTest = { found += it }
    WatchService.set(app, true)
    openPages()
    waitFor("読書アプリが前だと分かる") { shell.state.value.run { watching && front == pages.name } }
  }

  @After fun tearDown() {
    runBlocking { if (session() != null) shell.end() }
    shell.onFoundForTest = null
    ui.pressHome()
  }

  /** 本人が共有の画面で許す。[whole] なら画面全体、でなければ、直前に使っていたアプリ(めくりの試し)だけ。 */
  private fun share(whole: Boolean) {
    app.startActivity(ShareActivity.intent(app))
    val kind = ui.wait(Until.findObject(By.text("A single app")), 12_000)
    assertNotNull("共有の画面が出ない", kind)
    if (whole) {
      kind.click()
      ui.wait(Until.findObject(By.text(Pattern.compile("Entire screen|Share entire screen"))), 3_000).click()
      SystemClock.sleep(500)
    }
    ui.wait(Until.findObject(By.text("Start")), 3_000).click()
    if (!whole) ui.wait(Until.findObject(By.res("com.android.systemui:id/task_thumbnail")), 5_000).click()
    waitFor("共有をもらった") { shell.sharing.value }
    if (whole) openPages()
    waitFor("読書アプリに戻った") { shell.state.value.front == pages.name }
    assertEquals("計測の前に撮った", 0, pages())
  }

  private fun read() {
    runBlocking { shell.run { assertEquals(SessionDriver.Start.STARTED, it.read()) } }
    waitFor("最初のページが落ち着く") { pages() == 1 }
    SystemClock.sleep(2_200) // 始めてすぐの大きな変化は、描き直しとみなして数えない(PageTracker)
    Log.i("FLOW", "撮った大きさ ${shell.capture.seen} 枠 ${shell.capture.seen?.let { PageFrames.textRect(it, body) }}")
  }

  private fun turn() {
    val before = turns()
    ui.click(ui.displayWidth / 2, ui.displayHeight / 2)
    waitFor("めくりに気づく", 4_000) { turns() == before + 1 }
  }

  /** 本の上の絵の代わりに、画面じゅうを黒く塗る。撮った絵がどれだけ変わるか(0〜1)。 */
  private fun paintChange(): Double {
    main { shell.overlay.send(JSONObject().put("type", "rs_text").put("rect", JSONObject().put("left", 60).put("top", 140).put("right", 350).put("bottom", 620))) }
    waitFor("重ねる窓が見える") { main { shell.overlay.isVisible } }
    SystemClock.sleep(2_500)
    val before: GrayFrame = shell.capture.seen!!
    main { shell.overlay.evaluate("document.documentElement.style.background = 'black'") }
    SystemClock.sleep(1_500)
    val shot = inst.uiAutomation.takeScreenshot()
    Log.i("FLOW", "本物の画面のまん中の色 ${Integer.toHexString(shot.getPixel(shot.width / 2, shot.height / 2))}・左上 ${Integer.toHexString(shot.getPixel(shot.width / 4, shot.height * 9 / 10))}")
    return PageFrames.change(before, shell.capture.seen!!, body).also { Log.i("FLOW", "塗って変わった割合 $it") }
  }

  @Test fun 一つのアプリだけの共有には_自分の絵が写らない() {
    share(whole = false)
    read()
    turn()
    assertEquals(0.0, paintChange(), 0.01)
    turn()
  }

  @Test fun 画面全体の共有には_自分の絵が写る() {
    share(whole = true)
    read()
    turn()
    assertTrue(paintChange() > 0.5)
  }
}
