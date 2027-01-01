package yomirin.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BookKeyTest {
  private val app = ReadingApp("books", setOf("test.reader"))

  /** 期待値は Mac の ReadingApps.normalize(Swift)を動かして作った(手で書いていない)。題はどれも架空か、著作権の切れた作品。 */
  @Test fun `Mac と同じ鍵になる`() {
    val rows = table("/book-keys.tsv")
    assertTrue("表が短い: ${rows.size}", rows.size >= 20)
    for ((title, mac) in rows) assertEquals(title, unescape(mac), BookKey.normalize(unescape(title)))
  }

  /**
   * いまは Mac と違う鍵になる題(決めていない)。Mac の Swift は、半角の濁点・半濁点を前の字と合わせずに残す。ここは標準の
   * NFKC どおりに合わせる。どちらかを直して差が消えたら落ちるので、そのとき book-keys.tsv へ移す。
   */
  @Test fun `Mac と違うと分かっている題`() {
    val rows = table("/book-keys-known-differences.tsv")
    val here = listOf("ガラスの本", "パリ", "ガ")
    assertEquals(here.size, rows.size)
    rows.zip(here).forEach { (row, expected) ->
      assertEquals(row[0], expected, BookKey.normalize(unescape(row[0])))
      assertNotEquals("${row[0]}: 差が無くなった", unescape(row[1]), expected)
    }
  }

  @Test fun `Mac のテストと同じ例`() {
    assertEquals("books:abc の 本", BookKey.of(app, "  ＡＢＣ　の  本 "))
    assertEquals(BookKey.of(app, "abc の 本"), BookKey.of(app, "  ＡＢＣ　の  本 "))
  }

  /** Kindle は、Mac では画面の字を読み取った書名なので、読むたびに揺れる2つ(空白・「一」と「ー」)を無視する。期待値は Mac の readLetters を動かして作った。 */
  @Test fun `Kindle は Mac の Kindle と同じ鍵になる`() {
    val kindle = ReadingApp("kindle", setOf("test.k"))
    val rows = table("/book-keys-kindle.tsv")
    assertTrue("表が短い: ${rows.size}", rows.size >= 10)
    for ((title, mac) in rows) assertEquals(title, "kindle:$mac", BookKey.of(kindle, title))
    assertNotEquals("Play ブックスは今のまま", BookKey.of(app, "a b"), BookKey.of(app, "ab"))
  }

  @Test fun `書名が無ければ鍵を作らない`() {
    for (t in listOf(null, "", " ", "　\n\t", "\u200B\u00A0")) assertNull(BookKey.of(app, t))
  }

  @Test fun `アプリが違えば別の鍵`() {
    assertEquals("kindle:こころ", BookKey.of(ReadingApp("kindle", setOf("test.k")), "こころ"))
    assertEquals("books:こころ", BookKey.of(app, "こころ"))
  }

  private fun table(name: String): List<List<String>> =
    checkNotNull(javaClass.getResource(name)).readText(Charsets.UTF_8).lines()
      .filter { it.isNotBlank() && !it.startsWith("#") }.map { it.split("\t") }

  private fun unescape(s: String): String = Regex("\\\\u\\{([0-9a-f]+)\\}").replace(s) { String(Character.toChars(it.groupValues[1].toInt(16))) }
}
