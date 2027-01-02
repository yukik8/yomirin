package yomirin.shell

import java.io.File
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.text.Normalizer
import javax.imageio.ImageIO
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 撮った本文を読む部品。本物のモデルに、自作の文を縦に組んだ絵(tests/fixtures/ocr)を読ませる。本の絵と字は使わない。 */
class PageReaderTest {
  private val model = File(System.getProperty("yomirin.ocr"))
  private val fixtures = File(System.getProperty("yomirin.fixtures"), "ocr")

  @Test fun `モデルと字の表は、決めたもののまま`() {
    fun sha(name: String) = MessageDigest.getInstance("SHA-256").digest(File(model, name).readBytes()).joinToString("") { "%02x".format(it) }
    assertEquals("93b8273b7ca722344d6aa6d20feb4907df4c3024b52c7d0815a78b8b68efcc78", sha("ndl-24x256-30-q8.onnx"))
    assertEquals("ef8c2b4f80023c4d2e9dc1aac56d45a72834dddcb28877cc7ea80e20a0a373e6", sha("ndl-chars.txt"))
    val notice = File(model, "NOTICE.txt").readText()
    for (s in listOf("国立国会図書館", "CC BY 4.0", "ndl-lab/ndlocr-lite", "8 ビット", "MIT License")) assertTrue(s, s in notice)
  }

  private fun open(): NdlModel {
    val b = File(model, "ndl-24x256-30-q8.onnx").readBytes()
    return NdlModel(ByteBuffer.allocateDirect(b.size).put(b).rewind() as ByteBuffer, File(model, "ndl-chars.txt").readText(), threads = 2)
  }

  private fun frame(name: String, scale: Double): GrayFrame {
    val im = ImageIO.read(File(fixtures, "$name.png"))
    val row = IntArray(im.width)
    val px = ByteArray(im.width * im.height)
    for (y in 0 until im.height) {
      im.raster.getPixels(0, y, im.width, 1, row)
      for (x in row.indices) px[y * im.width + x] = row[x].toByte()
    }
    return GrayFrame(im.width, im.height, px, scale)
  }

  /** 数える前の整え方は tools/ocr-bench/bench.py と同じ。 */
  private fun norm(s: String) = Normalizer.normalize(s, Normalizer.Form.NFKC).replace(Regex("[\\s…‥・.·]"), "")

  private fun distance(a: String, b: String): Int {
    var prev = IntArray(b.length + 1) { it }
    for (i in a.indices) {
      val row = IntArray(b.length + 1)
      row[0] = i + 1
      for (j in b.indices) row[j + 1] = minOf(prev[j] + if (a[i] == b[j]) 0 else 1, prev[j + 1] + 1, row[j] + 1)
      prev = row
    }
    return prev[b.length]
  }

  /**
   * 列・ふりがな・切った絵の数は、どの CPU でも同じはずなので、値そのものを見る。字は、8 ビットの計算が CPU の種類で少し変わるので、幅を持たせる:
   * gothic の「ッ」3つは、手元の Mac(M2)では全部読め、CI の x86_64 と ARM(Neoverse-N2)では全部「ツ」になる。8 ビットにする前のモデルでも、
   * どの機械でも2つ間違える(#117)。「ッ」と「ツ」の違いを除けば 1%、入れても 2% までとする。
   */
  @Test fun `縦書きのページを、右の列から順に読む。ふりがなは入れない`() {
    val want = JSONObject(File(fixtures, "pages.json").readText())
    val pages = want.getJSONObject("pages")
    open().use { m ->
      for ((name, counts) in listOf("small" to listOf(13, 11, 37), "dark" to listOf(10, 7, 23), "gothic" to listOf(10, 3, 23), "short" to listOf(10, 4, 13))) {
        val f = frame(name, want.getDouble("scale"))
        val page = PageReader(m).vertical(f)!!
        val text = norm(pages.getString(name))
        val got = norm(page.lines.joinToString("") { it.text })
        val wrong = distance(got, text)
        val other = distance(got.replace('ッ', 'ツ'), text.replace('ッ', 'ツ'))
        assertEquals("$name: 列・ふりがな・切った絵の数", counts, listOf(page.columns, page.ruby, page.parts))
        assertTrue("$name: ${text.length} 字で誤り $wrong、「ッ」と「ツ」の違いを除いて $other", other <= text.length / 100 && wrong <= text.length / 50)
        assertTrue("$name: 確かさ ${page.sure}", page.sure > 0.95)
        assertEquals(page.lines.sortedByDescending { it.left }, page.lines)
        assertTrue("$name: 箱が絵からはみ出す", page.lines.all { it.left >= 0 && it.top >= 0 && it.right <= f.width / f.scale && it.bottom <= f.height / f.scale && it.top < it.bottom })
      }
    }
  }

