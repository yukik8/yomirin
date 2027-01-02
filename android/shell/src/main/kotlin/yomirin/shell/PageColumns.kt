// 縦書きの本文の絵から、列とふりがなを見分け、読んだ行を列に振り分ける(#79)。Mac の PageReader.swift の、文字認識を除いた部分を
// 移したもので、式と値は Mac と同じ(PageFrames.kt の頭の注意も同じ)。文字認識は選んでいる途中なので、ここは何で読むかを知らない。
//   1. 縦の筋ごとに字の画素を数え、山を列にする。細い山は、字の少ない短い列か、ふりがな
//      (ふりがなは列の右脇、短い列は太い列から列の間隔の整数倍の所)
//   2. ふりがなは地の色で塗りつぶしてから読む
//   3. 縦長の行を、中心の入る列に振り分ける。行の無い列(読み落とし)は、隣り合うまとまりごとに切り出して読み直す
//   4. 列を読む順(右から左)に並べる

package yomirin.shell

import kotlin.math.abs
import kotlin.math.round

/** 横の範囲(px)。[to] は入れない。 */
data class Span(val from: Int, val to: Int) {
  val size: Int get() = to - from
  internal val center: Double get() = (from + to) / 2.0
}

object PageColumns {
  private const val MIN_PIXELS = 3 // 縦の筋に字の画素がこれより多ければ、字のある筋
  private const val SURE_MIN = 0.7 // これより太い山は列
  private const val COL_MAX = 1.8 // これ以上の幅の山は挿絵など(列にしない)
  private const val SHORT_MIN = 0.4 // 細い山のうち、これ以上の幅にまとまるものは短い列
  private const val RUBY_SIDE = 0.8 // ふりがなが収まる、列の右脇の幅。列の幅に対して
  private const val STUCK = 0.7 // 列との隙間が、列どうしの隙間のこれ未満なら、右脇に貼りついている
  private const val CELL = 0.6 // 升の幅(中心から左右)。列の幅に対して
  private const val JOIN = 0.3 // 升に入らない細い山どうしを、1つの短い列の破片とみなす間。列の幅に対して

  /** 字とみなす明るさの差(地の色から)。 */
  private const val INK_LEVEL = 60

  /** [median] は列の幅、[pitch] は列の間隔(どちらも真ん中の値・px)。 */
  data class Columns(val cols: List<Span>, val ruby: List<Span>, val median: Double, val pitch: Double)

  /** 文字認識の返した1行(px・左上が原点)。 */
  class Seen(val text: String, val left: Double, val top: Double, val right: Double, val bottom: Double) {
    /** 読んだ字を記録やログに出さない。 */
    override fun toString(): String = "Seen(${text.length} 字)"
  }

  class Assigned(val got: List<List<Seen>>, /** どの列にも入らなかった縦長の行の数 */ val missed: Int)

  /** 字のある縦の筋のまとまり。 */
  fun bands(f: GrayFrame, background: Int = PageFrames.background(f)): List<Span> {
    val out = ArrayList<Span>()
    var start = -1
    for (x in 0 until f.width) {
      var n = 0
      var y = 0
      while (y < f.height && n <= MIN_PIXELS) if (abs(f.at(x, y++) - background) > INK_LEVEL) n++
      if (n > MIN_PIXELS) {
        if (start < 0) start = x
      } else if (start >= 0) {
        out += Span(start, x)
        start = -1
      }
    }
    if (start >= 0) out += Span(start, f.width)
    return out
  }

