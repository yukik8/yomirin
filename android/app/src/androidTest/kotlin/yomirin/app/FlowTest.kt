package yomirin.app

import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import java.util.regex.Pattern
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 前に出す → たずねる → はい → 触れる → 離れる → 戻る → 終える → ダッシュボード を、本物の端末の出来事で通す。
 * 読書アプリの代わりは Chrome(開発版だけの Targets.kt)。Kindle と Play ブックスでは別に確かめる。
 * 動かす前に許可を出す(android/scripts/emulator-test.sh)。CI では回さない。
 */
@RunWith(AndroidJUnit4::class)
class FlowTest {
  private val inst = InstrumentationRegistry.getInstrumentation()
  private val app = inst.targetContext
  private val ui = UiDevice.getInstance(inst)
  private val chrome get() = app.shell.apps.all.single { "com.android.chrome" in it.packages }

  private fun sh(c: String) = ParcelFileDescriptor.AutoCloseInputStream(inst.uiAutomation.executeShellCommand(c)).use { it.readBytes().decodeToString() }

  private fun openChrome() {
    sh("am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.android.chrome")
    waitFor("Chrome が本当に前に出る") { ui.currentPackageName == "com.android.chrome" }
  }

  private fun page(type: String, vararg extra: Pair<String, Any>) = runBlocking {
    app.shell.pageAsks("ui.send", JSONArray().put(JSONObject().put("type", type).apply { extra.forEach { (k, v) -> put(k, v) } })) as JSONObject
  }

  private fun current() = page("get_status").optJSONObject("session")

  private fun rows(table: String): List<JSONObject> = runBlocking {
    val a = app.shell.pageAsks("sql", JSONArray().put("SELECT v FROM $table ORDER BY k").put(JSONArray()).put("all")) as JSONArray
    (0 until a.length()).map { JSONObject(a.getJSONObject(it).getString("v")) }
  }

  private fun waitFor(what: String, ms: Long = 12_000, ok: () -> Boolean): Long {
    val t = SystemClock.elapsedRealtime()
    while (!ok()) {
      assertTrue("待っても来ない: $what", SystemClock.elapsedRealtime() - t < ms)
      SystemClock.sleep(50)
    }
    return (SystemClock.elapsedRealtime() - t).also { Log.i("FLOW", "$what: $it ms") }
  }

  private fun tapNotice(label: String) {
    val button = By.text(Pattern.compile(label, Pattern.CASE_INSENSITIVE)).pkg("com.android.systemui")
    if (ui.wait(Until.findObject(button), 1_500) == null) ui.openNotification()
    var found = ui.wait(Until.findObject(button), 4_000)
    if (found == null) { // 畳まれていたら、よみりんの行を開く
      val row = ui.findObject(By.text(Pattern.compile("計測中|「.*」")).pkg("com.android.systemui")) ?: error("よみりんの通知が無い")
      val y = row.visibleCenter.y
      ui.findObjects(By.desc(Pattern.compile("Expand|展開"))).minByOrNull { kotlin.math.abs(it.visibleCenter.y - y) }?.click()
      found = ui.wait(Until.findObject(button), 3_000)
    }
    assertNotNull("通知に「$label」が無い", found)
    found.click()
    sh("cmd statusbar collapse")
  }

  @Before fun setUp() {
    assertTrue("使用状況へのアクセスの許可が無い", app.shell.device.canSeeUsage())
    ui.pressHome()
    // 前のテストの「Chrome が前」が残ったまま始めると、まだ開いていないのに開いたと取り違える
    if (app.shell.state.value.watching) waitFor("ホームに戻ったと分かる") { app.shell.state.value.front == null }
  }

  @Test fun 前に出してから終えるまでが記録に残る() {
    // はじめに(外へは何も送らない)・いま読む本
    page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false)
    val title = "テストの本 ${System.currentTimeMillis() % 100_000}"
    runBlocking { app.shell.choose(chrome, title) }
    val before = rows("sessions").size

