// 核と、画面(ダッシュボード・はじめに・本を選ぶ所)が、同じ接続に SQL を流すときの順番(#87)。Mac の SharedSQL にあたる。
//
// 核がまとめて書いている途中(BEGIN から COMMIT・ROLLBACK まで)に画面の書き込みが挟まると、同じ transaction に入り、核のほうが
// 失敗したときに一緒に戻る(画面には、書けたと返したあとで)。画面の SQL は、核が書き終えるまで待たせる。
// まとめて書けるのは核だけ(画面に許すと、途中で閉じたときに開いたまま残る)。画面からは、読む・入れる・消す・表を作る、の4種だけを通す。

package yomirin.shell

import java.io.Closeable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray

/** どれも、核を動かすスレッドから呼ぶ(transaction は、始めたスレッドのものになる)。待つ間、スレッドは止めない。 */
class SharedSql(private val db: Sql) : Closeable {
  class OnlyCore(statement: String) : Exception("画面からは流せない SQL: ${statement.trim().take(12)}")
  class Closed : Exception("記録を閉じた")

  private enum class Now { FREE, CORE, CLOSED }

  private val now = MutableStateFlow(Now.FREE)

  /** 画面の SQL は来た順(待っているものを、あとから来たものが追い越さない)。 */
  private val inOrder = Mutex()

  /** 核から。待たない。 */
  fun core(statement: String, params: JSONArray, all: Boolean): Any {
    if (now.value == Now.CLOSED) throw Closed()
    try {
      return db.execute(statement, params, all)
    } finally {
      now.value = if (db.inTransaction) Now.CORE else Now.FREE
    }
  }

  /** 画面から。核がまとめて書いていれば、終わるまで待つ。 */
  suspend fun page(statement: String, params: JSONArray, all: Boolean): Any {
    if (!FROM_PAGE.containsMatchIn(statement)) throw OnlyCore(statement)
    return inOrder.withLock {
      // 起きるまでに、次のまとめ書きが始まっていることがある
      while (now.value == Now.CORE) now.first { it != Now.CORE }
      if (now.value == Now.CLOSED) throw Closed()
      db.execute(statement, params, all)
    }
  }

  /** 読むだけ。待たない(画面が流す SQL には使わない)。 */
  fun read(statement: String, params: JSONArray): JSONArray = db.execute(statement, params, all = true) as JSONArray

  /** もう流さない。開いたままのまとめ書きは戻し、待っている画面には失敗を返す。接続そのものは、開いた側が閉じる。 */
  override fun close() {
    if (now.value == Now.CLOSED) return
    try {
      if (db.inTransaction) db.execute("ROLLBACK", all = false)
    } catch (_: Exception) { // 接続を閉じれば戻る
    } finally {
      now.value = Now.CLOSED
    }
  }

  private companion object {
    val FROM_PAGE = Regex("^\\s*(select|insert|delete|create)\\b", RegexOption.IGNORE_CASE)
  }
}
