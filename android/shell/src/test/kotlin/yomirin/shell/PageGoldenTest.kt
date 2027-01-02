package yomirin.shell

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/**
 * めくり・本文の枠・列の見つけ方が、Mac と同じ答えになるか。表(tests/fixtures/pages)の答えは Mac を動かして作ったもので、
 * ここでは作り直さない(作り方は mac/YomirinKit/Tests の PageGoldenTests.swift)。絵は作りもので、本物の本の絵も字も入っていない。
 */
class PageGoldenTest {
  private val dir = File(System.getProperty("yomirin.fixtures"), "pages")
  private val cases = JSONObject(File(dir, "cases.json").readText())
  private val answers = JSONObject(File(dir, "answers.json").readText())
  private val frames = cases.getJSONObject("images").let { all -> all.keySet().associateWith { draw(all.getJSONObject(it)) } }
  private val insets = cases.getJSONArray("insets").arrays().map { BodyInsets(it.getDouble(0), it.getDouble(1)) }

  @Test fun `絵ごとの、地の色・本文の枠・列とふりがな`() {
    val want = answers.getJSONObject("images")
    assertEquals(want.keySet(), frames.keys)
    for ((name, f) in frames) {
      val bands = PageColumns.bands(f)
      val got = listOf("hash ${hash(f)}", "地 ${PageFrames.background(f)}") + insets.map { show(PageFrames.textRect(f, it)) } +
        listOf("山 ${show(bands)}", show(PageColumns.columns(bands)))
      assertEquals("絵 $name", want.getJSONArray(name).toList(), got)
    }
  }

  @Test fun `2枚の変わり方と、新しいページか`() {
    val got = cases.getJSONArray("pairs").arrays().map { p ->
      val a = frames.getValue(p.getString(0))
      val b = frames.getValue(p.getString(1))
      "${p.getString(0)} → ${p.getString(1)}: " + insets.first().let { i ->
        val pages = listOf(null, true, false).joinToString("") { if (PageFrames.isPage(b, i, it, PageFrames.background(a), a)) "1" else "0" }
        "${n(PageFrames.change(a, b, i) * 1000)} ${if (PageFrames.replaced(a, b, i)) "替" else "-"} ${if (PageFrames.samePage(a, b, i)) "同" else "-"} $pages${if (PageFrames.touched(a, b, i)) " 触" else ""}${if (PageFrames.isDimmed(b, null, PageFrames.background(a), i, top = false) == true) " 暗" else ""}"
      }
    }
    assertEquals(answers.getJSONArray("pairs").toList(), got)
  }

  @Test fun `前のページの端と比べて、暗く覆われているか・上の帯が違うか`() {
    val i = insets.first()
    val got = cases.getJSONArray("covers").arrays().map { p ->
      val a = frames.getValue(p.getString(0))
      val b = frames.getValue(p.getString(1))
      val d = listOf(false, true).map { top -> PageFrames.isDimmed(b, a, PageFrames.background(a), i, top)?.let { if (it) "暗" else "明" } ?: "-" }
      "${p.getString(0)} → ${p.getString(1)}: 左右 ${d[0]} 上も ${d[1]} 帯 ${if (PageFrames.topChanged(a, b, i)) "違" else "同"}"
    }
    assertEquals(answers.getJSONArray("covers").toList(), got)
  }

  @Test fun `コマを順に渡したときの、枠・めくり・ページ`() {
    val runs = cases.getJSONArray("runs")
    assertEquals(answers.getJSONArray("runs").length(), runs.length())
    for (i in 0 until runs.length()) {
      val r = runs.getJSONObject(i)
      val t = r.getJSONArray("insets").let { PageTracker(BodyInsets(it.getDouble(0), it.getDouble(1))) }
      val got = r.getJSONArray("steps").map { s ->
        var out = ""
        if (s is JSONArray) {
          val frame = if (s.isNull(1)) null else frames.getValue(s.getString(1))
          out = t.feed(frame, s.getLong(0)).joinToString(", ", transform = ::show)
        } else {
          when (s) {
            "lost" -> t.lost()
            "hold" -> t.hold()
            "forget" -> t.forget()
            "confirm" -> out = if (t.confirm(t.pageFrame)) "替" else "同"
            "redecide" -> t.redecide()
            "placeAdvanced" -> t.placeAdvanced()
            "dimmed" -> out = t.dimmed?.let { if (it) "暗" else "明" } ?: "-"
            "atEnd" -> t.atEnd = true
            "notAtEnd" -> t.atEnd = false
            "wasList same gone", "wasList same still", "wasList moved gone" ->
              out = if (t.wasList(t.pageFrame, samePlace = " same" in s as String, still = s.endsWith(" still"))) "一覧" else "めくり"
            "readAgain" -> t.readAgain()
            "retry" -> out = if (t.retry()) "もう一度" else "やめる"
            else -> error("知らない手: $s")
          }
        }
        out + (if (t.moving) " ~" else "") + when (t.vertical) { true -> " v"; false -> " h"; null -> "" }
      }
      assertEquals("流れ $i", answers.getJSONArray("runs").getJSONArray(i).toList(), got)
    }
  }

  @Test fun `山を、列とふりがなに分ける`() {
    val got = cases.getJSONArray("bands").arrays().map { bands -> show(PageColumns.columns(bands.arrays().map { Span(it.getInt(0), it.getInt(1)) })) }
    assertEquals(answers.getJSONArray("bands").toList(), got)
  }