  /** 同じ絵に Mac も同じ答えを返す(PageReaderTests.swift)。「い」だけの列は左右の線に割れ、左の線はふりがなほどの細さになる(#116)。 */
  @Test fun `二、三字だけの短い列を、ふりがなと見なして塗らない`() {
    val c = PageColumns.columns(PageColumns.bands(frame("short", 2.625)))
    assertEquals(listOf(Span(73, 131), Span(160, 221), Span(255, 315), Span(351, 401), Span(440, 483), Span(519, 580), Span(607, 669), Span(698, 754), Span(785, 845), Span(873, 934)), c.cols)
    assertEquals(listOf(Span(225, 250), Span(853, 869), Span(939, 961), Span(962, 963)), c.ruby)
  }

  /** 列を黒い帯で描いた絵(中は字の大きさ [em] ごとに、すき間 4px)。 */
  private fun bars(vararg lengths: Int, em: Int = 20): GrayFrame {
    val w = lengths.size * em * 2 + em
    val h = em * 42
    val px = ByteArray(w * h) { 250.toByte() }
    lengths.forEachIndexed { i, n -> // 右から
      val x = w - em * 2 * (i + 1)
      for (k in 0 until n) for (y in em + k * em until em + (k + 1) * em - 4) px.fill(10, y * w + x, y * w + x + em)
    }
    return GrayFrame(w, h, px, 2.0)
  }

  @Test fun `長い列は、字のすき間で 16 字ほどに切る。字の途中では切らない`() {
    val f = bars(40, 17, 3)
    val seen = ArrayList<Pair<Span, Span>>()
    val page = PageReader { _, x, y -> seen += x to y; ColumnModel.Read("字", listOf(0.5)) }.vertical(f)!!
    assertEquals(listOf(3, 1, 1), seen.groupBy { it.first }.values.map { it.size }) // 40 字は 16・16・8、17 字は分けない
    assertEquals(5, page.parts)
    assertEquals(0.5, page.sure, 1e-9)
    assertEquals(listOf("字字字", "字", "字"), page.lines.map { it.text })
    for ((x, y) in seen) for (edge in listOf(y.from, y.to)) assertTrue("字の途中で切った $y", edge >= f.height || (x.from until x.to).all { f.at(it, edge) == 250 })
    assertEquals("箱は dp", 10.0, page.lines[0].top, 1e-9)
  }

  @Test fun `すき間が無ければ目当ての長さで切り、必ず終わる`() {
    val whole = BooleanArray(1_000) { true }
    val cut = PageReader.cut(whole, 20.0)
    assertEquals(0, cut.first().from)
    assertEquals(1_000, cut.last().to)
    assertTrue(cut.zipWithNext().all { (a, b) -> a.to == b.from } && cut.all { it.size in 1..(20 * 17.6).toInt() })
    assertEquals(emptyList<Span>(), PageReader.cut(BooleanArray(100), 20.0))
    assertTrue(PageReader.cut(whole, 0.01).isNotEmpty())
  }

  @Test fun `読めなければ null。0 字のページとは言わない`() {
    val never = ColumnModel { _, _, _ -> error("読む所が無い") }
    assertNull("白い画面", PageReader(never).vertical(GrayFrame(200, 200, ByteArray(40_000) { 250.toByte() }, 2.0)))
    assertNull("1字も返らない", PageReader { _, _, _ -> ColumnModel.Read("", emptyList()) }.vertical(bars(10, 10)))
  }

  @Test fun `いらなくなったら、切った1枚の区切りでやめ、読んだ字を返さない`() {
    var n = 0
    assertNull(PageReader { _, _, _ -> n++; ColumnModel.Read("字", listOf(1.0)) }.vertical(bars(40, 40)) { n < 2 })
    assertEquals(2, n)
  }

  @Test fun `読んだ字は、ログに出しても字数しか出ない`() {
    val page = PageReader { _, _, _ -> ColumnModel.Read("秘密", listOf(1.0, 1.0)) }.vertical(bars(5, 5))!!
    for (s in listOf("$page", "${page.lines}", "${ColumnModel.Read("秘密", listOf(1.0))}")) assertTrue(s, "秘密" !in s)
  }
}
