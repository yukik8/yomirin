// 本人が選んだ「いま読む本」(#78 の決めていないこと 2 の仮の形)。Android では前のアプリの窓の題が取れないので、画面を撮って
// 読む(#79)までは、読書アプリごとに本人が書名を選ぶ。選んでいなければ本は分からないままにする(推し量って鍵を作らない)。
//
// 置き場は設定の表(kv)。全消去(ダッシュボード)で、ほかの記録と一緒に消える。

package yomirin.shell

import org.json.JSONArray
import org.json.JSONObject

/** 核へ渡す本(app-shell.js の book)。 */
class Book(val windowId: Int, val site: String, val title: String, val key: String) {
  fun json(): JSONObject = JSONObject().put("window_id", windowId).put("site", site).put("title", title).put("key", key)

  override fun toString(): String = "Book($site)" // 書名はログに出さない
}

class BookChoice(private val sql: SharedSql, private val apps: ReadingApps) {
  /** その読書アプリで、いま読む本。選んでいなければ null。毎回読む(全消去で消えたものを覚えておかない)。 */
  fun current(app: ReadingApp): Book? {
    val rows = sql.read("SELECT v FROM kv WHERE k = ?", JSONArray().put(key(app)))
    if (rows.length() == 0) return null
    return book(app, JSONArray("[${rows.getJSONObject(0).getString("v")}]").optString(0))
  }

  /** 選ぶ。空なら「選んでいない」に戻す。核がまとめて書いている間は待つ。 */
  suspend fun choose(app: ReadingApp, title: String?): Book? {
    val b = book(app, title)
    if (b == null) {
      sql.page("DELETE FROM kv WHERE k = ?", JSONArray().put(key(app)), all = false)
    } else {
      sql.page(
        "INSERT INTO kv (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v",
        JSONArray().put(key(app)).put(JSONObject.quote(b.title)),
        all = false,
      )
    }
    return b
  }

  private fun book(app: ReadingApp, title: String?): Book? {
    val key = BookKey.of(app, title) ?: return null
    return Book(apps.windowId(app), app.site, title!!.trim(), key)
  }

  private fun key(app: ReadingApp) = "android_book_${app.site}"
}