  /**
   * 山を、列とふりがなに分ける。細い山は、字の少ない短い列か、ふりがなか、短い列の字が割れた破片(「い」の左右の線など)で、幅だけでは
   * 分けられないので、位置で分ける。ふりがなは、いつも自分の列の右脇にある。短い列は、太い列から列の間隔の整数倍の所(升)にある:
   *   - 太い列の升の中は、その列の字の一部。何もしない
   *   - 太い列の右脇に貼りついた山と、その続きは、ふりがな(行間が狭いと、ふりがなが隣の升に入るので、升より先に見る)
   *   - 隣から先の升の中は、短い列の字か破片。升ごとにまとめ、ある程度の幅があれば短い列
   *   - 升の外で、太い列か見つけた短い列の右脇に収まるものは、ふりがな
   *   - 残りは、近いものどうしをまとめ、幅で短い列か、捨てる(塗らない)かを決める
   */
  fun columns(bands: List<Span>): Columns {
    val widths = bands.map { it.size }.filter { it > 10 }
    if (widths.isEmpty()) return Columns(emptyList(), emptyList(), 0.0, 0.0)
    val med = median(widths.map { it.toDouble() })
    val sure = bands.filter { it.size > med * SURE_MIN && it.size < med * COL_MAX }
    val centers = sure.map { it.center }.sorted()
    val pitch = if (centers.size > 1) median(centers.zipWithNext { a, b -> b - a }) else med
    fun beside(col: Span, b: Span) = b.from >= col.to && b.to <= col.to + med * RUBY_SIDE
    val stuck = HashSet<Span>() // 太い列の右脇に貼りついた山と、その続き
    for (s in sure) {
      val side = bands.filter { beside(s, it) }
      if (side.isNotEmpty() && side.minOf { it.from } - s.to < (pitch - med) * STUCK) stuck += side
    }
    val cols = ArrayList(sure)
    val ruby = ArrayList<Span>()
    val cells = ArrayList<Pair<Double, Span>>() // 升の中心と、その中の山
    val rest = ArrayList<Span>()
    for (b in bands) {
      if (b.size > med * SURE_MIN) continue
      val near = centers.minByOrNull { abs(b.center - it) }
      val k = if (near != null && centers.size > 1) round((b.center - near) / pitch) else 0.0
      // 左の列に貼りついた続きは、右の列の升に入っていてもふりがな
      if (near != null && (k != 0.0 || b.center < near) && b in stuck) {
        ruby += b
      } else if (near != null && abs(b.center - near - k * pitch) < med * CELL) {
        if (k != 0.0) cells += near + k * pitch to b
      } else if (sure.any { beside(it, b) }) {
        ruby += b
      } else {
        rest += b
      }
    }
    fun isShort(s: Span) = s.size >= med * SHORT_MIN && s.size < med * COL_MAX

    val groups = ArrayList<Pair<Double, ArrayList<Span>>>()
    for ((slot, b) in cells.sortedWith(compareBy({ it.first }, { it.second.from }, { it.second.to }))) {
      if (groups.isNotEmpty() && slot - groups.last().first < pitch / 2) groups.last().second += b else groups += slot to arrayListOf(b)
    }
    val short = ArrayList<Span>() // 升で見つけた短い列
    val loose = ArrayList<Span>()
    for ((_, parts) in groups) {
      val whole = Span(parts.minOf { it.from }, parts.maxOf { it.to })
      if (isShort(whole)) {
        short += whole
      } else {
        loose += parts
      }
    }
    cols += short
    for (b in rest) if (short.any { beside(it, b) }) ruby += b else loose += b

    val merged = ArrayList<Span>()
    for (b in loose.sortedWith(order)) {
      val last = merged.lastOrNull()
      if (last != null && b.from - last.to < med * JOIN) merged[merged.size - 1] = Span(last.from, b.to) else merged += b
    }
    cols += merged.filter(::isShort)
    return Columns(cols.sortedWith(order), ruby.sortedWith(order), med, pitch)
  }

  private val order = compareBy<Span>({ it.from }, { it.to })

  private fun median(xs: List<Double>): Double {
    val s = xs.sorted()
    if (s.isEmpty()) return 0.0
    return if (s.size % 2 == 1) s[s.size / 2] else (s[s.size / 2 - 1] + s[s.size / 2]) / 2
  }

  /** ふりがなを地の色で塗った絵(左右に 1px 広げる)。元の絵は変えない。 */
  fun withoutRuby(f: GrayFrame, ruby: List<Span>, background: Int = PageFrames.background(f)): GrayFrame {
    val px = f.pixels.copyOf()
    for (r in ruby) {
      val from = maxOf(0, r.from - 1)
      val to = minOf(f.width, r.to + 1)
      if (from < to) for (y in 0 until f.height) px.fill(background.toByte(), y * f.width + from, y * f.width + to)
    }
    return GrayFrame(f.width, f.height, px, f.scale)
  }

  /** 縦長の行を、中心の入る列に振り分ける。 */
  fun assign(lines: List<Seen>, c: Columns): Assigned {
    val pad = 0.25 * c.median
    val got = List(c.cols.size) { ArrayList<Seen>() }
    var missed = 0
    for (l in lines) {
      if (l.bottom - l.top <= l.right - l.left) continue
      val cx = (l.left + l.right) / 2
      val i = c.cols.indexOfFirst { it.from - pad <= cx && cx <= it.to + pad }
      if (i >= 0) got[i] += l else missed++
    }
    return Assigned(got, missed)
  }

  /** 読み直す所: 行の無い列の、隣り合うまとまり(列の番号)と、切り出す横の範囲。 */
  class Reread(val cols: List<Int>, val crop: Span)

  fun rereads(got: List<List<Seen>>, c: Columns, width: Int): List<Reread> {
    val groups = ArrayList<ArrayList<Int>>()
    for (i in got.indices) {
      if (got[i].isNotEmpty()) continue
      val last = groups.lastOrNull()?.last()
      if (last != null && c.cols[i].from - c.cols[last].to < c.pitch * 1.6) groups.last() += i else groups += arrayListOf(i)
    }
    val pad = (c.median * 0.5).toInt()
    return groups.map { g -> Reread(g, Span(maxOf(0, c.cols[g.first()].from - pad), minOf(width, c.cols[g.last()].to + pad))) }
  }

  /** 読んだ1列(px・左上が原点)。 */
  class Line(val text: String, val col: Span, val top: Double, val bottom: Double) {
    override fun toString(): String = "Line(${text.length} 字)"
  }

  /** 読む順(右から左)に並べる。列の中は上から下。行の無い列は入れない。 */
  fun ordered(got: List<List<Seen>>, c: Columns): List<Line> =
    got.indices.filter { got[it].isNotEmpty() }.sortedByDescending { c.cols[it].from }.map { i ->
      val ls = got[i].sortedBy { it.top }
      Line(ls.joinToString("") { it.text }, c.cols[i], ls.minOf { it.top }, ls.maxOf { it.bottom })
    }
}
