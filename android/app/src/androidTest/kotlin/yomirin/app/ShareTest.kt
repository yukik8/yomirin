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
import yomirin.shell.ShareProbe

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
    shell.capture.probesForTest = true
    shell.capture.onRowForTest = null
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
    assertEquals("前面サービスが「画面の共有」の種類でない", 0x20, serviceTypes() and 0x20)
    if (whole) openPages()
    waitFor("読書アプリに戻った") { shell.state.value.front == pages.name }
    assertEquals("計測の前に撮った", 0, pages())
  }

  private fun read() {
    runBlocking { shell.run { assertEquals(SessionDriver.Start.STARTED, it.read()) } }
    waitFor("最初のページが落ち着く", 16_000) { pages() == 1 }
    if (shell.capture.probesForTest) assertEquals(ShareProbe.Kind.APP, shell.capture.probed!!.answer)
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
    waitFor("めくりが記録に入る") { recorded() == 2 }
    val s = session()!!
    assertEquals("めくりで補助を数えた", 0, s.getInt("effects_shown") + s.getInt("hints_shown"))
    runBlocking { shell.end() }
    SystemClock.sleep(1_000)
    assertEquals(2, recorded())
  }

  /** いまの(終えたなら、最後の)計測に残っためくり。 */
  private fun recorded(): Int {
    val rows = runBlocking { shell.pageAsks("sql", JSONArray().put("SELECT v FROM events ORDER BY k").put(JSONArray()).put("all")) } as JSONArray
    val all = (0 until rows.length()).map { JSONObject(rows.getJSONObject(it).getString("v")) }
    val last = all.last { it.getString("type") == "session_start" }.getString("session_id")
    return all.count { it.getString("type") == "page_turn" && it.getString("session_id") == last }
  }

  /** 本人が、端末のクイック設定の「画面のキャスト」で共有を止める。 */
  private fun stopByUser() {
    sh("cmd statusbar expand-settings")
    SystemClock.sleep(1_500)
    val tile = By.text(Pattern.compile("(Screen )?[Cc]ast"))
    for (n in 0 until 3) {
      if (ui.hasObject(tile)) break
      ui.swipe(ui.displayWidth * 9 / 10, ui.displayHeight * 2 / 5, ui.displayWidth / 10, ui.displayHeight * 2 / 5, 15)
      SystemClock.sleep(1_000)
    }
    val t = ui.findObject(tile)
    assertNotNull("クイック設定に「キャスト」が無い", t)
    t.click()
    ui.wait(Until.findObject(By.text(Pattern.compile("Stop.*"))), 2_000)?.click()
    SystemClock.sleep(500)
    sh("cmd statusbar collapse")
  }

  private fun escapes() = session()!!.getInt("escapes")

  @Test fun 本人が共有を止めたら_計測は続き_もう撮らない() {
    share(whole = false)
    read()
    turn()
    stopByUser()
    waitFor("共有が切れた") { !shell.sharing.value }
    waitFor("読書アプリが前") { shell.state.value.front == pages.name }
    val (received, seen) = shell.capture.received to pages()
    repeat(3) {
      ui.click(ui.displayWidth / 2, ui.displayHeight / 2)
      SystemClock.sleep(900)
    }
    assertEquals("切れたあとに撮った", received to seen, shell.capture.received to pages())
    assertNull(shell.capture.seen)
    assertEquals("active", session()!!.getString("state"))
    assertEquals(0, escapes())
    waitFor("読んだ時間は入る", 25_000) { session()!!.getInt("read_ms") >= 20_000 }
    notSharingType()
  }

  private fun notSharingType() = waitFor("前面サービスが「画面の共有」の種類でなくなる", 3_000) { serviceTypes() and 0x20 == 0 }

  /** 前面サービスの種類(0x20 が「画面の共有」)。 */
  private fun serviceTypes(): Int = Regex("foregroundId=\\d+ types=0x([0-9a-fA-F]+)|types=([0-9a-fA-F]{8})").find(sh("dumpsys activity services ${app.packageName}"))
    ?.let { (it.groupValues[1] + it.groupValues[2]).toInt(16) } ?: error("前面サービスが無い")

  @Test fun 離れている間と_画面が消えている間は撮らず_戻っても同じページは数えない() {
    shell.capture.probesForTest = false // 本当は全体の共有では撮らない。離れた先の画面も撮れる形で、撮らないことを確かめる
    share(whole = true)
    read()
    turn()
    val seen = pages()
    ui.pressHome()
    waitFor("離れた") { session()!!.getString("state") == "escaped" }
    SystemClock.sleep(600)
    val received = shell.capture.received
    sh("am start -a android.settings.SETTINGS")
    SystemClock.sleep(2_500)
    assertEquals("離れているのに撮った", received, shell.capture.received)
    assertNull("離れているのに絵を持っている", shell.capture.seen)
    openPages()
    waitFor("戻った") { session()!!.getString("state") == "active" }
    waitFor("また撮る") { shell.capture.seen != null }
    SystemClock.sleep(3_000)
    assertEquals(seen, pages())
    Log.i("FLOW", "鍵の画面を使わない設定: ${sh("locksettings get-disabled").trim()}")
    sh("input keyevent SLEEP")
    waitFor("画面が消えて分からなくなる") { shell.state.value.front == null }
    SystemClock.sleep(600)
    assertNull(shell.capture.seen)
    sh("input keyevent WAKEUP")
    sh("wm dismiss-keyguard")
    waitFor("また前だと分かる") { shell.state.value.front == pages.name }
    SystemClock.sleep(1_500)
    Log.i("FLOW", "画面を消して点けたあとの共有: ${shell.sharing.value}")
    assertEquals(1, escapes())
    if (shell.sharing.value) { // Android 15 QPR1 からは、ロックで切れる
      // 重いと、点けてから最初の絵が来るまで何秒もかかる。そこから 2 秒は、大きな変化を描き直しとみなして数えない(PageTracker)
      waitFor("点けたあとも撮る", 15_000) { shell.capture.seen != null }
      SystemClock.sleep(2_200)
      assertEquals(seen, pages())
      turn()
    }
    runBlocking { shell.end() }
    waitFor("終わったら共有も手放す") { !shell.sharing.value }
    notSharingType()
  }

  @Test fun 画面全体の共有なら_撮るのをやめ_計測は続く() {
    share(whole = true)
    runBlocking { shell.run { assertEquals(SessionDriver.Start.STARTED, it.read()) } }
    waitFor("全体だと分かって手放す", 15_000) { !shell.sharing.value }
    assertEquals(ShareProbe.Kind.WHOLE, shell.capture.probed!!.answer)
    SystemClock.sleep(700)
    sh("screencap -p /sdcard/toast.png")
    assertEquals(0, pages())
    assertNull(shell.capture.seen)
    assertEquals("active", session()!!.getString("state"))
    assertEquals(0, escapes())
    notSharingType()
    waitFor("印を消した", 2_000) { main { shell.seesTouch } && shell.mark.shown?.color == null }
    ui.click(ui.displayWidth / 2, ui.displayHeight / 2) // 触れたことは、そのあとも分かる
    SystemClock.sleep(600)
    assertTrue(runBlocking { shell.secondsSinceTouch() }!! < 2)
  }

  @Test fun 絵を縮めるのが遅くても_離れたと分かったあとの絵は受け取らない() {
    shell.capture.probesForTest = false // ほかのアプリの画面が届く形で確かめる
    share(whole = true)
    read()
    val rows = java.util.concurrent.atomic.AtomicInteger()
    shell.capture.onRowForTest = {
      rows.incrementAndGet()
      SystemClock.sleep(10) // 1枚に 4 秒あまり
    }
    ui.click(ui.displayWidth / 2, ui.displayHeight / 2)
    waitFor("縮めている途中") { rows.get() > 20 }
    val before = synchronized(found) { found.size }
    sh("am start -a android.settings.SETTINGS")
    waitFor("離れた") { session()!!.getString("state") == "escaped" }
    val (received, row) = shell.capture.received to rows.get()
    assertTrue("離れたと分かる前に縮め終わった(この場合を試せていない)", row < 450)
    assertNull("離れたのに絵を持っている", shell.capture.seen)
    SystemClock.sleep(5_000)
    assertEquals("離れたあとの絵を受け取った", received, shell.capture.received)
    assertTrue("離れたあとも縮め続けた", rows.get() <= row + 1)
    assertNull(shell.capture.seen)
    assertEquals("ほかのアプリの画面から、めくりやページを見つけた", before, synchronized(found) { found.size })
  }

  @Test fun 共有を断っても_計測は始められ_何も撮らない() {
    app.startActivity(ShareActivity.intent(app))
    ui.wait(Until.findObject(By.text("Cancel")), 12_000).click()
    waitFor("読書アプリに戻った") { shell.state.value.front == pages.name }
    runBlocking { shell.run { assertEquals(SessionDriver.Start.STARTED, it.read()) } }
    SystemClock.sleep(2_000)
    assertTrue(!shell.sharing.value && shell.capture.seen == null && pages() == 0)
    assertEquals("active", session()!!.getString("state"))
  }

  @Test fun 許しをもらっても計測を始めなければ_手放す() {
    share(whole = false)
    waitFor("手放した", 20_000) { !shell.sharing.value }
    notSharingType()
  }

  @Test fun 画面全体の共有には_自分の絵が写る() {
    shell.capture.probesForTest = false // 本当は撮らない
    share(whole = true)
    read()
    turn()
    assertTrue(paintChange() > 0.5)
  }
}