  private fun JSONArray.arrays() = map { it as JSONArray }

  private fun n(v: Double) = Math.round(v * 1000).toString()
  private fun show(r: TextRect?) =
    if (r == null) "-" else listOf(n(r.left), n(r.top), n(r.right), n(r.bottom), if (r.vertical) "v" else "h", if (r.sure) "!" else "?").joinToString(" ")
  private fun show(b: List<Span>) = b.joinToString(" ") { "${it.from}-${it.to}" }
  private fun show(c: PageColumns.Columns) = "列 ${show(c.cols)} ふ ${show(c.ruby)} 幅 ${n(c.median)} 間 ${n(c.pitch)}"
  private fun show(e: PageTracker.Event) = when (e) {
    is PageTracker.Event.Text -> "枠 ${show(e.rect)}"
    PageTracker.Event.Turn -> "めくり"
    is PageTracker.Event.Page -> "ページ ${show(e.rect)}"
    is PageTracker.Event.Other -> if (e.sideways) "ほか 横" else "ほか"
  }

  private fun hash(f: GrayFrame): String {
    var h = 2_166_136_261u
    for (p in f.pixels) h = (h xor p.toUByte().toUInt()) * 16_777_619u
    return h.toString()
  }

  /** でたらめな数(どちらの言葉でも同じ並びになるよう、自分で作る)。 */
  private class Dice(seed: Int) {
    private var s = seed.toUInt()
    fun roll(n: Int): Int {
      s = s * 1_664_525u + 1_013_904_223u
      return (s shr 16).toInt() % n
    }
  }

  /** PageGoldenTests.swift の draw と同じ絵を描く(同じかは hash で見る)。 */
  private fun draw(c: JSONObject): GrayFrame {
    val w = c.getInt("w")
    val h = c.getInt("h")
    val bg = c.getInt("bg").toByte()
    val px = ByteArray(w * h) { bg }

    fun fill(x: Int, y: Int, fw: Int, fh: Int, v: Int) {
      for (yy in maxOf(0, y) until minOf(h, y + fh)) for (xx in maxOf(0, x) until minOf(w, x + fw)) px[yy * w + xx] = v.toByte()
    }

    // 字の形をした線の集まり(1割は空き、1割は句読点の大きさ)
    fun glyph(x: Int, y: Int, size: Int, ink: Int, vertical: Boolean, d: Dice) {
      val kind = d.roll(10)
      val box = size - maxOf(1, size / 10)
      val thick = maxOf(1, size / 9)
      if (kind == 0) return
      if (kind == 1) return fill(if (vertical) x + box * 2 / 3 else x, if (vertical) y else y + box * 2 / 3, maxOf(1, box / 4), maxOf(1, box / 4), ink)
      for (i in 0 until 3 + d.roll(4)) {
        val at = d.roll(maxOf(1, box - thick + 1))
        val from = d.roll(maxOf(1, box / 3))
        val shade = ink + d.roll(30)
        if ((i + kind) % 2 == 0) fill(x + from, y + at, box - from, thick, shade) else fill(x + at, y + from, thick, box - from, shade)
      }
    }

    for (op in c.getJSONArray("ops").arrays()) {
      val a = (1 until op.length()).map { op.getInt(it) }
      when (val kind = op.getString(0)) {
        "rect" -> fill(a[0], a[1], a[2], a[3], a[4])
        "grid" -> for (j in 0 until a[7]) for (i in 0 until a[6]) fill(a[0] + i * a[4], a[1] + j * a[5], a[2], a[3], a[8]) // [x, y, 幅, 高さ, 横の間隔, 縦の間隔, 列, 行, 明るさ]
        "v", "h" -> { // [向き, x, y, 字の大きさ, 間隔, 本数, 字数, 最後の1本の字数, 種, 明るさ, ふりがなの割合(%)]
          val vertical = kind == "v"
          val d = Dice(a[7])
          for (i in 0 until a[4]) for (j in 0 until if (i == a[4] - 1) a[6] else a[5]) {
            val x = if (vertical) a[0] - i * a[3] else a[0] + j * a[2]
            val y = if (vertical) a[1] + j * a[2] else a[1] + i * a[3]
            glyph(x, y, a[2], a[8], vertical, d)
            if (a[9] > 0 && d.roll(100) < a[9]) for (k in 0 until 2) glyph(x + a[2] + 1, y + k * a[2] / 2, a[2] / 3, a[8], vertical, d)
          }
        }
        "mark" -> for (y in a[1] until minOf(h, a[1] + a[3])) for (x in a[0] until minOf(w, a[0] + a[2])) if (px[y * w + x] == bg) px[y * w + x] = a[4].toByte()
        "map" -> for (i in px.indices) if (px[i] == a[0].toByte()) px[i] = a[1].toByte()
        "noise" -> {
          val d = Dice(a[1])
          for (i in px.indices) px[i] = ((px[i].toInt() and 0xff) + d.roll(a[0] * 2 + 1) - a[0]).coerceIn(0, 255).toByte()
        }
        else -> error("知らない描き方: $kind")
      }
    }
    return GrayFrame(w, h, px, c.getDouble("scale"))
  }
}
