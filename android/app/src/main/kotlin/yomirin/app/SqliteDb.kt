// 端末に入っている SQLite で、核の SQL を1本ずつ流す(#78)。Mac の SQLiteBridge にあたる。表の作り方・鍵・索引は
// apps/shared/sqlite-ports.js が決める。呼ぶのは1本のスレッドからだけ(BEGIN〜COMMIT は、そのスレッドのものになる)。

package yomirin.app

import android.database.Cursor
import android.database.sqlite.SQLiteCursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteProgram
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.nio.file.Files
import org.json.JSONArray
import org.json.JSONObject
import yomirin.shell.Sql
import yomirin.shell.SqlValue

/**
 * [onBroken] は、記録のファイルが壊れていると分かったときに呼ぶ。Android の既定の処理は、壊れたファイルを黙って消して空から作り直す。
 * 本人の記録を消さないように、ここでは何もせず、開けない・読めないというエラーのままにする。
 */
class SqliteDb(private val file: File?, private val onBroken: () -> Unit = {}) : Sql, Closeable {
  /** 開き直せなかった間と、閉じたあとは null。 */
  private var db: SQLiteDatabase? = open()
  private var closed = false

  /** テストだけが使う(端末の SQLite に、COMMIT を失敗させる)。 */
  internal val rawForTest: SQLiteDatabase get() = ready()

  private fun open(): SQLiteDatabase = if (file == null) {
    SQLiteDatabase.createInMemory(SQLiteDatabase.OpenParams.Builder().build())
  } else {
    file.parentFile?.mkdirs()
    // 書き込みの途中で落ちても壊れないように WAL
    SQLiteDatabase.openDatabase(
      file,
      SQLiteDatabase.OpenParams.Builder().addOpenFlags(SQLiteDatabase.CREATE_IF_NECESSARY).setJournalMode("WAL").setErrorHandler { onBroken() }.build(),
    )
  }

  private fun ready(): SQLiteDatabase {
    check(!closed) { "記録を閉じた" }
    return db ?: open().also { db = it }
  }

  /**
   * COMMIT か ROLLBACK に失敗すると、Android は自分の印だけ先に外し、ファイルの側の transaction は開いたまま残る。もう COMMIT も
   * ROLLBACK も届かず、BEGIN も断られる。接続を閉じれば戻るので、閉じて、次に使うときに開き直す(#87)。
   */
  override fun execute(statement: String, params: JSONArray, all: Boolean): Any {
    val db = ready()
    val together = db.inTransaction()
    try {
      return run(db, statement, params, all)
    } catch (e: Exception) {
      if (together && !db.inTransaction() && file != null) { // メモリの中の記録(テスト)は、閉じると消えるのでそのまま
        this.db = null
        runCatching { db.close() }
      }
      throw e
    }
  }

  private fun run(db: SQLiteDatabase, statement: String, params: JSONArray, all: Boolean): Any {
    if (!all) {
      db.compileStatement(statement).use { st ->
        bind(st, params)
        // execSQL と違い、BEGIN・COMMIT も CREATE も通る
        return JSONObject().put("changes", st.executeUpdateDelete())
      }
    }
    // rawQuery は値を文字でしか渡せない(JSON の中の数と等しくならない)ので、渡すところだけ自分でする
    val rows = JSONArray()
    db.rawQueryWithFactory({ _, driver, table, query ->
      bind(query, params)
      SQLiteCursor(driver, table, query)
    }, statement, null, "").use { c ->
      while (c.moveToNext()) {
        val row = JSONObject()
        for (i in 0 until c.columnCount) {
          row.put(
            c.getColumnName(i),
            when (c.getType(i)) {
              Cursor.FIELD_TYPE_INTEGER -> c.getLong(i)
              Cursor.FIELD_TYPE_FLOAT -> c.getDouble(i)
              Cursor.FIELD_TYPE_STRING -> c.getString(i)
              else -> JSONObject.NULL // BLOB は使わない
            },
          )
        }
        rows.put(row)
      }
    }
    return rows
  }

  override val inTransaction: Boolean get() = db?.inTransaction() == true

  private fun bind(st: SQLiteProgram, params: JSONArray) {
    for (i in 0 until params.length()) when (val v = SqlValue.of(params.get(i))) {
      SqlValue.Null -> st.bindNull(i + 1)
      is SqlValue.Whole -> st.bindLong(i + 1, v.value)
      is SqlValue.Real -> st.bindDouble(i + 1, v.value)
      is SqlValue.Text -> st.bindString(i + 1, v.value)
    }
  }

  override fun close() {
    closed = true
    db?.close()
    db = null
  }

  companion object {
    /** 壊れた記録を別の名前に変えて残す(消さない)。変えた後の名前を返す。書き込みの控え(-wal)も、いっしょに開けるように揃える。 */
    fun setAside(file: File, stamp: String): File {
      val to = File(file.parentFile, "${file.nameWithoutExtension}-broken-$stamp.${file.extension}")
      for (suffix in listOf("-wal", "-shm", "")) {
        val from = File(file.path + suffix)
        if (from.exists()) Files.move(from.toPath(), File(to.path + suffix).toPath()) // 同じ名前があれば失敗する(上書きしない)
      }
      return to
    }

    /** setAside で残したものを、書き込みの控えごと全部消す。いまの記録には触らない。消せないものがあれば、残りを消してから投げる。 */
    fun dropAside(file: File) {
      val name = Regex("${Regex.escape(file.nameWithoutExtension)}-broken-[^.]*\\.${Regex.escape(file.extension)}(-wal|-shm|-journal)?")
      val found = file.absoluteFile.parentFile?.listFiles { f -> name.matches(f.name) } ?: throw IOException("記録の置き場所を読めない")
      val failed = found.mapNotNull { f -> runCatching { Files.deleteIfExists(f.toPath()) }.exceptionOrNull() }
      if (failed.isNotEmpty()) throw IOException("${failed.size} 個を消せない", failed.first())
    }
  }
}
