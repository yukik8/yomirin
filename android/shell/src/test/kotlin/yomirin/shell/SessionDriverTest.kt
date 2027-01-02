package yomirin.shell

import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import yomirin.shell.Rig.Companion.OTHER
import yomirin.shell.SessionDriver.Start

/** 前のアプリの出来事から記録まで。核も SQLite も本物で、端末の出来事と時計だけが作りもの。 */
class SessionDriverTest {
  private suspend fun Rig.ready(title: String = "羅生門") {
    onboard()
    books.choose(kindle, title)
    front("test.kindle")
  }

  private suspend fun Rig.ticks(n: Int, touch: Boolean = true) = repeat(n) {
    pass(20_000)
    if (touch) clock.touched()
    driver.tick()
  }

  @Test fun `前に出す → たずねる → はい → 離れて戻る → 終える が記録に残る`() = rig {
    ready()
    assertEquals("羅生門", prompts.last()!!.title)
    assertEquals(Start.STARTED, driver.answeredYes(prompts.last()!!.key))
    assertEquals(listOf(true), marks)
    ticks(3)
    pass(5_000)
    front(OTHER, from = "test.kindle")
    assertEquals("escaped", current()!!.getString("state"))
    ticks(2) // 離れている間は数えない
    front("test.kindle", from = OTHER)
    ticks(1)
    driver.end()
    assertEquals(listOf(true, false), marks)
    val s = rows("sessions").single()
    assertEquals(80_000, s.getInt("read_ms"))
    assertEquals(1, s.getInt("escapes"))
    assertEquals("manual", s.getString("reason"))
    assertEquals(40_000.0, s.getDouble("away_total_ms"), 500.0)
    assertEquals(
      listOf("session_start", "dwell_tick", "dwell_tick", "dwell_tick", "tab_escape", "tab_return", "dwell_tick", "session_end"),
      rows("events").map { it.getString("type") }.filter { it != "theta_update" && it != "effect_shown" },
    )
    val book = page("get_library").getJSONArray("library").getJSONObject(0)
    assertEquals("羅生門", book.getString("title"))
    assertTrue("ほかのアプリの名前が残った", listOf("sessions", "events", "pages", "kv").none { "secret" in sql.execute("SELECT * FROM $it").toString() })
    assertTrue("サーバを呼んだ", "fetch" !in asked)
  }

  @Test fun `本を選んでいなければ、たずねず、始めず、本を作らない`() = rig {
    onboard()
    front("test.kindle")
    assertTrue(prompts.all { it == null })
    assertEquals(Start.NO_BOOK, driver.read())
    assertNull(current())
    assertEquals(emptyList<Any>(), rows("pages"))
  }

  @Test fun `最初の設定の前は始めない`() = rig {
    books.choose(kindle, "羅生門")
    front("test.kindle")
    assertEquals(Start.NEEDS_ONBOARDING, driver.read())
    assertNull(current())
  }

  @Test fun `読書アプリが前だと分からなければ始めない`() = rig {
    ready()
    val key = prompts.last()!!.key
    front(OTHER, from = "test.kindle")
    assertNull("離れたら引っ込める", prompts.last())
    assertEquals(Start.NOT_IN_FRONT, driver.answeredYes(key))
    assertEquals(Start.NOT_IN_FRONT, driver.read())
    event(RawEvent.Kind.PAUSED, OTHER)
    poll()
    assertEquals(Start.NOT_IN_FRONT, driver.read())
    front("test.kindle")
    assertEquals(Start.STARTED, driver.read())
    assertEquals(Start.BUSY, driver.read())
  }

  @Test fun `たずねた後で本を選び直したら、前の問いの「はい」では始めない`() = rig {
    ready()
    val key = prompts.last()!!.key
    driver.chose(kindle, "こころ")
    assertEquals(Start.NOT_IN_FRONT, driver.answeredYes(key))
    assertEquals(Start.STARTED, driver.read())
    assertEquals("こころ", rows("pages").single().getString("title"))
  }

  @Test fun `操作を見ていない間は、読んだ時間に数えない`() = rig {
    ready()
    driver.read()
    ticks(4, touch = false) // 始めるのに押してから 80 秒まで
    assertEquals(80_000, current()!!.getInt("read_ms"))
    ticks(3, touch = false)
    assertEquals(80_000, current()!!.getInt("read_ms"))
    ticks(1)
    assertEquals(100_000, current()!!.getInt("read_ms"))
  }