    // 見張りを入れる(本人と同じに、画面のスイッチから)
    app.startActivity(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    val switch = By.text("読書アプリを開いたら、計測するかをたずねる")
    assertNotNull(ui.wait(Until.findObject(By.text("いま読む本")), 8_000))
    if (ui.findObject(switch) == null) ui.swipe(ui.displayWidth / 2, ui.displayHeight * 3 / 4, ui.displayWidth / 2, ui.displayHeight / 4, 20)
    val toggle = ui.wait(Until.findObject(switch), 3_000)
    if (!toggle.isChecked) toggle.click()
    waitFor("見張りが動く") { app.shell.state.value.watching }

    openChrome()
    waitFor("読書アプリが前だと分かる") { app.shell.state.value.front == chrome.name }
    assertNull("たずねただけで始まった", current())
    tapNotice("はい")
    waitFor("計測が始まる") { app.shell.state.value.measuring == title }

    // 本の上の絵: 本文の枠が届くまで出さない。届いたら(#79 の代わりにここで送る)出て、触れるのは下のまま
    val overlay = app.shell.overlay
    fun overlay(ok: OverlayWindow.() -> Boolean): Boolean { var r = false; inst.runOnMainSync { r = overlay.ok() }; return r }
    assertTrue("枠が無いのに窓がある", overlay { !isOpen })
    inst.runOnMainSync {
      overlay.send(JSONObject().put("type", "rs_text").put("rect", JSONObject().put("left", 60).put("top", 140).put("right", 350).put("bottom", 620)))
    }
    waitFor("重ねる窓が出る") { overlay { isVisible } }

    // 触れたことが分かれば、読んだ時間に入る
    SystemClock.sleep(1_500)
    val from = SystemClock.elapsedRealtime()
    val asked = runBlocking { app.shell.secondsSinceTouch() }!!
    ui.click(ui.displayWidth / 2, ui.displayHeight / 6)
    SystemClock.sleep(300)
    val touched = runBlocking { app.shell.secondsSinceTouch() }!!
    val waited = (SystemClock.elapsedRealtime() - from) / 1000.0
    Log.i("FLOW", "触れる前 $asked 秒 → 後 $touched 秒(待った $waited 秒)")
    // 触れたことが分からなければ asked + (待った時間) になる。分かれば、たずね始めてからの時間より短い
    assertTrue("触れる前が短すぎて見分けられない($asked)", asked > 1.0)
    assertTrue("触れたことが分からない($asked → $touched・待った $waited)", touched < waited)
    waitFor("読んだ時間が入る", 25_000) { current()!!.getInt("read_ms") == 20_000 }
    val since = System.currentTimeMillis() - current()!!.getLong("started_at")
    assertTrue("始めて $since ms で 20 秒が付いた", since >= 19_500)

    ui.pressHome()
    waitFor("離れた") { current()!!.getString("state") == "escaped" }
    waitFor("重ねる窓が隠れる") { overlay { !isVisible } }
    openChrome()
    waitFor("戻った") { current()!!.getString("state") == "active" }

    // 画面を消すのは離脱にしない
    sh("input keyevent SLEEP")
    waitFor("画面が消えて分からなくなる") { app.shell.state.value.front == null }
    sh("input keyevent WAKEUP")
    sh("wm dismiss-keyguard")
    waitFor("また前だと分かる") { app.shell.state.value.front == chrome.name }

    tapNotice("終える")
    waitFor("終わる") { current() == null }
    waitFor("重ねる窓が外れる", 18_000) { overlay { !isOpen } }
    waitFor("記録に書き終わる") { rows("sessions").size > before } // 書いている途中の計測は、もう「無い」と見える
    val s = rows("sessions").also { assertEquals(before + 1, it.size) }.maxBy { it.getLong("started_at") }
    assertEquals(1, s.getInt("escapes"))
    assertEquals("manual", s.getString("reason"))
    assertTrue(s.getInt("read_ms") >= 20_000)
    val events = rows("events").filter { it.getString("session_id") == s.getString("session_id") }.map { it.getString("type") }
    assertEquals(listOf("session_start", "tab_escape", "tab_return", "session_end"), events.filter { it.startsWith("tab_") || it.startsWith("session_") })
    Log.i("FLOW", "記録: read_ms=${s.getInt("read_ms")} escapes=${s.getInt("escapes")} away=${s.getInt("away_total_ms")} events=$events")

    // ダッシュボードに出る
    app.startActivity(PageActivity.intent(app, PageActivity.DASHBOARD).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    assertNotNull("本棚に無い", ui.wait(Until.findObject(By.textContains(title)), 15_000))
  }

  /** 書けなくする仕掛けを入れる・外す。画面の口からは消す SQL を流せないので、別の接続から。 */
  private fun sql(s: String) = SQLiteDatabase.openDatabase(
    app.getDatabasePath("yomirin.sqlite").path, null, SQLiteDatabase.OPEN_READWRITE or SQLiteDatabase.ENABLE_WRITE_AHEAD_LOGGING,
  ).use { it.execSQL(s) }

  @Test fun 記録に書けなくても見張りは止まらず_書けるようになったら渡し直す() {
    page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false)
    runBlocking { app.shell.choose(chrome, "書けないときの本") }
    WatchService.set(app, true)
    openChrome()
    waitFor("読書アプリが前だと分かる") { app.shell.state.value.front == chrome.name }
    runBlocking { app.shell.run { assertEquals(yomirin.shell.SessionDriver.Start.STARTED, it.read()) } }
    sql("CREATE TRIGGER broken BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'broken'); END")
    try {
      ui.pressHome()
      waitFor("失敗していると分かる") { app.shell.state.value.trouble }
      assertEquals("active", current()!!.getString("state"))
      SystemClock.sleep(2_500) // 続けて失敗しても、見張りは生きている
      assertTrue(app.shell.state.value.watching)
    } finally {
      sql("DROP TRIGGER broken")
    }
    waitFor("離れたと渡し直した") { current()!!.getString("state") == "escaped" }
    waitFor("失敗の印が消える") { !app.shell.state.value.trouble }
    assertEquals(1, current()!!.getInt("escapes"))
    openChrome()
    waitFor("戻った") { current()!!.getString("state") == "active" }
    assertNull(runBlocking { app.shell.run { it.end() } }.takeIf { it != Unit })
    assertNull(current())
  }

