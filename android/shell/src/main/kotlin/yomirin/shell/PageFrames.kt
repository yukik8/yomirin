// 撮った小さな灰色のコマから、本文の枠と「字が替わったか」を見る(#79)。Mac の PageWatcher.swift の PageFrames を移したもので、
// 式と値は Mac と同じ。同じ画像で同じ答えになるかは、Mac を動かして作った表(tests/fixtures/pages/)で確かめている。
// Mac の式を変えたら、表を作り直してここも直す(mac/YomirinKit/Tests の PageGoldenTests が、表とのずれを見つける)。
//
// 画像を受け取って答えを返すだけで、撮り方も端末の画面も知らない。絵は受け取った間だけメモリに持ち、どこにも書かない(約束 11)。
// 長さの単位は、Mac の pt にあたる dp。

package yomirin.shell

import kotlin.math.abs
import kotlin.math.ceil

/** 灰色の小さなコマ。1px = 1/[scale] dp。[pixels] は左上から横に並べた明るさ(0〜255)。渡したあとに書き換えない。 */
class GrayFrame(val width: Int, val height: Int, internal val pixels: ByteArray, val scale: Double) {
  init {
    require(width > 0 && height > 0 && pixels.size == width * height) { "大きさが合わない" }
  }

  internal fun at(x: Int, y: Int): Int = pixels[y * width + x].toInt() and 0xff

  internal fun sameSize(o: GrayFrame) = width == o.width && height == o.height

  /** 絵の中身を記録やログに出さない。 */
  override fun toString(): String = "GrayFrame(${width}x$height)"
}

/** 本文の枠(画面の左上からの dp)。重ねる窓の CSS の px と同じ。 */
data class TextRect(
  val left: Double,
  val top: Double,
  val right: Double,
  val bottom: Double,
  val vertical: Boolean,
  /** 書き方を字の並びから決められたか(1列・1行だけのページでは決められない)。 */
  val sure: Boolean = true,
) {
  /** 前の枠とほとんど同じか(4dp 以内)。 */
  internal fun near(o: TextRect?): Boolean =
    o != null && o.vertical == vertical && abs(left - o.left) <= 4 && abs(top - o.top) <= 4 && abs(right - o.right) <= 4 && abs(bottom - o.bottom) <= 4
}

/** 本文を探す範囲から外す、上と下の帯(dp)。 */
class BodyInsets(val top: Double, val bottom: Double)

object PageFrames {
  /** 本のページとみなす地の明るさの違い(0〜255)。読み終えた画面は白い地を 128 ほどに暗くする(Mac の Kindle で見た)。 */
  internal const val BACKGROUND_SHIFT = 40

  /** 字が替わったとみなす、前のコマの字の画素のうち明るさの替わった割合。 */
  private const val REPLACED_SHARE = 0.4

  /** 字があるとみなす画素の数(1dp を 0.5px で見て、本文の字1つの半分ほど)。 */
  internal const val FEW_INK = 20

  /** 画素が「はっきり変わった」とみなす明るさの差(0〜255)。 */
  private const val CHANGE_LEVEL = 24

  /** 字(地の色とはっきり違う)とみなす明るさの差。 */
  private const val INK_LEVEL = 60

  /**
   * 落ち着いたコマが、新しい本のページか。本の書き方([vertical])と違う向きの字の画面(ページの一覧)・地の明るさが本と違う画面
   * (読み終えた画面)と、前に読ませたページと同じコマ(そこから戻った)は、ページにしない。字の見つからない画面(挿絵だけの
   * ページなど)はページにする。
   */
  fun isPage(frame: GrayFrame, insets: BodyInsets, vertical: Boolean?, background: Int? = null, last: GrayFrame?): Boolean {
    if (samePage(last, frame, insets)) return false
    // 地の明るさが本と違う(読み終えた画面は本を暗く覆う。後ろの字が透けて、向きでは分からない)
    if (background != null && abs(background(frame) - background) > BACKGROUND_SHIFT) return false
    if (vertical != null) textRect(frame, insets)?.let { if (it.sure && it.vertical != vertical) return false }
    return true
  }

  /** 2つのコマが同じページか(大きさが同じで、本文の所がほとんど変わっていない)。 */
  fun samePage(a: GrayFrame?, b: GrayFrame, insets: BodyInsets): Boolean =
    a != null && a.sameSize(b) && change(a, b, insets) < TurnDetector.SETTLED && !replaced(a, b, insets)