  @Test fun `計測の外では、操作の秒をたずねない`() = rig {
    ready()
    ticks(3)
    driver.read()
    driver.end()
    ticks(3)
    assertTrue("idleSeconds" !in asked)
  }

  @Test fun `画面が消えている間は数えず、離脱にもしない。すぐ点ければ続き`() = rig {
    ready()
    driver.read()
    ticks(1)
    event(RawEvent.Kind.SCREEN_OFF)
    event(RawEvent.Kind.PAUSED, "test.kindle")
    poll()
    ticks(2)
    event(RawEvent.Kind.SCREEN_ON)
    event(RawEvent.Kind.RESUMED, "test.kindle")
    poll()
    ticks(1)
    val s = current()!!
    assertEquals(listOf(40_000, 0, "active"), listOf(s.getInt("read_ms"), s.getInt("escapes"), s.getString("state")))
  }

  @Test fun `端末が眠って 3 分を過ぎたら、起きたときに前の計測を閉じ、あらためてたずねる`() = rig {
    ready()
    driver.read()
    ticks(1)
    event(RawEvent.Kind.SCREEN_OFF)
    poll()
    pass(3_600_000)
    event(RawEvent.Kind.SCREEN_ON)
    driver.woke()
    poll()
    assertNull(current())
    assertEquals("idle", rows("sessions").single().getString("reason"))
    assertEquals(20_000, rows("sessions").single().getInt("read_ms"))
    assertEquals("羅生門", prompts.last()!!.title)
  }

  @Test fun `計測中に別の本を選んだら、前の本の計測を終える。同じ本なら続ける`() = rig {
    ready()
    driver.read()
    driver.chose(kindle, " 羅生門 ")
    assertEquals("active", current()!!.getString("state"))
    driver.chose(play, "こころ") // ほかの読書アプリの本
    assertEquals("active", current()!!.getString("state"))
    driver.chose(kindle, "こころ")
    assertNull(current())
    assertEquals(listOf(true, false), marks)
    assertEquals("close", rows("sessions").single().getString("reason"))
  }

  @Test fun `別の読書アプリへ移ったら離脱で、そこではたずねない`() = rig {
    ready()
    books.choose(play, "こころ")
    driver.read()
    val n = prompts.size
    front("test.play", from = "test.kindle")
    assertEquals("escaped", current()!!.getString("state"))
    assertTrue(prompts.drop(n).all { it == null })
  }

  @Test fun `答えていない問いは、読書アプリの中の切り替わりでは消えず、画面を消したら引っ込めて、点けたら出し直す`() = rig {
    ready()
    val n = prompts.size
    event(RawEvent.Kind.PAUSED, "test.kindle")
    event(RawEvent.Kind.RESUMED, "test.kindle", "page")
    poll()
    assertEquals("問いに触らない", n, prompts.size)
    event(RawEvent.Kind.SCREEN_OFF)
    poll()
    assertNull(prompts.last())
    event(RawEvent.Kind.SCREEN_ON)
    poll()
    assertEquals("羅生門", prompts.last()!!.title)
    driver.answeredNo()
    event(RawEvent.Kind.SCREEN_OFF)
    poll()
    event(RawEvent.Kind.SCREEN_ON)
    poll()
    assertNull("「いいえ」のあとは出さない", prompts.last())
  }

  @Test fun `離れた問いは出し直さず、選び直した本は新しくたずねる`() = rig {
    ready()
    front(OTHER, from = "test.kindle")
    front("test.kindle", from = OTHER)
    assertNull(prompts.last())
    front(OTHER, from = "test.kindle")
    driver.chose(kindle, "こころ")
    front("test.kindle", from = OTHER)
    assertEquals("こころ", prompts.last()!!.title)
  }

  private suspend fun fails(body: suspend () -> Unit) = assertTrue("失敗していない", runCatching { body() }.exceptionOrNull() is CoreHost.JsError)

  @Test fun `離脱の書き込みが1回失敗しても、次の周で渡し直す`() = rig {
    ready()
    driver.read()
    breakWrites("events")
    pass(1_000)
    fails { front(OTHER, from = "test.kindle") }
    assertEquals("active", current()!!.getString("state"))
    mendWrites()
    pass(1_000)
    poll()
    assertEquals("escaped", current()!!.getString("state"))
    assertEquals(1, current()!!.getInt("escapes"))
    poll()
    assertEquals("二重に数えない", 1, current()!!.getInt("escapes"))
    breakWrites("events")
    fails { front("test.kindle", from = OTHER) }
    mendWrites()
    poll()
    assertEquals("active", current()!!.getString("state"))
  }

