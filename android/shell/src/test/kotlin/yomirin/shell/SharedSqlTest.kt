package yomirin.shell

import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 核がまとめて書いている間の、画面からの読み書き(#87)。 */
class SharedSqlTest {
  private val db = JdbcSql()
  private val sql = SharedSql(db)

  private fun core(s: String) = sql.core(s, JSONArray(), all = false)
  private fun rows() = (db.execute("SELECT v FROM t ORDER BY rowid") as JSONArray).let { a -> (0 until a.length()).map { a.getJSONObject(it).getString("v") } }
  private suspend fun put(v: String) = sql.page("INSERT INTO t (v) VALUES (?)", JSONArray().put(v), all = false)
  private fun CoroutineScope.putting(v: String): Deferred<Result<Any>> = async(start = CoroutineStart.UNDISPATCHED) { runCatching { put(v) } }

  /** 端末と同じく、核も画面も1本のスレッドの上。 */
  private fun test(body: suspend CoroutineScope.() -> Unit) = Executors.newSingleThreadExecutor().asCoroutineDispatcher().use { one ->
    runBlocking(one) {
      db.execute("CREATE TABLE t (v TEXT)", all = false)
      body()
    }
  }.also { db.close() }

  @Test fun `核のまとめ書きが失敗して戻っても、その間に来た画面の書き込みは残る`() = test {
    core("BEGIN")
    core("INSERT INTO t (v) VALUES ('核')")
    val page = putting("画面")
    repeat(5) { yield() }
    assertTrue("まとめ書きの途中に挟まった", !page.isCompleted)
    core("ROLLBACK")
    assertTrue(page.await().isSuccess)
    assertEquals(listOf("画面"), rows())
  }

  @Test fun `待つ間に次のまとめ書きが始まれば、それも待つ。画面どうしは来た順`() = test {
    core("BEGIN")
    val pages = listOf("1", "2", "3").map { putting(it) }
    core("COMMIT")
    core("BEGIN") // 起きる前に、次が始まった
    core("INSERT INTO t (v) VALUES ('核')")
    repeat(5) { yield() }
    assertTrue(pages.none { it.isCompleted })
    core("COMMIT")
    val late = putting("4")
    (pages + late).forEach { assertTrue(it.await().isSuccess) }
    assertEquals(listOf("核", "1", "2", "3", "4"), rows())
  }

  @Test fun `待つのをやめた画面は書かず、後ろの画面を止めない`() = test {
    core("BEGIN")
    val gone = putting("やめた")
    val next = putting("次")
    gone.cancelAndJoin()
    core("COMMIT")
    assertTrue(next.await().isSuccess)
    assertEquals(listOf("次"), rows())
  }

  @Test fun `画面からは、読む・入れる・消す・表を作る、だけ`() = test {
    for (s in listOf("BEGIN", "/* */ BEGIN", "-- \nBEGIN", "SAVEPOINT a", "COMMIT", "ROLLBACK", "PRAGMA user_version = 3", "DROP TABLE t", "UPDATE t SET v = ''", "ATTACH ':memory:' AS x", "WITH a AS (SELECT 1) DELETE FROM t")) {
      assertTrue(s, runCatching { sql.page(s, JSONArray(), all = false) }.exceptionOrNull() is SharedSql.OnlyCore)
    }
    put("a")
    assertEquals(1, (sql.page(" select v from t", JSONArray(), all = true) as JSONArray).length())
    sql.page("CREATE TABLE IF NOT EXISTS u (v TEXT)", JSONArray(), all = false)
    sql.page("DELETE FROM t", JSONArray(), all = false)
    assertEquals(emptyList<String>(), rows())
  }

  @Test fun `閉じるときは、途中のまとめ書きを戻し、待っている画面には失敗を返す`() = test {
    core("BEGIN")
    core("INSERT INTO t (v) VALUES ('途中')")
    val page = putting("画面")
    sql.close()
    assertTrue(page.await().exceptionOrNull() is SharedSql.Closed)
    assertTrue(runCatching { core("SELECT 1") }.exceptionOrNull() is SharedSql.Closed)
    assertTrue(!db.inTransaction)
    assertEquals(emptyList<String>(), rows())
  }

  @Test fun `計測を終える書き込みが失敗した瞬間に本を選んでも、選んだ本は残る`() = rig {
    onboard()
    books.choose(kindle, "羅生門")
    front("test.kindle")
    driver.read()
    breakWrites("sessions")
    var chosen: Deferred<Book?>? = null
    runBlocking {
      val outer = this
      this@rig.sql.refuses = { s, _ ->
        if (chosen == null && s.startsWith("INSERT") && "sessions" in s) chosen = outer.async(start = CoroutineStart.UNDISPATCHED) { books.choose(play, "鼻") }
        false
      }
      assertTrue(runCatching { driver.end() }.isFailure)
      assertEquals("鼻", chosen!!.await()!!.title)
    }
    assertEquals("鼻", books.current(play)?.title)
    assertEquals(0, rows("sessions").size)
  }
}
