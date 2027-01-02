// 核の記録の表と設定の置き場(apps/shared/sqlite-ports.js)が使う、SQL を1本通す口(#78)。中身は端末の SQLite(app)。

package yomirin.shell

import org.json.JSONArray

interface Sql {
  /**
   * 1本の SQL を流す。[params] は文字・数・真偽・null だけ。[all] なら行の配列(JSONArray の中に { 列: 値 })、
   * そうでなければ { changes: 件数 }(JSONObject)を返す。
   */
  fun execute(statement: String, params: JSONArray = JSONArray(), all: Boolean = true): Any

  /** まとめて書いている途中か(BEGIN から COMMIT・ROLLBACK まで)。流すのと同じスレッドからたずねる。 */
  val inTransaction: Boolean
}

/** SQL に渡す値。JS の整数は整数のまま渡す(文字で渡すと、JSON の中の数と等しくならない)。 */
sealed class SqlValue {
  object Null : SqlValue()
  class Whole(val value: Long) : SqlValue()
  class Real(val value: Double) : SqlValue()
  class Text(val value: String) : SqlValue()

  companion object {
    fun of(v: Any?): SqlValue = when (v) {
      null, org.json.JSONObject.NULL -> Null
      is Boolean -> Whole(if (v) 1 else 0)
      is Int, is Long -> Whole((v as Number).toLong())
      is Number -> v.toDouble().let { d -> if (d == Math.rint(d) && Math.abs(d) < 9.0e15) Whole(d.toLong()) else Real(d) }
      is String -> Text(v)
      else -> throw IllegalArgumentException("SQL に渡せない値: ${v.javaClass.simpleName}")
    }
  }
}