  @Test fun `始める途中で書き込みに失敗したら、核にセッションを残さず、また始められる`() = rig {
    ready()
    val theta = page("get_status").getJSONObject("state").getDouble("theta")
    var started = 0
    for (table in listOf("events", "pages")) {
      breakWrites(table)
      assertEquals(table, Start.FAILED, driver.read())
      mendWrites()
      assertTrue(!driver.measuring && driver.live == null)
      assertNull(table, current())
      assertEquals("$table: 始まっていない計測が残った", started, rows("sessions").size)
      assertEquals(table, Start.STARTED, driver.read())
      driver.end()
      assertNull(current())
      started += 1
    }
    assertEquals("始め損ねを失敗に数えない", theta, page("get_status").getJSONObject("state").getDouble("theta"), 0.0)
  }

  @Test fun `始め損ねの片付けにも失敗し、その間に離れて戻っても、次に始めた計測には混ざらない`() = rig {
    ready()
    attachFails = true // いまの計測を書いたあとで失敗する
    sql.execute("CREATE TRIGGER stuck BEFORE DELETE ON kv BEGIN SELECT RAISE(ABORT, 'stuck'); END", JSONArray(), all = false)
    assertEquals(Start.FAILED, driver.read())
    val left = sql.execute("SELECT v FROM kv WHERE k = 'currentSession'", JSONArray(), all = true) as JSONArray
    assertEquals("保存先に残っていない(この場合を試せていない)", 1, left.length())
    assertNull("始まっていない計測が見えている", current())
    runCatching { front(OTHER, from = "test.kindle") }
    runCatching { front("test.kindle", from = OTHER) }
    attachFails = false
    sql.execute("DROP TRIGGER stuck", JSONArray(), all = false)
    poll()
    assertEquals(Start.STARTED, driver.read())
    assertEquals(0, current()!!.getInt("escapes"))
    ticks(1)
    driver.end()
    assertEquals(listOf(20_000), rows("sessions").map { it.getInt("read_ms") })
  }

  @Test fun `計測中に落ち、次の起動で残りを読むのに失敗しても、起動はして記録が見られ、また始められる`() = rig {
    ready()
    driver.read()
    ticks(1)
    var tried = 0
    sql.refuses = { s, p -> (s.startsWith("SELECT") && "currentSession" in p.toString()).also { if (it) tried++ } }
    Rig(sql).use { next -> // 同じ記録で起動し直す
      assertTrue("読むのを失敗させていない", tried > 0)
      sql.refuses = { _, _ -> false }
      assertEquals(0, next.rows("sessions").size)
      assertTrue(next.page("get_status").getBoolean("ok"))
      next.front(OTHER) // 残りは、前の窓が替わったときに閉じる
      assertNull(next.current())
      assertEquals(listOf(20_000), next.rows("sessions").map { it.getInt("read_ms") })
      assertEquals(listOf(0), next.rows("sessions").map { it.getInt("escapes") })
      next.books.choose(next.kindle, "羅生門")
      next.front("test.kindle", from = OTHER)
      assertEquals(Start.STARTED, next.driver.read())
    }
  }

  @Test fun `起動のときも前のアプリの知らせのときも残りを読めず、残ったまま「読む」を押しても、1回目で始まる`() = rig {
    ready()
    driver.read()
    ticks(1)
    sql.refuses = { s, p -> s.startsWith("SELECT") && "currentSession" in p.toString() }
    Rig(sql).use { next ->
      next.books.choose(next.kindle, "羅生門")
      next.event(RawEvent.Kind.RESUMED, "test.kindle")
      fails { next.poll() }
      sql.refuses = { _, _ -> false }
      assertEquals("残りが無い(この場合を試せていない)", "active", next.current()!!.getString("state"))
      assertEquals(Start.STARTED, next.driver.read())
      assertTrue(next.driver.measuring)
      assertEquals(listOf(true), next.marks)
      assertEquals(listOf(20_000), next.rows("sessions").map { it.getInt("read_ms") })
      next.driver.end()
      assertTrue(!next.driver.measuring)
      assertEquals(listOf(true, false), next.marks)
      assertEquals(2, next.rows("sessions").size)
    }
  }

