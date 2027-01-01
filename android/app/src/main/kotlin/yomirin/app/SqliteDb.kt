// 端末に入っている SQLite で、核の SQL を1本ずつ流す(#78)。Mac の SQLiteBridge にあたる。表の作り方・鍵・索引は
// apps/shared/sqlite-ports.js が決める。呼ぶのは1本のスレッドからだけ(BEGIN〜COMMIT は、そのスレッドのものになる)。

package yomirin.app

import android.database.Cursor
import android.database.sqlite.SQLiteCursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteProgram
import java.io.Closeable
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import yomirin.shell.Sql
import yomirin.shell.SqlValue

class SqliteDb(file: File?) : Sql, Closeable {
  private val db: SQLiteDatabase = if (file == null) {
    SQLiteDatabase.createInMemory(SQLiteDatabase.OpenParams.Builder().build())
  } else {
    file.parentFile?.mkdirs()
    // 書き込みの途中で落ちても壊れないように WAL
    SQLiteDatabase.openDatabase(
      file,
      SQLiteDatabase.OpenParams.Builder().addOpenFlags(SQLiteDatabase.CREATE_IF_NECESSARY).setJournalMode("WAL").build(),
    )
  }

  override fun execute(statement: String, params: JSONArray, all: Boolean): Any {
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

  private fun bind(st: SQLiteProgram, params: JSONArray) {
    for (i in 0 until params.length()) when (val v = SqlValue.of(params.get(i))) {
      SqlValue.Null -> st.bindNull(i + 1)
      is SqlValue.Whole -> st.bindLong(i + 1, v.value)
      is SqlValue.Real -> st.bindDouble(i + 1, v.value)
      is SqlValue.Text -> st.bindString(i + 1, v.value)
    }
  }

  override fun close() = db.close()
}
