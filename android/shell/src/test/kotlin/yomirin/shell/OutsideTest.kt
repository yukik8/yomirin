package yomirin.shell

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
      runBlocking { ServerFetch.perform(JSONObject().put("url", "https://example.com/").put("method", "POST").put("body", "x")) }
    }
  }

  @Test fun `画面が読めるのは、同梱した web の中だけ`() {
    assertEquals("web/extension/src/dashboard/dashboard.html", WebFiles.asset("${WebFiles.ORIGIN}/extension/src/dashboard/dashboard.html?x=1"))
    for (bad in listOf("${WebFiles.ORIGIN}/../secret", "${WebFiles.ORIGIN}/a/%2e%2e/%2e%2e/b", "https://example.com/a.js", "${WebFiles.ORIGIN}.example.com/a", WebFiles.ORIGIN, "")) {
      assertNull(bad, WebFiles.asset(bad))
    }
    assertEquals("text/javascript", WebFiles.mime("web/a.b/c.js"))
  }
}