  @Test fun `終えるときに書けなくても計測は終わり、あとの見張りで1回だけ記録に残る。その間の離脱は付かない`() = rig {
    ready()
    driver.read()
    ticks(1)
    breakWrites("sessions")
    fails { driver.end() }
    assertTrue(!driver.measuring)
    assertEquals(0, rows("sessions").size)
    assertEquals("途中まで書いた分が残った", 0, rows("events").count { it.getString("type") == "session_end" })
    front(OTHER, from = "test.kindle")
    fails { core.invoke("onWatchdog") }
    mendWrites()
    core.invoke("onWatchdog")
    core.invoke("onWatchdog")
    assertNull(current())
    val s = rows("sessions").single()
    assertEquals(20_000, s.getInt("read_ms"))
    assertEquals(0, s.getInt("escapes"))
    assertEquals(1, rows("events").count { it.getString("type") == "session_end" })
  }

  @Test fun `終えるときの最後の書き込みだけ失敗しても、また始められる`() = rig {
    ready()
    driver.read()
    ticks(1)
    sql.execute("CREATE TRIGGER stuck BEFORE DELETE ON kv BEGIN SELECT RAISE(ABORT, 'stuck'); END", JSONArray(), all = false)
    fails { driver.end() }
    sql.execute("DROP TRIGGER stuck", JSONArray(), all = false)
    assertEquals("終了中のまま残る場合を試せていない", "ended", current()!!.getString("state"))
    assertTrue(!driver.measuring)
    assertEquals(Start.STARTED, driver.read())
    driver.end()
    assertNull(current())
    assertEquals(listOf(0, 20_000), rows("sessions").map { it.getInt("read_ms") }.sorted())
  }

  @Test fun `離脱の出来事と状態は一緒に書く。片方だけ書けなければ両方とも戻し、渡し直しても行も回数も1つ`() = rig {
    ready()
    driver.read()
    sql.execute("CREATE TRIGGER stuck BEFORE INSERT ON kv BEGIN SELECT RAISE(ABORT, 'stuck'); END", JSONArray(), all = false)
    fails { front(OTHER, from = "test.kindle") }
    sql.execute("DROP TRIGGER stuck", JSONArray(), all = false)
    poll()
    driver.end()
    assertEquals(1, rows("sessions").single().getInt("escapes"))
    assertEquals(1, rows("events").count { it.getString("type") == "tab_escape" })
  }

  @Test fun `「はい」と「読む」が重なっても、始まるのは1つだけ`() = rig {
    ready()
    val key = prompts.last()!!.key
    val got = coroutineScope { listOf(async { driver.answeredYes(key) }, async { driver.read() }, async { driver.read() }).awaitAll() }
    assertEquals(listOf(Start.STARTED, Start.BUSY, Start.BUSY), got)
    assertEquals(1, rows("events").count { it.getString("type") == "session_start" })
    driver.end()
    assertEquals(1, rows("sessions").size)
  }

  @Test fun `触れたかを見られなければ、始めない`() = rig {
    ready()
    seesTouch = false
    assertEquals(Start.NO_TOUCH, driver.read())
    assertEquals(Start.NO_TOUCH, driver.answeredYes(prompts.first { it != null }!!.key))
    assertNull(current())
    seesTouch = true
    assertEquals(Start.STARTED, driver.read())
  }

  @Test fun `許可が切れたら数えるのをやめ、離脱にはしない。戻れば続き`() = rig {
    ready()
    driver.read()
    ticks(1)
    readable = false
    poll()
    ticks(2)
    readable = true
    poll()
    ticks(1)
    val s = current()!!
    assertEquals(listOf(40_000, 0), listOf(s.getInt("read_ms"), s.getInt("escapes")))
  }

  @Test fun `全消去で、選んだ本も消える`() = rig {
    ready()
    page("wipe_all")
    assertNull(books.current(kindle))
  }

  // MARK: めくり(#79。始めた本の画面かは確かめていない)

  /** 送り待ちの要約。 */
  private fun Rig.outbox(): List<JSONObject> {
    val v = (sql.execute("SELECT v FROM kv WHERE k = 'telemetry_outbox'") as JSONArray).getJSONObject(0).getString("v")
    return JSONArray(v).let { a -> (0 until a.length()).map(a::getJSONObject) }
  }

  private fun Rig.turns() = rows("events").count { it.getString("type") == "page_turn" }

