// 撮った1枚の、縦書きの本文を読む(#79)。Mac の PageReader.swift にあたる。読むのは端末の中だけ。
// **まだ計測にも本の上の絵にもつないでいない**(使うのは開発版の測る画面だけ)。
//   1. 列とふりがなを見分け、ふりがなを地の色で塗る(PageColumns)
//   2. 列を、字のすき間で 16 字ほどに切る。長いまま読むと、途中を何字もまとめて落とすことがある(#79 の比べ)
//   3. 切った1枚ずつをモデルに渡す(NdlModel)。列の中は上から下、列は右から左につなぐ
//
// 絵も読んだ字もメモリの中だけで、どこにも書かない(約束 11)。1本のスレッドから呼ぶ。

package yomirin.shell

import kotlin.math.abs

/** 読んだ1列。箱は、渡した絵の左上からの dp。 */
class ReadLine(val text: String, val left: Double, val top: Double, val right: Double, val bottom: Double) {
  /** 読んだ字を記録やログに出さない。 */
  override fun toString(): String = "ReadLine(${text.length} 字)"
}

/** 読んだページ。[lines] は読む順。 */
class ReadPage(
  val lines: List<ReadLine>,
  /** モデルの確かさ(字ごとの 0〜1)の平均。読めたとしてよい境目は、本物の画面を見てから決める。 */
  val sure: Double,
  val columns: Int,
  val ruby: Int,
  /** 何枚に切って読んだか。 */
  val parts: Int,
) {
  override fun toString(): String = "ReadPage(${lines.size} 列)"
}

/** 縦の字が1列に並んだ絵を読むもの。 */
fun interface ColumnModel {
  /** [f] の [cols]・[rows] の範囲にある字と、字ごとの確かさ(0〜1)。 */
  fun read(f: GrayFrame, cols: Span, rows: Span): Read

  class Read(val text: String, val sure: List<Double>) {
    override fun toString(): String = "Read(${text.length} 字)"
  }
}

class PageReader(private val model: ColumnModel) {
  /**
   * 縦書きの本文の枠だけを切り出した絵を読む。列が無い・1字も読めないなら null(「0 字のページ」とは言わない)。
   * [go] が偽になったら、切った1枚の区切りでやめて null を返す。
   */
  fun vertical(frame: GrayFrame, go: () -> Boolean = { true }): ReadPage? {
    val bg = PageFrames.background(frame)
    val c = PageColumns.columns(PageColumns.bands(frame, bg))
    if (c.cols.isEmpty()) return null
    val f = PageColumns.withoutRuby(frame, c.ruby, bg)
    val em = charSize(c.cols)
    val lines = ArrayList<ReadLine>()
    val sure = ArrayList<Double>()
    var parts = 0
    for (col in c.cols.sortedByDescending { it.from }) {
      val x = around(col, em, f.width)
      val ink = BooleanArray(f.height) { y -> (x.from until x.to).any { abs(f.at(it, y) - bg) > INK_LEVEL } }
      val text = StringBuilder()
      val rows = cut(ink, em)
      for (r in rows) {
        if (!go()) return null
        val got = model.read(f, x, r)
        text.append(got.text)
        sure += got.sure
        parts++
      }
      if (text.isEmpty()) continue
      lines += ReadLine(text.toString(), col.from / f.scale, ink.indexOfFirst { it } / f.scale, col.to / f.scale, (ink.indexOfLast { it } + 1) / f.scale)
    }
    if (lines.isEmpty()) return null
    return ReadPage(lines, sure.average(), c.cols.size, c.ruby.size, parts)
  }

  companion object {
    /** 1枚に入れる字の数の目当て。モデルは 25 字ほどまで。 */
    const val CHARS = 16

    private const val INK_LEVEL = 60

    /** 1字の大きさ(px)。列の幅は字によって細くなるので、太いほうから1割の値を使う。 */
    internal fun charSize(cols: List<Span>): Double {
      val s = cols.map { it.size.toDouble() }.sorted()
      val at = (s.size - 1) * 0.9
      val i = at.toInt()
      return s[i] + (s[minOf(i + 1, s.size - 1)] - s[i]) * (at - i)
    }

    /** 列を、1字分より少し広く取る(細い字だけの列を、横に引き伸ばさない)。 */
    internal fun around(col: Span, em: Double, width: Int): Span {
      val c = (col.from + col.to) / 2.0
      return Span(maxOf(0, minOf(col.from - 2, (c - em * 0.55).toInt())), minOf(width, maxOf(col.to + 2, (c + em * 0.55).toInt())))
    }

    /**
     * 字のある横の筋 [ink] を、字のすき間で [CHARS] 字ほどに切る。目当ての前後 0.7 字の中で、いちばん広いすき間の真ん中で切る
     * (すき間が無ければ目当ての所)。残りが 1.5 字より短くなるなら、分けずに1枚にする。字の無い所は返さない。
     */
    internal fun cut(ink: BooleanArray, em: Double): List<Span> {
      val first = ink.indexOfFirst { it }
      if (first < 0) return emptyList()
      val from = maxOf(0, first - EDGE)
      val to = minOf(ink.size, ink.indexOfLast { it } + 1 + EDGE)
      val out = ArrayList<Span>()
      var y = from
      while (y < to) {
        val aim = y + CHARS * em
        val end = if (aim + em * 1.5 >= to) to else maxOf(y + 1, gap(ink, (aim - em * 0.7).toInt(), (aim + em * 0.7).toInt()) ?: aim.toInt())
        if ((y until end).any { ink[it] }) out += Span(y, end)
        y = end
      }
      return out
    }

    private const val EDGE = 6

    /** [from] から [to] の手前までで、いちばん長く字の無い所の真ん中。 */
    private fun gap(ink: BooleanArray, from: Int, to: Int): Int? {
      var best: Span? = null
      var start = -1
      for (y in from..to) {
        val empty = y < to && !ink[y]
        if (empty && start < 0) start = y
        if (!empty && start >= 0) {
          if (best == null || y - start > best.size) best = Span(start, y)
          start = -1
        }
      }
      return best?.let { (it.from + it.to) / 2 }
    }
  }
}
