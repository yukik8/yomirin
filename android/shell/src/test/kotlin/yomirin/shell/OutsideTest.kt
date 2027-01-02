package yomirin.shell

import com.sun.net.httpserver.HttpServer
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.URI
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** アプリの外との境: 送り先と、画面が読めるファイル。 */
class OutsideTest {
  @Test fun `送ってよいのは、よみりんのサーバだけ`() {
    assertTrue(ServerFetch.allowed("https://reading-scaffold.vercel.app/quiz"))
    for (bad in listOf(
      "http://reading-scaffold.vercel.app/quiz", "https://reading-scaffold.vercel.app:8443/quiz", "https://example.com/",
      "https://reading-scaffold.vercel.app.example.com/", "https://user:pw@reading-scaffold.vercel.app/quiz",
      "https://reading-scaffold.vercel.app@example.com/", "file:///etc/hosts", "", "::",
    )) assertFalse(bad, ServerFetch.allowed(bad))
  }

  @Test fun `許していない先は、送る前に断る`() {
    assertThrows(ServerFetch.Refused::class.java) {
      runBlocking { ServerFetch.perform(JSONObject().put("url", "https://example.com/").put("method", "POST").put("body", "x"), "Yomirin/1") }
    }
  }

  @Test fun `端末の機種や版を送らない。核が何を頼んでも、送る側の名前と版だけ`() {
    val got = ArrayList<Map<String, List<String>>>()
    val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    server.createContext("/") {
      got += it.requestHeaders.toMap()
      it.sendResponseHeaders(200, 2)
      it.responseBody.use { o -> o.write("ok".toByteArray()) }
    }
    server.start()
    try {
      for (h in listOf(JSONObject(), JSONObject().put("user-agent", "Dalvik/2.1.0 (Linux; Android 15; 機種)"))) {
        val c = URI("http://127.0.0.1:${server.address.port}/quiz").toURL().openConnection() as HttpURLConnection
        val reply = ServerFetch.exchange(c, JSONObject().put("method", "POST").put("headers", h.put("content-type", "application/json")).put("body", "{}"), "Yomirin/0.1.0")
        assertEquals("ok", reply.getString("body"))
      }
    } finally {
      server.stop(0)
    }
    assertEquals(listOf(listOf("Yomirin/0.1.0"), listOf("Yomirin/0.1.0")), got.map { m -> m.entries.single { it.key.equals("user-agent", true) }.value })
  }

  @Test fun `画面が読めるのは、同梱した web の中だけ`() {
    assertEquals("web/extension/src/dashboard/dashboard.html", WebFiles.asset("${WebFiles.ORIGIN}/extension/src/dashboard/dashboard.html?x=1"))
    for (bad in listOf("${WebFiles.ORIGIN}/../secret", "${WebFiles.ORIGIN}/a/%2e%2e/%2e%2e/b", "https://example.com/a.js", "${WebFiles.ORIGIN}.example.com/a", WebFiles.ORIGIN, "")) {
      assertNull(bad, WebFiles.asset(bad))
    }
    assertEquals("text/javascript", WebFiles.mime("web/a.b/c.js"))
  }
}