  @Test fun `めくりがあってもなくても、時間・離脱・成否・S・速さ・補助の数・θ・要約は同じ`() {
    fun read(turning: Boolean, escapes: Int, minutes: Int): Pair<Map<String, Any?>, String> {
      var out: Pair<Map<String, Any?>, String>? = null
      rig {
        ready()
        page("set_telemetry", "on" to true) // サーバには届かないので、要約は送り待ちに残る
        driver.read()
        val id = driver.session!!
        repeat(minutes * 3) {
          ticks(1)
          if (turning) assertTrue(driver.turned(id))
        }
        repeat(escapes) {
          front(OTHER, from = "test.kindle")
          pass(5_000)
          front("test.kindle", from = OTHER)
          if (turning) assertTrue(driver.turned(id))
        }
        driver.end()
        assertEquals(if (turning) minutes * 3 + escapes else 0, turns())
        val row = rows("sessions").single()
        // 番号と時刻は回ごとに違い、theta はくじ(±の揺らぎ)が入る
        val keys = row.keySet() - setOf("session_id", "started_at", "theta", "away_total_ms", "stability")
        val state = rows("state").single()
        val sent = outbox().single { it.getString("kind") == "session" }
        assertTrue("要約に、めくりの項目がある", sent.keySet().none { "page_turn" in it })
        val told = (sent.keySet() - setOf("session_id", "date", "hour", "theta", "away_total_ms", "stability")).associateWith { sent.get(it).toString() }
        out = keys.associateWith { row.get(it).toString() } + ("S" to Math.round(row.getDouble("stability") * 100)) to
          listOf("theta", "pace").joinToString { state.opt(it)?.toString() ?: "無し" } + told.toSortedMap()
        assertEquals(0, row.getInt("pages_read"))
        assertTrue("本文が無いのに速さがある", row.isNull("pace_wpm") && row.isNull("pace_cv"))
        assertEquals("補助を出していないのに数えた", 0, row.getInt("hints_shown"))
        assertEquals("本の位置が読めないのに、読んだ所を残した", emptyList<Any>(), rows("readings"))
        assertTrue("絵にめくりを渡した", "rs_page_turn" !in toOverlay)
      }
      return out!!
    }
    for ((escapes, minutes) in listOf(0 to 10, 0 to 2, 4 to 6)) {
      assertEquals("離脱 $escapes・$minutes 分", read(false, escapes, minutes), read(true, escapes, minutes))
    }
  }

  @Test fun `しばらく触れていなければ、めくりを数えず、無操作の終わりを延ばさない`() = rig {
    ready()
    driver.read()
    val id = driver.session!!
    pass(90_000)
    assertTrue("90 秒まではめくり", driver.turned(id))
    pass(1)
    assertEquals(false, driver.turned(id))
    repeat(10) { // 勝手に動く画面
      pass(20_000)
      driver.turned(id)
      core.invoke("onWatchdog")
    }
    assertNull("だれも触れていないのに、計測が続いた", current())
    assertEquals("idle", rows("sessions").single().getString("reason"))
    assertEquals(1, turns())
  }

  @Test fun `離れている間・前が分からない間・前の計測・計測の外のめくりは数えない`() = rig {
    ready()
    assertEquals(false, driver.turned("まだ無い"))
    driver.read()
    val first = driver.session!!
    front(OTHER, from = "test.kindle")
    assertEquals("離れている", false, driver.turned(first))
    front("test.kindle", from = OTHER)
    assertTrue(driver.turned(first))
    readable = false
    pass(1_000)
    poll()
    assertEquals("前が分からない", false, driver.turned(first))
    readable = true
    poll()
    driver.end()
    assertNull(driver.session)
    assertEquals("終えたあと", false, driver.turned(first))
    assertEquals(Start.STARTED, driver.read())
    assertEquals("前の計測のめくり", false, driver.turned(first))
    assertTrue(driver.turned(driver.session!!))
    driver.end()
    assertEquals(2, turns())
  }

  @Test fun `めくりを書けなくても、計測は続く`() = rig {
    ready()
    driver.read()
    val id = driver.session!!
    breakWrites("events")
    assertTrue(runCatching { driver.turned(id) }.exceptionOrNull() is CoreHost.JsError)
    mendWrites()
    assertTrue(driver.turned(id))
    ticks(1)
    driver.end()
    assertEquals(1, turns())
    assertEquals(20_000, rows("sessions").single().getInt("read_ms"))
  }
}