  /**
   * 前のコマにあった字が、別の字に替わったか(または消えたか)。字の少ないページのめくりは、本文の範囲に対する割合では小さすぎて
   * 分からないので、あった字に対する割合で見る。字の上に色が付いた(選んだ)・字が足された、では替わらない。
   * 前のコマに字が無ければ、字が現れたか。
   */
  fun replaced(a: GrayFrame, b: GrayFrame, insets: BodyInsets): Boolean {
    if (!a.sameSize(b) || a.pixels.contentEquals(b.pixels)) return false
    val ys = rows(a, insets)
    if (ys.isEmpty()) return false
    val from = ys.first * a.width
    val to = (ys.last + 1) * a.width
    val bgA = usual(a, from, to)
    val bgB = usual(b, from, to)
    // 地の明るさが替わったら(暗い表紙 → 白いページ)、前の字と同じ明るさの地は、字が残ったのではない
    val flipped = abs(bgA - bgB) > BACKGROUND_SHIFT
    var old = 0
    var altered = 0
    var new = 0
    for (i in from until to) {
      val x = a.pixels[i].toInt() and 0xff
      val y = b.pixels[i].toInt() and 0xff
      if (abs(x - bgA) > INK_LEVEL) {
        old++
        if (abs(x - y) > CHANGE_LEVEL || (flipped && abs(y - bgB) <= INK_LEVEL)) altered++
      }
      if (abs(y - bgB) > INK_LEVEL) new++
    }
    if (old < FEW_INK) return new >= FEW_INK
    return altered.toDouble() >= old.toDouble() * REPLACED_SHARE
  }

  /** 本文の範囲の字の画素の数(白いページなら FEW_INK より少ない)。 */
  internal fun ink(f: GrayFrame, insets: BodyInsets): Int {
    val ys = rows(f, insets)
    if (ys.isEmpty()) return 0
    val from = ys.first * f.width
    val to = (ys.last + 1) * f.width
    val bg = usual(f, from, to)
    return (from until to).count { abs((f.pixels[it].toInt() and 0xff) - bg) > INK_LEVEL }
  }

  /**
   * 字が少しでも入れ替わったか(消えた字と現れた字が、どちらも 4px 以上)。濃い色で選んだ・線を引いた・印や棒が付いただけなら、
   * 現れるだけで消えないので、替わらない。
   */
  internal fun touched(a: GrayFrame, b: GrayFrame, insets: BodyInsets): Boolean {
    if (!a.sameSize(b)) return false
    val ys = rows(a, insets)
    if (ys.isEmpty()) return false
    val from = ys.first * a.width
    val to = (ys.last + 1) * a.width
    val bgA = usual(a, from, to)
    val bgB = usual(b, from, to)
    var gone = 0
    var came = 0
    for (i in from until to) {
      val x = a.pixels[i].toInt() and 0xff
      val y = b.pixels[i].toInt() and 0xff
      if (abs(x - y) <= INK_LEVEL) continue
      val was = abs(x - bgA) > INK_LEVEL
      val now = abs(y - bgB) > INK_LEVEL
      if (was && !now) gone++
      if (!was && now) came++
    }
    return gone >= 4 && came >= 4
  }

  /** 窓の端の、いちばん多い明るさ(同じ数なら暗いほう)と、その割合。 */
  private class Edge(val level: Int, val share: Double)

  /** 左の端・右の端・上の帯(本文の範囲より上)。 */
  private fun edges(f: GrayFrame, insets: BodyInsets): List<Edge>? {
    val ys = rows(f, insets)
    val edge = maxOf(2, f.width / 50)
    val band = (ys.first / 3) until (ys.first * 3 / 4)
    if (ys.isEmpty() || band.isEmpty() || f.width <= edge * 4) return null
    fun most(xs: IntRange, ys: IntRange): Edge {
      val hist = IntArray(256)
      for (y in ys) for (x in xs) hist[f.at(x, y)]++
      var level = 0
      for (v in 1..255) if (hist[v] > hist[level]) level = v
      return Edge(level, hist[level].toDouble() / (xs.count() * ys.count()).toDouble())
    }
    return listOf(most(1..edge, ys), most((f.width - 1 - edge)..(f.width - 2), ys), most(1..(f.width - 2), band))
  }

