// 画面(ダッシュボード・はじめに)の WebView が読むファイル(#78)。アプリに同梱した web/(mac/scripts/copy-web.sh が写したもの)
// だけを、WebView の中だけの名前 ORIGIN で返す。ネットからは何も読まない。

package yomirin.shell

import java.net.URI

object WebFiles {
  /** Android が WebView の同梱ファイル用に取ってある名前(外には無い)。https なので ES モジュールと crypto.subtle が使える。 */
  const val ORIGIN = "https://appassets.androidplatform.net"

  /** 同梱の中の道。ORIGIN でない・web/ の外へ抜けるなら null。 */
  fun asset(url: String): String? {
    val u = runCatching { URI(url) }.getOrNull() ?: return null
    if ("${u.scheme}://${u.rawAuthority}" != ORIGIN) return null
    val parts = (u.path ?: return null).split('/').filter { it.isNotEmpty() }
    if (parts.isEmpty() || parts.any { it == "." || it == ".." || '\\' in it }) return null
    return "web/" + parts.joinToString("/")
  }

  fun mime(path: String): String = when (path.substringAfterLast('.', "").lowercase()) {
    "html" -> "text/html"
    "js", "mjs" -> "text/javascript"
    "css" -> "text/css"
    "json" -> "application/json"
    "svg" -> "image/svg+xml"
    "png" -> "image/png"
    "webp" -> "image/webp"
    else -> "application/octet-stream"
  }
}
