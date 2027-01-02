package yomirin.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** 端末に入っている SQLite で、核が使う書き方が通るか。 */
@RunWith(AndroidJUnit4::class)
class SqliteDbTest {
  private fun SqliteDb.rows(s: String, vararg p: Any?) = execute(s, JSONArray(p.map { it ?: JSONObject.NULL })) as JSONArray

  @Test fun まとめて書いている途中かが分かる() = SqliteDb(null).use { db ->
    assertEquals(false, db.inTransaction)
    for (end in listOf("COMMIT", "ROLLBACK")) {
      db.execute("BEGIN", all = false)
      assertEquals(true, db.inTransaction)
      db.execute(end, all = false)
      assertEquals(false, db.inTransaction)
    }
  }

  /** COMMIT のときに初めて確かめる決まり(外部キー)を破って、本物の SQLite に COMMIT を断らせる。transaction は開いたまま残る。 */
  @Test fun まとめ書きを終えるのに失敗しても_途中の分だけ戻り_次から読み書きできる() {
    val file = InstrumentationRegistry.getInstrumentation().targetContext.getDatabasePath("test-${System.nanoTime()}.sqlite")
    try {
      SqliteDb(file).use { db ->
        db.execute("CREATE TABLE a (k INTEGER PRIMARY KEY)", all = false)
        db.execute("CREATE TABLE b (k INTEGER REFERENCES a (k) DEFERRABLE INITIALLY DEFERRED)", all = false)
        db.execute("INSERT INTO a VALUES (1)", all = false)
        db.rawForTest.setForeignKeyConstraintsEnabled(true)
        db.execute("BEGIN", all = false)
        db.execute("INSERT INTO a VALUES (2)", all = false)
        db.execute("INSERT INTO b VALUES (9)", all = false)
        assertThrows(android.database.sqlite.SQLiteConstraintException::class.java) { db.execute("COMMIT", all = false) }
        assertEquals(false, db.inTransaction)
        // 共有の JS は、ここで ROLLBACK を試し、断られたら BEGIN と ROLLBACK で確かめる(sqlite-ports.js の rollback)
        assertThrows(Exception::class.java) { db.execute("ROLLBACK", all = false) }
        db.execute("BEGIN", all = false)
        db.execute("ROLLBACK", all = false)
        assertEquals("""[{"k":1}]""", db.rows("SELECT k FROM a").toString())
        assertEquals(0, db.rows("SELECT k FROM b").length())
        db.execute("BEGIN", all = false)
        db.execute("INSERT INTO a VALUES (3)", all = false)
        db.execute("COMMIT", all = false)
      }
      SqliteDb(file).use { assertEquals("""[{"k":1},{"k":3}]""", it.rows("SELECT k FROM a ORDER BY k").toString()) }
    } finally {
      android.database.sqlite.SQLiteDatabase.deleteDatabase(file)
    }
  }

  @Test fun 閉じたあとは_開き直さずに断る() {
    val file = InstrumentationRegistry.getInstrumentation().targetContext.getDatabasePath("test-${System.nanoTime()}.sqlite")
    try {
      val db = SqliteDb(file)
      db.close()
      assertThrows(IllegalStateException::class.java) { db.rows("SELECT 1") }
    } finally {
      android.database.sqlite.SQLiteDatabase.deleteDatabase(file)
    }
  }

  @Test fun 行と型を保ち_RETURNINGは1回だけ入る() = SqliteDb(null).use { db ->
    db.execute("CREATE TABLE t (k INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT NOT NULL)", all = false)
    assertEquals(1, db.rows("INSERT INTO t (v) VALUES (?) RETURNING k", """{"a":1.5,"b":"𠮷 字","n":5}""").getJSONObject(0).getInt("k"))
    assertEquals(1, db.rows("SELECT k FROM t").length())
    val r = db.rows("SELECT json_extract(v,'$.a') AS a, json_extract(v,'$.b') AS b, NULL AS z FROM t WHERE json_extract(v,'$.n') = ?", 5.0).getJSONObject(0)
    assertEquals(1.5, r.getDouble("a"), 0.0)
    assertEquals("𠮷 字", r.getString("b"))
    assertTrue(r.isNull("z"))
    assertEquals(1, (db.execute("DELETE FROM t WHERE k = ?", JSONArray("[1]"), all = false) as JSONObject).getInt("changes"))
  }

