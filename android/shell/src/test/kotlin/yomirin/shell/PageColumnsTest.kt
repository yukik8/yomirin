package yomirin.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 文字認識のあとの、列への振り分け・読み直す所・並べ方。Mac ではこの部分が文字認識と1つの関数になっていて、切り離して動かせない
 * ので、答えは Mac の式を読んで手で書いた(列の見つけ方までは PageGoldenTest が Mac の答えと照らす)。
 */
class PageColumnsTest {
  private fun columns(vararg at: Int, width: Int = 30) = PageColumns.columns(at.map { Span(it, it + width) })
  private fun seen(t: String, x: Int, y: Int, w: Int, h: Int) = PageColumns.Seen(t, x.toDouble(), y.toDouble(), (x + w).toDouble(), (y + h).toDouble())

  @Test fun `縦長の行は中心の入る列へ。横長の行は外し、どの列にも入らない行は数える`() {
    val a = PageColumns.assign(
      listOf(seen("あ", 104, 10, 22, 200), seen("い", 152, 10, 24, 120), seen("う", 150, 140, 26, 60), seen("横", 100, 300, 200, 20), seen("外", 300, 10, 24, 200)),
      columns(100, 150),
    )
    assertEquals(listOf(listOf("あ"), listOf("い", "う")), a.got.map { l -> l.map { it.text } })
    assertEquals(1, a.missed)
  }

  @Test fun `列の幅の4分の1までのずれは、その列に入れる`() {
    val c = columns(100, 200)
    assertEquals(0, PageColumns.assign(listOf(seen("あ", 127, 0, 20, 90)), c).missed) // 中心 137 <= 130 + 7.5
    assertEquals(1, PageColumns.assign(listOf(seen("あ", 128, 0, 20, 90)), c).missed) // 中心 138
  }

  @Test fun `読み落とした列は、隣り合うまとまりごとに、列の幅の半分だけ広く切り出す`() {
    val c = columns(10, 60, 110, 160, 210, 260)
    val got = List(6) { if (it == 2 || it == 3) listOf(seen("あ", 0, 0, 1, 2)) else emptyList() }
    val r = PageColumns.rereads(got, c, width = 300)
    assertEquals(listOf(listOf(0, 1), listOf(4, 5)), r.map { it.cols })
    assertEquals(listOf(Span(0, 105), Span(195, 300)), r.map { it.crop }) // 左は 10 - 15、右は 290 + 15 が絵の端で止まる
  }

  @Test fun `右の列から。列の中は上から下。箱は列の幅で、読んだ行の上端から下端まで`() {
    val c = columns(100, 150, 200)
    val lines = PageColumns.ordered(listOf(listOf(seen("四", 102, 5, 20, 50)), emptyList(), listOf(seen("二", 202, 90, 20, 50), seen("一", 201, 10, 20, 70))), c)
    assertEquals(listOf("一二", "四"), lines.map { it.text })
    assertEquals(listOf(Span(200, 230), Span(100, 130)), lines.map { it.col })
    assertEquals(10.0 to 140.0, lines[0].top to lines[0].bottom)
  }

  @Test fun `ふりがなは左右 1px 広く地の色で塗り、元の絵は変えない`() {
    val px = ByteArray(10 * 2) { 250.toByte() }.also { it.fill(30, 0, 10) }
    val f = GrayFrame(10, 2, px, 2.0)
    val out = PageColumns.withoutRuby(f, listOf(Span(0, 2), Span(6, 7)), background = 250)
    assertEquals(listOf(250, 250, 250, 30, 30, 250, 250, 250, 30, 30), (0 until 10).map { out.at(it, 0) })
    assertTrue((0 until 10).all { f.at(it, 0) == 30 })
  }

  @Test fun `山が無ければ、列も読み直す所も無い`() {
    val c = PageColumns.columns(emptyList())
    assertEquals(0, c.cols.size)
    assertEquals(1, PageColumns.assign(listOf(seen("あ", 0, 0, 10, 50)), c).missed)
    assertTrue(PageColumns.rereads(emptyList(), c, 100).isEmpty() && PageColumns.ordered(emptyList(), c).isEmpty())
  }

  @Test fun `絵と字の中身は、文字にしても出ない`() {
    val s = "${GrayFrame(1, 1, byteArrayOf(42), 1.0)} ${seen("ひみつ", 0, 0, 1, 1)} ${PageColumns.Line("ひみつ", Span(0, 1), 0.0, 1.0)}"
    assertTrue(s, !s.contains("ひみつ") && !s.contains("42"))
  }
}
