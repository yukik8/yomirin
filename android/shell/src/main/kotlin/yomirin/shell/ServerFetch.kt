// 核の fetch を受けて送る(#78・apps/shared/shell/fetch.js)。送り先はよみりんのサーバだけ(許可の表)。Mac の ServerFetch にあたる。
// ほかへは送らない — 核や画面の JS が何を頼んでも、本文や記録がよみりんのサーバ以外へ出ない。転送(リダイレクト)も追わない。

package yomirin.shell

import java.net.HttpURLConnection
import java.net.URI
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

object ServerFetch {
  class Refused : Exception("よみりんのサーバ以外へは送らない")

  fun allowed(url: String): Boolean {
    val u = runCatching { URI(url) }.getOrNull() ?: return false
    return u.scheme == "https" && u.rawAuthority == "reading-scaffold.vercel.app"
  }

  /**
   * { url, method, headers, body } → { status, headers, body }。[userAgent] は、送る側の名前と版だけ
   * (何も付けないと、Android が OS の版・機種名・ビルド番号を付けて送る)。
   */
  suspend fun perform(req: JSONObject, userAgent: String): JSONObject {
    val url = req.optString("url")
    if (!allowed(url)) throw Refused()
    return withContext(Dispatchers.IO) { exchange(URI(url).toURL().openConnection() as HttpURLConnection, req, userAgent) }
  }

  internal fun exchange(c: HttpURLConnection, req: JSONObject, userAgent: String): JSONObject {
    try {
      c.instanceFollowRedirects = false
      c.connectTimeout = TIMEOUT_MS
      c.readTimeout = TIMEOUT_MS
      c.useCaches = false
      c.requestMethod = req.optString("method", "GET").uppercase()
      req.optJSONObject("headers")?.let { h -> for (k in h.keys()) c.setRequestProperty(k, h.getString(k)) }
      c.setRequestProperty("User-Agent", userAgent)
      if (!req.isNull("body")) {
        c.doOutput = true
        c.outputStream.use { it.write(req.getString("body").toByteArray()) }
      }
      val status = c.responseCode
      val body = (if (status >= 400) c.errorStream else c.inputStream)?.use { it.readBytes().decodeToString() } ?: ""
      val headers = JSONObject()
      for ((k, v) in c.headerFields) if (k != null) headers.put(k.lowercase(), v.joinToString(", "))
      return JSONObject().put("status", status).put("headers", headers).put("body", body)
    } finally {
      c.disconnect()
    }
  }

  private const val TIMEOUT_MS = 30_000
}