  /**
   * 本のページを半分ほどの暗さにして覆った画面か(Mac の Kindle の読み終えた画面。白い地 255 が 128)。真ん中には大きな札が重なるので、
   * 画面の端で見る。前に確かめたページ([page])の端と比べるので、もともと端が灰色のページとは取り違えない(大きさの違うページとは
   * 比べず、本の地の明るさ [book] と比べる)。端が1色でなければ違う。前の端がもともと暗ければ、覆われたかは決められないので null
   * (覆えば必ず暗くなるので、はっきり暗くなっていなければ違う)。[top]: 上の帯も暗くなっていることまで求める。
   */
  internal fun isDimmed(f: GrayFrame, page: GrayFrame?, book: Int, insets: BodyInsets, top: Boolean): Boolean? {
    val now = edges(f, insets) ?: return false
    val was = page?.takeIf { it.sameSize(f) }?.let { edges(it, insets) }
    var out: Boolean? = true
    for (i in 0 until if (top) 3 else 2) {
      val before = was?.get(i)?.level ?: book
      if (before < 90) {
        if (now[i].level.toDouble() > before.toDouble() * 0.65 + 2) out = false else if (out == true) out = null
      } else if (now[i].share < 0.8 || now[i].level.toDouble() / before.toDouble() !in 0.35..0.65) {
        out = false
      }
    }
    return out
  }

  /** 上の帯の明るさが違うか(Mac の Kindle の一覧では、書名の帯が暗い道具の帯に替わる)。 */
  internal fun topChanged(a: GrayFrame, b: GrayFrame, insets: BodyInsets): Boolean {
    val was = edges(a, insets) ?: return false
    val now = edges(b, insets) ?: return false
    return abs(was[2].level - now[2].level) > BACKGROUND_SHIFT
  }

  /** 地の色(コマ全体でいちばん多い明るさ。同じ数なら暗いほう)。 */
  fun background(f: GrayFrame): Int = usual(f, 0, f.pixels.size)

  private fun usual(f: GrayFrame, from: Int, to: Int): Int {
    val hist = IntArray(256)
    for (i in from until to) hist[f.pixels[i].toInt() and 0xff]++
    var best = 0
    for (v in 1..255) if (hist[v] > hist[best]) best = v
    return best
  }

  /** 本文を探す行の範囲(px)。 */
  internal fun rows(f: GrayFrame, insets: BodyInsets): IntRange {
    val y0 = ceil(insets.top * f.scale).toInt().coerceIn(0, f.height)
    val y1 = maxOf(y0, minOf(f.height, f.height - ceil(insets.bottom * f.scale).toInt()))
    return y0 until y1
  }

  /** 2つのコマの、本文の範囲で、はっきり変わった画素の割合(0〜1)。大きさが違えば 1。 */
  fun change(a: GrayFrame, b: GrayFrame, insets: BodyInsets): Double {
    if (!a.sameSize(b)) return 1.0
    val ys = rows(a, insets)
    if (ys.isEmpty()) return 0.0
    var n = 0
    for (i in ys.first * a.width until (ys.last + 1) * a.width) {
      if (abs((a.pixels[i].toInt() and 0xff) - (b.pixels[i].toInt() and 0xff)) > CHANGE_LEVEL) n++
    }
    return n.toDouble() / (ys.count() * a.width).toDouble()
  }

  /** 本文の枠(dp)。字が見つからなければ null。 */
  fun textRect(f: GrayFrame, insets: BodyInsets): TextRect? {
    val ys = rows(f, insets)
    if (ys.isEmpty()) return null
    val bg = usual(f, ys.first * f.width, (ys.last + 1) * f.width)
    val rowInk = IntArray(f.height)
    for (y in ys) for (x in 0 until f.width) if (abs(f.at(x, y) - bg) > INK_LEVEL) rowInk[y]++
    // 幅いっぱいの帯(ツールバーが、上下の帯の外まで出てくる)は字ではない
    val bar = f.width * 19 / 20
    for (y in ys) if (rowInk[y] >= bar) rowInk[y] = 0
    val cols = IntArray(f.width)
    for (y in ys) if (rowInk[y] > 0) for (x in 0 until f.width) if (abs(f.at(x, y) - bg) > INK_LEVEL) cols[x]++
    // 縁の線や小さな印を拾わないよう、字の画素が 2 つ以上ある列・行だけを数える
    val x0 = cols.indexOfFirst { it >= 2 }
    val x1 = cols.indexOfLast { it >= 2 }
    val y0 = rowInk.indexOfFirst { it >= 2 }
    val y1 = rowInk.indexOfLast { it >= 2 }
    if (x0 < 0 || y0 < 0 || x1 <= x0 || y1 <= y0) return null
    // 縦書きか: 列の間の広いすき間(3px 以上)が、行の間の広いすき間より多い
    val betweenCols = gaps(cols, x0, x1)
    val betweenRows = gaps(rowInk, y0, y1)
    // 列か行が少ないと、句読点や単語の間の空きのほうが多くなるので、数では言い切れない。そのときは、間隔のそろった並び
    // (行や列の間は、字の間より広い)がどちらか一方にだけあるかを見る。無ければ言い切らず、本の書き方に従う(PageTracker)。
    // 本の書き方がまだ分からなければ、並びらしいほう、少ないほう、形の順で仮に決める
    val fewCols = isFew(cols, f.width)
    val fewRows = isFew(rowInk, f.height)
    val more = betweenCols > betweenRows
    var sure = (betweenCols != 0 || betweenRows != 0) && !(if (more) fewRows else fewCols)
    var vertical = more
    if (!sure) {
      val c = spacing(cols)
      val r = spacing(rowInk)
      val inCols = lines(c, r)
      val inRows = lines(r, c)
      sure = (inCols >= 4) != (inRows >= 4)
      vertical = when {
        sure -> inCols >= 4
        (inCols >= 2) != (inRows >= 2) -> inCols >= 2
        fewCols != fewRows -> fewCols
        else -> y1 - y0 > x1 - x0
      }
    }
    return TextRect(x0 / f.scale, y0 / f.scale, (x1 + 1) / f.scale, (y1 + 1) / f.scale, vertical, sure)
  }

