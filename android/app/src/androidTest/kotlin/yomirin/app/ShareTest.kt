package yomirin.app

import android.accessibilityservice.AccessibilityService
import android.content.ComponentName
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleCallback
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import java.util.regex.Pattern
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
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

  /** [hide]: ほかのアプリの窓を隠す画面か。null なら、いま開いているものを前に出す。 */
  private fun openPages(hide: Boolean? = null, secure: Boolean = false) = inst.context.startActivity(
    Intent().setComponent(ComponentName(inst.context.packageName, PagesActivity::class.java.name)).putExtra("hide", hide == true).putExtra("secure", secure)
      .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or if (hide != null) Intent.FLAG_ACTIVITY_CLEAR_TASK else 0),
  )

  private fun turns() = synchronized(found) { found.count { it == PageTracker.Event.Turn } }
  private fun pages() = synchronized(found) { found.count { it is PageTracker.Event.Page } }

  @Before fun setUp() {
    page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false)
    runBlocking { shell.choose(pages, "めくりの試しの本") }
    shell.onFoundForTest = { found += it }
    shell.capture.shareable = true // Android 14 でも、許しの画面から先を通す
    WatchService.set(app, true)
    openPages(hide = false)
    waitFor("読書アプリが前だと分かる") { shell.state.value.run { watching && front == pages.name } }
  }

  @After fun tearDown() {
    runBlocking { if (session() != null) shell.end() }
    shell.onFoundForTest = null
    shell.capture.takesWholeForTest = false
    shell.capture.holdForTest = false
    shell.lateForTest = false
    shell.capture.shareable = Build.VERSION.SDK_INT >= 35
    sh("cmd statusbar collapse")
    shell.capture.onRowForTest = null
    ui.pressHome()
  }

  /** 共有する前までに受け取った枚数(同じプロセスのほかのテストの分)。 */
  private var before = 0
  private val answers = java.util.Collections.synchronizedList(ArrayList<ShareProbe.Kind>())

  /**
   * 本人が共有の画面で許す。[whole] なら画面全体、でなければ、直前に使っていたアプリ(めくりの試し)だけ。
   * [during]: 許したすぐあと、共有のしかたを確かめている間にすること。返すのは、分かった共有のしかた。
   */
  private fun share(whole: Boolean, during: () -> Unit = {}): ShareProbe.Kind {
    val listening = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Default).launch { shell.checked.collect { answers += it } }
    answers.clear()
    before = shell.capture.received
    app.startActivity(ShareActivity.intent(app))
    allow(whole)
    during()
    waitFor("共有のしかたが分かる") { answers.isNotEmpty() }
    listening.cancel()
    assertEquals("見分けている間に絵を受け取った", before, shell.capture.received)
    if (answers[0] == ShareProbe.Kind.APP || shell.capture.takesWholeForTest) {
      assertTrue(shell.sharing.value)
      assertEquals("前面サービスが「画面の共有」の種類でない", 0x20, serviceTypes() and 0x20)
    }
    shareScreenGone()
    // もう前にあるなら開かない。開き直すと、画面がいったん止まってから戻り、その間の「始める」は断られる
    if (whole && front() != pages.name) openPages()
    waitFor("読書アプリに戻った") { front() == pages.name }
    assertEquals("計測の前に撮った", before to 0, shell.capture.received to pages())
    return answers[0]
  }

  /** 端末の共有の画面で、本人の代わりに選ぶ。 */
  private fun allow(whole: Boolean) {
    val first = ui.wait(Until.findObject(By.text(Pattern.compile("A single app|Start now"))), 12_000)
    assertNotNull("共有の画面が出ない", first)
    if (first.text == "Start now") { // Android 14 の初めのころは、画面全体しか無い
      if (!whole) ui.findObject(By.text("Cancel")).click()
      assumeTrue("「1つのアプリ」を選べない端末", whole)
      first.click()
    } else {
      if (whole) {
        first.click()
        ui.wait(Until.findObject(By.text(Pattern.compile("Entire screen|Share entire screen"))), 3_000).click()
        SystemClock.sleep(500)
      }
      ui.wait(Until.findObject(By.text("Start")), 3_000).click()
    }
    if (!whole) ui.wait(Until.findObject(By.res("com.android.systemui:id/task_thumbnail")), 5_000).click()
  }

  /** 共有の画面が閉じきるまで待つ。閉じる途中で読書アプリを前に出すと、共有の画面がもう1度前に出て、「前にある」と「ない」が行き来する。 */
  private fun shareScreenGone() = waitFor("共有の画面が閉じる") {
    main { Stage.entries.filter { it != Stage.DESTROYED }.none { s -> ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(s).any { it is ShareActivity } } }
  }

  /** 前のアプリを、いま端末に聞き直した答え。見張りの 1 秒ごとの答えは、共有の画面が出る前のものかもしれない。 */
  private fun front(): String? = runBlocking { shell.poll(); shell.state.value.front }

  /** 「読む」と同じ順: 前のアプリを読み直してから始める(飛ばすと、始める前の知らせが遅れて届き、離脱に数える)。 */
  private fun start() = runBlocking {
    shell.poll()
    shell.run { assertEquals(SessionDriver.Start.STARTED, it.read()) }
  }

  private fun read() {
    start()
    waitFor("最初のページが落ち着く", 16_000) { pages() == 1 }
    SystemClock.sleep(2_200) // 始めてすぐの大きな変化は、描き直しとみなして数えない(PageTracker)
    Log.i("FLOW", "撮った大きさ ${shell.capture.seen} 枠 ${shell.capture.seen?.let { PageFrames.textRect(it, body) }}")
  }

  private fun turn() {
    val before = turns()
    ui.click(ui.displayWidth / 2, ui.displayHeight / 2)
    waitFor("めくりに気づく", 4_000) { turns() == before + 1 }
  }

  @Test fun 共有の試しは_撮れた枚数と列とめくりの数だけを出す() {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    val m = app.resources.displayMetrics
    app.startActivity(Intent(app, ShareTryActivity::class.java).putExtra("run", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    allow(whole = false)
    val said = { ShareTry.log.value }
    waitFor("共有のしかたが出る") { "共有のしかた: 1つのアプリ" in said() }
    waitFor("計測が始まる", 14_000) { "計測を始めた" in said() }
    waitFor("列の数が出る", 20_000) { Regex("真っ黒 0 枚・縦書き \\d+ 列・めくり 0").containsMatchIn(said()) }
    // PagesActivity の描き方と同じ数え方
    val drawn = generateSequence(ui.displayWidth - 40 * m.density) { it - 30 * m.density }.takeWhile { it > 30 * m.density }.count()
    assertTrue("$drawn 列のはず: ${said()}", "縦書き $drawn 列" in said())
    ui.click(ui.displayWidth / 2, ui.displayHeight / 2)
    waitFor("めくりの数が出る", 14_000) { "めくり 1" in said() }
    runBlocking { shell.end() }
    waitFor("終わりが出る") { said().endsWith("終わり\n") }
    assertNull(shell.capture.onLookForTry)
    for (line in said().lines()) assertTrue("書名が出た", "めくりの試しの本" !in line)
  }

  @Test fun 共有の試しは_計測を始められなければ_すぐ手放す() {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    runBlocking { shell.choose(pages, "") } // いま読む本を選んでいない
    val go = Intent(app, ShareTryActivity::class.java).putExtra("run", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    app.startActivity(go)
    waitFor("始まる") { "共有の画面で" in ShareTry.log.value }
    main { ShareTry.start(ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.RESUMED).plus(ActivityLifecycleMonitorRegistry.getInstance().getActivitiesInStage(Stage.PAUSED)).first()) }
    assertTrue("2回目は、途中だと言う", "まだ試している途中" in ShareTry.log.value)
    allow(whole = false)
    waitFor("始められない", 20_000) { "「いま読む本」を選んでいない" in ShareTry.log.value }
    waitFor("すぐ手放す", 3_000) { !shell.sharing.value }
    notSharingType()
  }

  @Test fun 共有の試しは_撮らせないアプリの絵を_真っ黒と数える() {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    openPages(hide = false, secure = true)
    waitFor("読書アプリに戻った") { front() == pages.name }
    app.startActivity(Intent(app, ShareTryActivity::class.java).putExtra("run", true).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    allow(whole = false)
    waitFor("計測が始まる", 25_000) { "計測を始めた" in ShareTry.log.value }
    SystemClock.sleep(12_000)
    runBlocking { shell.end() }
    waitFor("終わりが出る") { ShareTry.log.value.endsWith("終わり\n") }
    Log.i("FLOW", "撮らせないアプリ: ${ShareTry.log.value.replace("\n", " / ")}")
    assertTrue(ShareTry.log.value, Regex("絵 (\\d+) 枚.*真っ黒 \\1 枚・列").containsMatchIn(ShareTry.log.value))
  }

  @Test fun 正しいアプリだと決まる前に2回めくったら_2回とも記録に入る() {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    share(whole = false)
    start()
    shell.lateForTest = true // 前のアプリを読み直さないので、決まらない
    waitFor("絵が届く") { shell.capture.seen != null }
    SystemClock.sleep(3_000) // 始めてすぐの大きな変化は、描き直しとみなして数えない(PageTracker)
    repeat(2) {
      ui.click(ui.displayWidth / 2, ui.displayHeight / 2)
      SystemClock.sleep(2_500)
    }
    assertEquals("決まる前に渡した", 0, turns())
    shell.lateForTest = false
    waitFor("決まったら渡す") { turns() == 2 }
    waitFor("2回とも記録に入る", 4_000) { recorded() == 2 }
  }

  @Test fun 始めてすぐ離れて_1秒より短く戻っても_初めのページを知らせる() {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    share(whole = false)
    start()
    sh("input keyevent HOME")
    SystemClock.sleep(300)
    openPages()
    waitFor("読書アプリに戻った") { front() == pages.name }
    SystemClock.sleep(9_000)
    assertEquals("初めのページ", 1, pages())
    val ground = shell.capture.seen?.let { PageFrames.background(it) } ?: 0
    assertTrue("戻る動きの途中の、暗い絵のまま(地の明るさ $ground)", ground > 200)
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
    val real = shot.getPixel(shot.width / 4, shot.height * 9 / 10)
    assertTrue("本物の画面に、塗った絵が出ていない ${Integer.toHexString(real)}", android.graphics.Color.luminance(real) < 0.1)
    return PageFrames.change(before, shell.capture.seen!!, body).also { Log.i("FLOW", "塗って変わった割合 $it") }
  }

  @Test fun 一つのアプリだけの共有には_自分の絵が写らない() {
    assertEquals(ShareProbe.Kind.APP, share(whole = false))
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

  @Test fun 一つのアプリだけの共有でも_離れて戻れば_また撮る() {
    share(whole = false)
    read()
    turn()
    val seen = pages()
    ui.pressHome()
    waitFor("離れた") { session()!!.getString("state") == "escaped" }
    SystemClock.sleep(1_500)
    assertNull("離れているのに絵を持っている", shell.capture.seen)
    openPages()
    waitFor("戻った") { session()!!.getString("state") == "active" }
    waitFor("また撮る") { shell.capture.seen != null }
    SystemClock.sleep(3_000)
    assertEquals(seen, pages())
    turn()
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

  @Test fun 離れている間は撮らず_戻っても同じページは数えない() {
    shell.capture.takesWholeForTest = true // 本当は全体の共有では撮らない。離れた先の画面も撮れる形で、撮らないことを確かめる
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
  }

  /** 1つのアプリの共有で見る。全体の共有(本当は撮らない)では、点ききる前に「見えない」と知らせたまま、直さない端末がある(API 35)。 */
  @Test fun 画面が消えている間は撮らず_点けても同じページは数えない() {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    share(whole = false)
    read()
    turn()
    val seen = pages()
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
    assertEquals(0, escapes())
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

  private fun refused(during: () -> Unit = {}) {
    // Android 14 は、よみりんの画面が録られているかを答えられない。「1つのアプリ」と言えないので、分からないとして断る
    assertEquals(if (Build.VERSION.SDK_INT >= 35) ShareProbe.Kind.WHOLE else ShareProbe.Kind.UNKNOWN, share(whole = true, during))
    assertTrue("手放していない", !shell.sharing.value)
    start()
    SystemClock.sleep(1_500)
    sh("cmd statusbar collapse")
    SystemClock.sleep(1_500)
    ui.click(ui.displayWidth / 2, ui.displayHeight / 2)
    SystemClock.sleep(1_500)
    assertEquals("画面全体の共有で撮った", before to 0, shell.capture.received to pages())
    assertNull(shell.capture.seen)
  }

  @Test fun 通知の幕を開いたままでも_画面全体の共有は撮らない() = refused { sh("cmd statusbar expand-notifications") }

  @Test fun クイック設定を開いたままでも_画面全体の共有は撮らない() = refused { sh("cmd statusbar expand-settings") }

  @Test fun ほかの窓を隠す画面でも_画面全体の共有は撮らない() {
    openPages(hide = true)
    SystemClock.sleep(1_500)
    refused()
  }

  @Test fun 幕を開いていても_ほかの窓を隠す画面でも_一つのアプリの共有は撮れる() {
    openPages(hide = true)
    SystemClock.sleep(1_500)
    assertEquals(ShareProbe.Kind.APP, share(whole = false) { sh("cmd statusbar expand-notifications") })
    sh("cmd statusbar collapse")
    read()
    turn()
  }

  @Test fun 画面全体の共有なら_撮るのをやめ_計測は続く() {
    refused()
    assertEquals("active", session()!!.getString("state"))
    assertEquals(0, escapes())
    notSharingType()
  }

  @Test fun 絵を縮めるのが遅くても_離れたと分かったあとの絵は受け取らない() {
    shell.capture.takesWholeForTest = true // ほかのアプリの画面が届く形で確かめる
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
    shareScreenGone()
    waitFor("読書アプリに戻った") { front() == pages.name }
    start()
    SystemClock.sleep(2_000)
    assertTrue(!shell.sharing.value && shell.capture.seen == null && pages() == 0)
    assertEquals("active", session()!!.getString("state"))
  }

  @Test fun たずねない端末では_共有の画面を出さず_時間と離脱だけで計測する() {
    shell.capture.shareable = false // Android 14 はこの形(ScreenCapture の初めの値)
    app.startActivity(ShareActivity.intent(app))
    assertNull("共有をたずねた", ui.wait(Until.findObject(By.text(Pattern.compile("A single app|Start now|Cancel"))), 4_000))
    shareScreenGone()
    waitFor("読書アプリに戻った") { front() == pages.name }
    start()
    SystemClock.sleep(2_000)
    assertTrue(!shell.sharing.value && shell.capture.seen == null && pages() == 0)
    assertEquals("active", session()!!.getString("state"))
    ui.pressHome()
    waitFor("離れた") { session()!!.getString("state") == "escaped" }
  }

  @Test fun Android14では_はじめからたずねない() {
    assertEquals(Build.VERSION.SDK_INT >= 35, ScreenCapture(app, onEvents = { _, _ -> }, onSharing = {}, onChecked = {}).shareable)
  }

  /** Android 14 は、写し始める瞬間に画面が消えていると、全体の共有でも「相手が見えない」と言ったままになる。 */
  @Test fun 写し始めに画面が消えていても_Android14では撮らない() {
    assumeTrue("Android 14 だけの道", Build.VERSION.SDK_INT < 35)
    refused {
      sh("input keyevent SLEEP")
      SystemClock.sleep(1_500)
      sh("input keyevent WAKEUP")
      sh("wm dismiss-keyguard")
    }
  }

  /** 共有の画面を開いて、「1つのアプリ」で選ぶ([pick] が無ければ、直前に使っていたアプリ)。 */
  private fun ask(pick: () -> Unit = { ui.findObject(By.res("com.android.systemui:id/task_thumbnail")).click() }) {
    app.startActivity(ShareActivity.intent(app))
    assertNotNull("共有の画面が出ない", ui.wait(Until.findObject(By.text("A single app")), 12_000))
    ui.wait(Until.findObject(By.text("Start")), 3_000).click()
    assertNotNull(ui.wait(Until.findObject(By.res("com.android.systemui:id/task_thumbnail")), 5_000))
    pick()
  }

  /** 読書アプリでないアプリを、共有に選ぶ。 */
  private fun wrongApp(open: () -> Unit = {}, pick: (() -> Unit)? = null) {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    open()
    SystemClock.sleep(1_500)
    val told = java.util.Collections.synchronizedList(ArrayList<ShareProbe.Kind>())
    val listening = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Default).launch { shell.checked.collect { told += it } }
    if (pick == null) ask() else ask(pick)
    waitFor("共有のしかたが分かる") { told.isNotEmpty() }
    shareScreenGone()
    openPages()
    waitFor("読書アプリに戻った") { front() == pages.name }
    start()
    waitFor("違うアプリだと気づいて手放す", 10_000) { !shell.sharing.value }
    SystemClock.sleep(300)
    listening.cancel()
    Log.i("FLOW", "知らせ $told")
    assertEquals(ShareProbe.Kind.OTHER, told.last())
    assertEquals("読書アプリでない画面を撮った", 0, pages())
    assertEquals("active", session()!!.getString("state"))
    assertEquals(0, escapes())
    notSharingType()
  }

  @Test fun 設定アプリが選ばれたら_手放して知らせ_計測は続く() = wrongApp(open = { sh("am start -a android.settings.SETTINGS") })

  @Test fun 選んだ設定アプリへ移っても_その絵から見つけたことを渡さない() {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    sh("am start -a android.settings.SETTINGS")
    SystemClock.sleep(1_500)
    ask()
    waitFor("共有を持った") { shell.sharing.value }
    shareScreenGone()
    openPages()
    waitFor("読書アプリに戻った") { front() == pages.name }
    start()
    SystemClock.sleep(1_000)
    shell.lateForTest = true // 離れたと分かるまでの1秒ほどを、のばす
    val before = shell.capture.received
    sh("am start -a android.settings.SETTINGS")
    waitFor("設定アプリの絵が届く") { shell.capture.received > before }
    SystemClock.sleep(3_000)
    shell.lateForTest = false
    waitFor("離れた") { session()!!.getString("state") == "escaped" }
    SystemClock.sleep(1_000)
    assertEquals("違うアプリの絵から見つけたことを渡した", emptyList<PageTracker.Event>(), synchronized(found) { found.toList() })
    openPages()
    waitFor("違うアプリだと気づいて手放す", 12_000) { !shell.sharing.value }
  }

  @Test fun よみりん自身が選ばれたら_手放して知らせ_計測は続く() = wrongApp(pick = {
    // 直前に使ったアプリの所には並ばない。下の、全部のアプリの一覧にある
    val name = app.packageManager.getApplicationLabel(app.applicationInfo).toString()
    var icon = ui.findObject(By.pkg("com.android.systemui").text(name))
    repeat(12) {
      if (icon != null) return@repeat
      ui.swipe(ui.displayWidth / 2, ui.displayHeight * 9 / 10, ui.displayWidth / 2, ui.displayHeight * 6 / 10, 20)
      SystemClock.sleep(700)
      icon = ui.findObject(By.pkg("com.android.systemui").text(name))
    }
    assertNotNull("一覧に「$name」が無い", icon)
    icon.click()
  })

  @Test fun 確かめている間にホームへ行ったら_引き戻さず_共有も手放す() {
    assumeTrue(Build.VERSION.SDK_INT >= 35)
    val monitor = ActivityLifecycleMonitorRegistry.getInstance()
    val came = java.util.concurrent.atomic.AtomicInteger()
    val watch = ActivityLifecycleCallback { a, stage ->
      // 1回目はたずねる前、2回目は許したすぐあと(選んだアプリに、すぐ隠される)、3回目が出し直したとき
      if (a is ShareActivity && stage == Stage.RESUMED && came.incrementAndGet() == 3) {
        Thread { inst.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME) }.start()
      }
    }
    main { monitor.addLifecycleCallback(watch) }
    shell.capture.holdForTest = true
    try {
      ask()
      waitFor("ホームを押した") { came.get() >= 3 }
      waitFor("共有を手放す", 3_000) { !shell.sharing.value }
      val left = came.get() // ホームが効く前の出し直しで、もう1度数えることがある
      SystemClock.sleep(3_000)
      assertEquals("ホームから引き戻した", left, came.get())
      assertNull("ホームにいない", shell.state.value.front)
    } finally {
      main { monitor.removeLifecycleCallback(watch) }
    }
  }

  @Test fun たずねている間は_下の本を隠さない() {
    // 上のほうの縦の線で、明るさの変わる点の割合(19 本のいちばん多いもの)。本の字が見えていれば 0 より大きく、1色の画面なら 0(たずねている間は端末が暗くするので、下がる)
    fun busy(): Double {
      val shot = inst.uiAutomation.takeScreenshot().copy(Bitmap.Config.ARGB_8888, false)
      return (1..19).maxOf { k ->
        val line = (shot.height / 10 until shot.height / 4).map { y -> Color.luminance(shot.getPixel(shot.width * k / 20, y)) }
        line.zipWithNext().count { (a, b) -> kotlin.math.abs(a - b) > 0.02 } / line.size.toDouble()
      }
    }
    var book = 0.0
    waitFor("本の画面に字が出る") { busy().also { book = it } > 0.01 }
    SystemClock.sleep(500)
    app.startActivity(ShareActivity.intent(app))
    assertNotNull(ui.wait(Until.findObject(By.text("Cancel")), 12_000))
    SystemClock.sleep(1_000)
    val asking = busy()
    Log.i("FLOW", "明るさの変わる点の割合: 本 $book、たずねている間 $asking")
    ui.findObject(By.text("Cancel")).click()
    assertTrue("本が隠れた $asking", asking > 0.01)
  }

  @Test fun 許しをもらっても計測を始めなければ_手放す() {
    share(whole = false)
    waitFor("手放した", 20_000) { !shell.sharing.value }
    notSharingType()
  }

  @Test fun 共有を持ったまま_もう1度許しても_新しい共有で撮れる() {
    share(whole = false)
    // 「終わった」と知らせると、前面サービスから、新しい共有のための種類まで外れる。外れるかは間合いしだいなので、知らせそのものを見る
    val told = java.util.Collections.synchronizedList(ArrayList<Boolean>())
    val listening = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Unconfined).launch { shell.sharing.collect { told += it } }
    share(whole = false)
    listening.cancel()
    assertEquals("替えただけなのに、共有が終わったと知らせた", listOf(true), told.toList())
    assertEquals(0x20, serviceTypes() and 0x20)
    read()
  }

  @Test fun 画面全体の共有には_自分の絵が写る() {
    shell.capture.takesWholeForTest = true // 本当は撮らない
    share(whole = true)
    read()
    turn()
    assertTrue(paintChange() > 0.5)
  }
}