  /** 画面に出ている、重ねた窓の数(端末の側で数える)。 */
  private fun overlays() = sh("dumpsys window windows").lines().count { it.trim().startsWith("Window #") && "よみりん" in it }

  private fun <T> main(body: () -> T): T {
    var out: Result<T>? = null
    inst.runOnMainSync { out = runCatching(body) }
    return out!!.getOrThrow()
  }

  private fun startWithOverlay() {
    waitFor("読書アプリが前だと分かる") { app.shell.state.value.run { watching && front == chrome.name } }
    runBlocking { app.shell.run { assertEquals(yomirin.shell.SessionDriver.Start.STARTED, it.read()) } }
    val rect = JSONObject().put("left", 60).put("top", 140).put("right", 350).put("bottom", 620)
    waitFor("重ねた窓が見える") {
      main { if (!app.shell.overlay.isOpen) app.shell.overlay.send(JSONObject().put("type", "rs_text").put("rect", rect)) }
      main { app.shell.overlay.isVisible }
    }
    assertEquals(1, overlays())
  }

  private fun ready(title: String) {
    page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false)
    runBlocking { app.shell.choose(chrome, title) }
    WatchService.set(app, true)
    openChrome()
    startWithOverlay()
    waitFor("触れたことを見る窓がある") { main { app.shell.seesTouch } }
  }

  private fun clear() = main { !app.shell.overlay.isVisible && !app.shell.seesTouch }

  @Test fun 記録に書けない間に離れても_見張りを切っても_ほかのアプリの上に窓を残さない() {
    ready("離れるときに書けない本")
    for (t in listOf("events", "kv")) sql("CREATE TRIGGER broken_$t BEFORE INSERT ON $t BEGIN SELECT RAISE(ABORT, 'broken'); END")
    try {
      ui.pressHome()
      waitFor("離れたら窓が隠れる") { clear() }
      assertEquals("active", current()!!.getString("state")) // 核へは渡せていない
      openChrome()
      waitFor("戻ったらまた出る") { main { app.shell.overlay.isVisible && app.shell.seesTouch } }
      WatchService.set(app, false)
      waitFor("見張りを切ったら窓が隠れる") { clear() }
      SystemClock.sleep(2_500) // あとの片付けが失敗しても、出し直さない
      assertTrue(clear())
    } finally {
      for (t in listOf("events", "kv")) sql("DROP TRIGGER broken_$t")
    }
    runBlocking { app.shell.end() }
    assertNull(current())
  }

  @Test fun 終えるときに書けなくても_重ねた窓は手放す() {
    ready("終えるときに書けない本")
    sql("CREATE TRIGGER broken BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'broken'); END")
    try {
      runBlocking { app.shell.end() }
      waitFor("窓が外れる", 18_000) { main { !app.shell.overlay.isOpen && !app.shell.seesTouch } }
      ui.pressHome()
      waitFor("ホームへ") { app.shell.state.value.front == null }
      openChrome()
      waitFor("また前だと分かる") { app.shell.state.value.front == chrome.name }
      assertTrue("戻ったら、終わった絵がまた出た", main { !app.shell.overlay.isOpen })
    } finally {
      sql("DROP TRIGGER broken")
    }
    runBlocking { app.shell.end() }
  }

  @Test fun 記録が壊れて起動し直したら_重ねた窓も閉じ_次の計測で1つだけ出る() {
    page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false)
    runBlocking { app.shell.choose(chrome, "起動し直すときの本") }
    val before = rows("sessions").size
    WatchService.set(app, true)
    openChrome()
    startWithOverlay()
    val first = current()!!.getString("session_id")
    // 全体が触れるとき(残ると、読書アプリに触れなくなる)に起こす
    SystemClock.sleep(1_200)
    main { app.shell.overlay.evaluate("__overlay({type:'rs_debug', show:'finale'})") }
    waitFor("全体が触れる") { main { app.shell.overlay.touchable.isNotEmpty() } }

    runBlocking { app.shell.breakForTest() }
    assertEquals(Shell.Failure.BROKEN, app.shell.state.value.failed)
    runBlocking { app.shell.retry() }
    // 10 秒は待たない(終わりの片付けで、どのみち閉じる)
    waitFor("古い窓が閉じる", 9_000) { main { !app.shell.overlay.isOpen && app.shell.overlay.touchable.isEmpty() } }
    waitFor("端末からも消える", 9_000) { overlays() == 0 }
    assertNull("前の計測が続いている", current())
    assertEquals("close", rows("sessions").single { it.getString("session_id") == first }.getString("reason"))

    startWithOverlay()
    assertTrue(current()!!.getString("session_id") != first)
    SystemClock.sleep(2_500) // 見回りが何度か来ても、増えず、消えない
    assertEquals(1, overlays())
    assertTrue(main { app.shell.overlay.isVisible })
    assertNull(runBlocking { app.shell.end() })
    waitFor("終えたら窓も無い", 18_000) { overlays() == 0 }
    waitFor("記録に書き終わる") { rows("sessions").size > before + 1 }
    assertEquals(before + 2, rows("sessions").size)
  }

  @Test fun 見張りを切っていても_壊れていると分かったらやり直す画面がすぐ出る() {
    WatchService.set(app, false)
    waitFor("見張りが止まる") { !app.shell.state.value.watching }
    app.startActivity(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    assertNotNull(ui.wait(Until.findObject(By.text("いま読む本")), 8_000))
    runBlocking { app.shell.breakForTest() }
    val again = ui.wait(Until.findObject(By.text("もう一度")), 3_000)
    assertNotNull("やり直す画面が出ない", again)
    again.click()
    assertNotNull("戻らない", ui.wait(Until.findObject(By.text("いま読む本")), 8_000))
    assertNull(app.shell.state.value.failed)
  }

  @Test fun 起動し直しが失敗する途中で前のアプリを読みにいっても_次に起動できたら見張りが戻る() {
    page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false)
    runBlocking { app.shell.choose(chrome, "起動に失敗したときの本") }
    WatchService.set(app, true)
    openChrome()
    waitFor("読書アプリが前だと分かる") { app.shell.state.value.run { watching && front == chrome.name } }
    var polled: Job? = null
    app.shell.duringBootForTest = {
      polled = app.shell.scope.launch { app.shell.poll() } // 「読む」を押したのと同じ(鍵を持って、まだ動いていない核に頼む)
      delay(300)
      error("起動しない")
    }
    try {
      runBlocking {
        app.shell.breakForTest()
        app.shell.retry()
      }
    } finally {
      app.shell.duringBootForTest = null
    }
    assertEquals(Shell.Failure.OTHER, app.shell.state.value.failed)
    waitFor("待ち続けない") { polled!!.isCompleted }
    runBlocking { app.shell.retry() }
    waitFor("見張りが戻る") { app.shell.state.value.run { failed == null && watching && front == chrome.name } }
    runBlocking {
      app.shell.run { assertEquals(yomirin.shell.SessionDriver.Start.STARTED, it.read()) }
      assertNull(app.shell.end())
    }
  }

  @Test fun データを全部消すと_壊れて残した記録も消え_続けて使える() {
    page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false)
    val kept = app.getDatabasePath("yomirin-broken-1.sqlite")
    val wal = app.getDatabasePath("yomirin-broken-1.sqlite-wal")
    for (f in listOf(kept, wal)) f.writeText("壊れた記録")
    page("get_status")
    assertTrue("消す前に消えた", kept.exists() && wal.exists())
    assertTrue(page("wipe_all").getBoolean("ok"))
    assertTrue("残した記録が消えていない", !kept.exists() && !wal.exists())
    assertTrue("いまの記録のファイルまで消した", app.getDatabasePath("yomirin.sqlite").exists())
    assertTrue("記録が残っている", page("get_status").getJSONObject("state").isNull("onboarded_at"))
    assertTrue(page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to false, "text" to false, "trivia" to false).getBoolean("ok"))
  }

  /** 要約を送っている人が全部消すと、核はサーバの返事を待つ。待つ間に画面を閉じても・アプリが殺されても、残した記録は残らない。 */
  @Test fun 消す途中で画面を閉じても_壊れて残した記録は残らない() {
    val asked = kotlinx.coroutines.CompletableDeferred<Unit>()
    val reply = kotlinx.coroutines.CompletableDeferred<Unit>()
    val sent = java.util.Collections.synchronizedList(ArrayList<String>())
    app.shell.fetchForTest = { req -> // 本物のサーバへは送らない
      sent += req.getString("method")
      if (req.getString("method") == "DELETE") { asked.complete(Unit); reply.await() }
      JSONObject().put("status", 200).put("headers", JSONObject()).put("body", "{}")
    }
    try {
      page("complete_onboarding", "answers" to JSONArray("[2,1,1,0]"), "telemetry" to true, "text" to false, "trivia" to false)
      page("set_telemetry", "on" to true)
      waitFor("要約を送った") { "POST" in sent }
      val kept = app.getDatabasePath("yomirin-broken-1.sqlite").apply { writeText("壊れた記録") }
      runBlocking {
        val asking = launch(kotlinx.coroutines.Dispatchers.Default) { app.shell.pageAsks("ui.send", JSONArray().put(JSONObject().put("type", "wipe_all"))) }
        kotlinx.coroutines.withTimeout(8_000) { asked.await() }
        val early = !kept.exists()
        asking.cancel() // 画面を閉じた(PageActivity.onDestroy)
        asking.join()
        reply.complete(Unit)
        waitFor("残した記録が消える", 5_000) { !kept.exists() }
        assertTrue("返事を待つ間は、まだ残っていた(この間に殺されると残る)", early)
      }
      assertTrue("記録が残っている", page("get_status").getJSONObject("state").isNull("onboarded_at"))
    } finally {
      reply.complete(Unit)
      page("set_telemetry", "on" to false)
      app.shell.fetchForTest = null
    }
  }

  @Test fun ダッシュボードの描画が落ちても_アプリは落ちない() {
    val page = inst.startActivitySync(PageActivity.intent(app, PageActivity.DASHBOARD).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) as PageActivity
    assertNotNull(ui.wait(Until.findObject(By.clazz("android.webkit.WebView").pkg(app.packageName)), 15_000))
    ui.pressHome()
    inst.runOnMainSync { assertTrue("描画を落とせない", page.web.webViewRenderProcess!!.terminate()) }
    waitFor("画面だけが閉じる") { page.isDestroyed }
  }

  @Test fun はじめにの画面が開く() {
    app.startActivity(PageActivity.intent(app, PageActivity.ONBOARDING).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
    val begin = ui.wait(Until.findObject(By.text("はじめる").pkg(app.packageName)), 15_000)
    assertNotNull(begin)
    assertNotNull("Android の言葉でない", ui.wait(Until.findObject(By.textContains("Kindle や Google Play ブックス").pkg(app.packageName)), 5_000))
    begin.click()
    assertNotNull("質問が出ない", ui.wait(Until.findObject(By.textContains("ショート動画")), 15_000))
  }
}