  /**
   * 列(行)が数えるほどしか無いか: 字のまとまりが 5 つ以下で、どれも字の幅ほど(画面の 1/8 まで)しかない。
   * 本文が並ぶ向きのまとまりは画面いっぱいに伸びるので、これには入らない。
   */
  private fun isFew(profile: IntArray, axis: Int): Boolean {
    val widths = ArrayList<Int>()
    var start = -1
    var last = 0
    for (i in profile.indices) {
      if (profile[i] <= 0) continue
      if (start >= 0 && i - last > 3) {
        widths += last - start + 1
        start = i
      }
      if (start < 0) start = i
      last = i
    }
    if (start >= 0) widths += last - start + 1
    return widths.size <= 5 && widths.all { it * 8 <= axis }
  }

  /** まとまりの並び: 数・太さ・間・間隔(どれも真ん中の値)と、間隔がそろっているか。 */
  private class Spacing(val count: Int, val thick: Int, val space: Int, val pitch: Int, val even: Boolean)

  /** 1つだけなら、間隔は太さ。 */
  private fun spacing(profile: IntArray): Spacing {
    val starts = ArrayList<Int>()
    val ends = ArrayList<Int>()
    for (i in profile.indices) {
      if (profile[i] <= 0) continue
      if (ends.isNotEmpty() && i == ends.last() + 1) {
        ends[ends.lastIndex] = i
      } else {
        starts += i
        ends += i
      }
    }
    if (starts.isEmpty()) return Spacing(0, 0, 0, 0, false)
    val thick = starts.indices.map { ends[it] - starts[it] + 1 }.sorted()[starts.size / 2]
    if (starts.size < 2) return Spacing(1, thick, 0, thick, false)
    val space = (1 until starts.size).map { starts[it] - ends[it - 1] - 1 }.sorted()[(starts.size - 1) / 2]
    val pitches = (1 until starts.size).map { starts[it] - starts[it - 1] }
    val usual = pitches.sorted()[pitches.size / 2]
    val even = pitches.count { abs(it - usual) * 5 <= usual } * 3 >= pitches.size * 2
    return Spacing(starts.size, thick, space, usual, even)
  }

  /**
   * 行(列)らしく並んだまとまりの数。間隔がそろい、間が太さの 1/3 より広く、字の送りとは言えないとき。行でなければ 0。
   * 字の送りと見るのは、反対側([b])が1行だけで、間隔がその太さ(字の大きさ)とほとんど同じか、反対側も行らしく並んでいて、
   * 間隔がそれよりはっきり広くはないとき。
   */
  private fun lines(a: Spacing, b: Spacing): Int {
    if (a.count < 2 || !a.even || a.space * 3 <= a.thick) return 0
    val wider = a.pitch * 20 >= b.pitch * 27
    if (b.count == 1) return if (wider || b.thick > a.pitch * 2) a.count else 0 // 太い1つは、字の位置がそろわない行の重なり
    return if (wider || !b.even || b.space * 3 <= b.thick) a.count else 0
  }

  /** [from]〜[to] の中で、字の無い所が 3 つ以上続く所の数。 */
  private fun gaps(profile: IntArray, from: Int, to: Int): Int {
    var n = 0
    var run = 0
    for (i in from..to) {
      if (profile[i] == 0) {
        run++
      } else {
        if (run >= 3) n++
        run = 0
      }
    }
    return n
  }
}