  @Test fun 壊れた記録は消さずにエラーにし_別の名前で残せる() {
    val dir = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir.resolve("broken-${System.nanoTime()}").apply { mkdirs() }
    val file = dir.resolve("y.sqlite")
    val bytes = ByteArray(20_000) { (it * 7).toByte() }
    file.writeBytes(bytes)
    try {
      var told = 0
      assertThrows(Exception::class.java) { SqliteDb(file) { told++ }.use { it.rows("SELECT count(*) FROM sqlite_master") } }
      assertTrue("壊れていると言わない", told > 0)
      assertTrue("中身が替わった", file.readBytes().contentEquals(bytes))
      val kept = SqliteDb.setAside(file, "1")
      assertTrue(!file.exists() && kept.readBytes().contentEquals(bytes))
      SqliteDb(file).use { assertEquals(0, it.rows("SELECT name FROM sqlite_master WHERE name != 'android_metadata'").length()) }
      assertThrows(Exception::class.java) { SqliteDb.setAside(file, "1") } // 前に残したものを上書きしない
      assertTrue(kept.readBytes().contentEquals(bytes))
      // 全部消すとき: 残したもの(控えも)だけを消し、いまの記録と、ほかの名前のファイルには触らない
      for (n in listOf("y-broken-1.sqlite-wal", "y-broken-2.sqlite", "y-broken-2.sqlite-shm", "yy-broken-1.sqlite", "y-broken-1.txt")) dir.resolve(n).writeText("x")
      SqliteDb(file).use { it.execute("CREATE TABLE mine (k TEXT)", all = false) }
      SqliteDb.dropAside(file)
      SqliteDb.dropAside(file) // 何も無くても失敗しない
      // 1つ消せなくても(中身のあるフォルダ)、残りは消してから知らせる。置き場所を読めないのも失敗
      val stuck = dir.resolve("y-broken-3.sqlite").apply { mkdir(); resolve("in").writeText("x") }
      for (n in listOf("y-broken-2.sqlite", "y-broken-4.sqlite")) dir.resolve(n).writeText("x")
      assertThrows(java.io.IOException::class.java) { SqliteDb.dropAside(file) }
      assertTrue(stuck.exists() && !dir.resolve("y-broken-2.sqlite").exists() && !dir.resolve("y-broken-4.sqlite").exists())
      stuck.deleteRecursively()
      assertThrows(java.io.IOException::class.java) { SqliteDb.dropAside(dir.resolve("none/y.sqlite")) }
      assertEquals(listOf("y-broken-1.txt", "yy-broken-1.sqlite"), dir.list()!!.filter { "broken" in it }.sorted())
      SqliteDb(file).use { assertEquals(1, it.rows("SELECT name FROM sqlite_master WHERE name = 'mine'").length()) }
    } finally {
      dir.deleteRecursively()
    }
  }

  @Test fun まとめて入れて途中で失敗したら全部戻り_多くの行も読める() {
    val file = InstrumentationRegistry.getInstrumentation().targetContext.getDatabasePath("test-${System.nanoTime()}.sqlite")
    val thread = Executors.newSingleThreadExecutor()
    try {
      thread.submit {
        SqliteDb(file).use { db ->
          db.execute("CREATE TABLE t (k TEXT PRIMARY KEY, v TEXT)", all = false)
          db.execute("BEGIN", all = false)
          db.rows("INSERT INTO t VALUES ('a', 'b') RETURNING k")
          db.execute("ROLLBACK", all = false)
          assertEquals(0, db.rows("SELECT k FROM t").length())
          db.execute("BEGIN", all = false)
          for (i in 0 until 3_000) db.execute("INSERT INTO t VALUES (?, ?)", JSONArray().put("$i").put("字".repeat(500)), all = false)
          db.execute("COMMIT", all = false)
          assertEquals(3_000, db.rows("SELECT k, v FROM t").length())
          assertEquals("wal", db.rows("PRAGMA journal_mode").getJSONObject(0).getString("journal_mode"))
          assertThrows(Exception::class.java) { db.rows("SELEC 1") }
        }
      }.get()
    } finally {
      thread.shutdown()
      android.database.sqlite.SQLiteDatabase.deleteDatabase(file)
    }
  }
}
