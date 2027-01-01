package yomirin.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

/** パッケージ名はどれも架空。本物の名前は、実機で確かめてから殻の側で渡す。 */
class ReadingAppsTest {
  private val one = ReadingApp("kindle", setOf("test.reader.one", "test.reader.one.beta"))
  private val two = ReadingApp("play_books", setOf("test.reader.two"))
  private val apps = ReadingApps(listOf(one, two))

  @Test fun `表にある名前だけを読書アプリにする`() {
    assertEquals(one, apps.find("test.reader.one"))
    assertEquals(one, apps.find("test.reader.one.beta"))
    assertEquals(two, apps.find("test.reader.two"))
  }

  @Test fun `似た名前・空・null は読書アプリにしない`() {
    for (p in listOf("test.reader.one.fake", "test.reader", "TEST.reader.one", " test.reader.one", "", null)) assertNull(apps.find(p))
  }

  @Test fun `表が空なら、どれも読書アプリでない`() = assertNull(ReadingApps(emptyList()).find("test.reader.one"))

  @Test fun `あいまいな表は作れない`() {
    fun bad(f: () -> Unit) { assertThrows(IllegalArgumentException::class.java) { f() } }
    bad { ReadingApps(listOf(one, ReadingApp("books", setOf("test.reader.one")))) }
    bad { ReadingApps(listOf(one, ReadingApp("kindle", setOf("test.other")))) }
    bad { ReadingApp("kindle", emptySet()) }
    bad { ReadingApp("kindle", setOf(" ")) }
    for (site in listOf("", "Kindle", "kin:dle", "_k", "k_")) bad { ReadingApp(site, setOf("test.a")) }
  }

  @Test fun `渡した後に元の集合を変えても、表は変わらない`() {
    val mutable = mutableSetOf("test.a")
    val app = ReadingApp("books", mutable)
    mutable += "test.b"
    assertNull(ReadingApps(listOf(app)).find("test.b"))
  }
}
