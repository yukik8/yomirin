package yomirin.shell

import org.json.JSONArray
import org.json.JSONObject
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** 核を本当にまとめて QuickJS で動かし、記録の表(SQLite)までを通す。 */
class CoreHostTest {
  @Test fun `起動すると表ができ、鼓動の間隔が分かる`() = rig {
    assertEquals(20_000L, core.tickMs)
    val tables = (sql.execute("SELECT name FROM sqlite_master WHERE type = 'table'") as JSONArray).toList().map { (it as Map<*, *>)["name"] }
    assertTrue("$tables", tables.containsAll(listOf("sessions", "events", "pages", "kv")))
    assertEquals(emptyList<String>(), logs)
  }

  @Test fun `核の中で投げたら JsError で返り、次の頼みは通る`() = rig {
    val e = runCatching { core.invoke("start", null) }.exceptionOrNull()
    assertTrue("$e", e is CoreHost.JsError)
    assertTrue(page("get_status").getBoolean("ok"))
  }

  @Test fun `殻が断ったら、核はセッションを残さない`() = rig {
    onboard()
    books.choose(kindle, "羅生門")
    front("test.kindle")
    val e = runCatching { core.invoke("start", 1) }.exceptionOrNull() // 殻を通さずに始める
    assertTrue("$e", e is CoreHost.JsError)
    assertEquals(null, current())
  }

  @Test fun `字をそのまま行き来させる(絵文字・引用符・改行・行の区切り・対のない代理のほか)`() = rig {
    for (s in listOf("こころ", "𠮷野家 👨‍👩‍👧", "\"引用\" と \\ と '", "改\n行\t", "\u2028\u2029", "")) {
      core.invoke("onFront", JSONObject().put("window_id", 1).put("site", "kindle").put("title", s).put("key", "kindle:$s"))
        .let { assertEquals(s, (it as JSONObject).getJSONObject("prompt").getString("title")) }
    }
  }

  @Test fun `SHA-256 と UUID が Java と同じ形になる`() = rig {
    onboard()
    books.choose(kindle, "羅生門")
    front("test.kindle")
    driver.read()
    val want = java.security.MessageDigest.getInstance("SHA-256").digest("kindle:羅生門".toByteArray()).joinToString("") { "%02x".format(it) }
    assertEquals(want, rows("pages").single().getString("page_id"))
    assertTrue(current()!!.getString("session_id").matches(Regex("[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")))
  }

  @Test fun `サーバへ送る頼みは、殻が断れば静かに諦める`() = rig {
    page("set_telemetry", "on" to true)
    onboard()
    assertTrue(page("get_status").getBoolean("ok"))
    assertFalse(logs.toString(), logs.any { it.contains("エラー") })
  }

  @Test fun `核へ返せない値は投げ、無限大は null にする`() {
    assertEquals("null", CoreHost.json(Double.POSITIVE_INFINITY))
    assertEquals("null", CoreHost.json(null))
    assertEquals("\"字\"", CoreHost.json("字"))
    assertThrows(IllegalArgumentException::class.java) { CoreHost.json(listOf(1)) }
  }

  @Test fun `閉じたあとに頼まれても、待ち続けずに失敗する`() = rig {
    core.close()
    val e = kotlinx.coroutines.withTimeout(2_000) { runCatching { core.invoke("getCurrent") }.exceptionOrNull() }
    org.junit.Assert.assertTrue("$e", e is CoreHost.JsError)
  }

  /** 待っている間、呼んだ側は見張りの鍵を持っていることがある。待ち続けると、見張りごと止まる。 */
  @Test fun `起動に失敗した核へ、起動の前や途中に頼んでいても、待ち続けずに失敗する`() = kotlinx.coroutines.runBlocking {
    val thread = java.util.concurrent.Executors.newSingleThreadExecutor()
    val core = CoreHost(thread.asCoroutineDispatcher(), {}) { _, _ -> null }
    try {
      val early = async { runCatching { core.invoke("getCurrent") }.exceptionOrNull() }
      kotlinx.coroutines.yield() // 頼んでから起動が始まる
      org.junit.Assert.assertTrue(runCatching { core.start("", "throw new Error('起動できない')", org.json.JSONObject()) }.isFailure)
      withContext(thread.asCoroutineDispatcher()) { core.close() }
      val late = async { runCatching { core.invoke("getCurrent") }.exceptionOrNull() }
      for (e in listOf(early, late)) {
        val got = kotlinx.coroutines.withTimeoutOrNull(2_000) { e.await() }
        org.junit.Assert.assertTrue("待ち続けた・別の失敗: $got", got is CoreHost.JsError)
      }
    } finally {
      coroutineContext[kotlinx.coroutines.Job]!!.children.forEach { it.cancel() }
      thread.shutdown()
    }
  }
}
