package yomirin.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer

/** 撮ってよい間の決まり(CaptureGate)・縮め方(Shrink)・撮ったコマから出来事まで(PageWatcher)。 */
class CaptureTest {
  private var up = 0L
  private val gate = CaptureGate { up }

  private fun open(): CaptureGate.Pass {
    gate.granted()
    gate.confirmed()
    gate.reading(true)
    return gate.started()!!
  }

  @Test fun `撮るのは、許しがあり、計測中で、読書アプリが前の間だけ`() {
    gate.reading(true)
    assertNull("許しが無いのに開いた", gate.started())
    assertFalse(gate.shooting)
    gate.granted()
    assertTrue(gate.sharing)
    assertFalse("計測の前に撮った", gate.shooting)
    gate.started()
    assertFalse("1つのアプリの共有だと確かめる前に撮った", gate.shooting)
    gate.confirmed()
    assertTrue(gate.shooting)
    gate.reading(false)
    assertFalse("離れているのに撮った", gate.shooting)
    gate.reading(true)
    gate.visible(false)
    assertFalse("共有しているアプリが見えないのに撮った", gate.shooting)
    assertTrue("受け口を外すと、また見えたという知らせが来ない", gate.open)
    gate.visible(true)
    assertTrue(gate.shooting)
    assertTrue(gate.close())
    assertFalse(gate.shooting || gate.sharing)
    assertFalse("2回手放した", gate.close())
  }

  @Test fun `共有が切れたら、次の許しまで撮らない。計測が続いていても戻らない`() {
    open()
    gate.close()
    gate.reading(true)
    gate.confirmed()
    assertNull(gate.started())
    assertFalse(gate.shooting)
    gate.granted()
    gate.started()
    assertFalse("前の共有の確かめを使った", gate.shooting)
  }

  @Test fun `前の計測の印で撮った絵は、次の計測では使わない`() {
    val a = open()
    assertTrue(gate.accepts(a))
    val b = open()
    assertNotSame(a, b)
    assertFalse(gate.accepts(a))
    assertTrue(gate.accepts(b))
    gate.reading(false)
    assertFalse(gate.accepts(b))
  }

  @Test fun `読書アプリが前なのに1枚も届かなければ、ほかのアプリが選ばれたとみなす`() {
    gate.granted()
    gate.confirmed()
    up += 60_000
    assertFalse("計測の前", gate.wrong(holding = false))
    gate.started()
    assertFalse("読書アプリが前でない", gate.wrong(holding = false))
    gate.reading(true)
    assertFalse(gate.wrong(holding = false))
    up += CaptureGate.WRONG_MS - 1
    assertFalse("待つ長さに足りない", gate.wrong(holding = false))
    gate.reading(false)
    assertFalse(gate.wrong(holding = false))
    gate.reading(true)
    up += 1
    assertFalse("離れる前の待ちを足した", gate.wrong(holding = false))
    up += CaptureGate.WRONG_MS
    assertTrue(gate.wrong(holding = false))
  }

  @Test fun `絵を持ち続けたあとは、見えない間が続いても違うアプリとは言わない。次の共有では数え直す`() {
    open()
    assertFalse(gate.wrong(holding = true))
    up += CaptureGate.HELD_MS
    gate.reading(true)
    assertFalse(gate.wrong(holding = true))
    assertTrue(gate.right)
    gate.visible(false)
    up += 60_000
    assertFalse(gate.wrong(holding = false))
    open()
    assertFalse(gate.wrong(holding = false))
    up += CaptureGate.WRONG_MS
    assertTrue("前の共有の絵を数えた", gate.wrong(holding = false))
  }

  @Test fun `前のアプリを読み直すまでは、絵を持ち続けても、始めた読書アプリの共有だと決めない`() {
    open()
    assertFalse(gate.wrong(holding = true))
    up += CaptureGate.HELD_MS - 1
    gate.reading(true)
    up += 60_000
    assertFalse(gate.wrong(holding = true))
    assertFalse("絵を持った直後の答えで決めた", gate.right)
    gate.reading(true)
    gate.visible(false) // 見回りの間に、見えなくなってまた見えた
    gate.visible(true)
    assertFalse(gate.wrong(holding = true))
    assertFalse("見えなくなる前から持っていたことにした", gate.right)
    up += CaptureGate.HELD_MS
    gate.reading(true)
    gate.wrong(holding = true)
    assertTrue(gate.right)
  }

  @Test fun `大きさが替わったら、初めの1枚から待ち直す`() {
    open()
    assertFalse(gate.wrong(holding = false))
    up += CaptureGate.WRONG_MS - 400
    assertFalse(gate.wrong(holding = true))
    up += 400
    gate.resized()
    assertFalse("大きさが替わっただけで、正しいアプリを手放した", gate.wrong(holding = false))
    up += CaptureGate.WRONG_MS
    assertTrue(gate.wrong(holding = false))
  }

  @Test fun `「見えない」という知らせより先に1枚届いても、違うアプリだと気づく`() {
    open()
    assertFalse(gate.wrong(holding = true))
    up += 50
    gate.visible(false)
    assertFalse(gate.wrong(holding = false))
    up += CaptureGate.WRONG_MS
    assertTrue(gate.wrong(holding = false))
  }

  @Test fun `許しをもらっても計測が始まらなければ、手放す`() {
    gate.granted()
    up += CaptureGate.START_MS
    assertFalse(gate.overdue())
    up += 1
    assertTrue(gate.overdue())
    gate.started()
    assertFalse("始まったあとは関係ない", gate.overdue())
  }

  @Test fun `新しく許しをもらったら、前の「見えていない」は忘れる`() {
    open()
    gate.visible(false)
    open()
    assertTrue(gate.shooting)
  }

  /** 1画素4バイト・行の終わりに余りのある絵。色は (x, y) から。 */
  private fun picture(w: Int, h: Int, pad: Int = 0, color: (Int, Int) -> Triple<Int, Int, Int>): ByteBuffer {
    val b = ByteBuffer.allocateDirect((w * 4 + pad) * h)
    for (y in 0 until h) for (x in 0 until w) {
      val (r, g, bl) = color(x, y)
      val at = y * (w * 4 + pad) + x * 4
      b.put(at, r.toByte()).put(at + 1, g.toByte()).put(at + 2, bl.toByte()).put(at + 3, -1)
    }
    return b
  }

  private fun gray(v: Int) = Triple(v, v, v)

  @Test fun `縮める- 1px に入る画素を平均し、行の余りは読まない`() {
    val b = picture(8, 4, pad = 12) { x, _ -> gray(if (x < 4) (if (x % 2 == 0) 0 else 200) else 250) }
    val f = Shrink.gray(b, 8, 4, 4, 44, density = 2.0)!!
    assertEquals(2 to 1, f.width to f.height)
    assertEquals(listOf(100, 250), listOf(f.at(0, 0), f.at(1, 0)))
    assertEquals(0.5, f.scale, 0.0)
    assertEquals("読む位置を動かした", 0, b.position())
  }

  @Test fun `縮める- 途中で離れたら、残りは見ずにやめる`() {
    var rows = 0
    assertNull(Shrink.gray(picture(8, 400) { _, _ -> gray(9) }, 8, 400, 4, 32, 2.0) { ++rows < 3 })
    assertEquals(3, rows)
  }

  @Test fun `縮める- 色は明るさに直す。半端な倍率でも、大きさは切り捨て、全部の画素を1回ずつ使う`() {
    val red = Shrink.gray(picture(4, 4) { _, _ -> Triple(255, 0, 0) }, 4, 4, 4, 16, 2.0)!!
    assertEquals(76, red.at(0, 0))
    val phone = Shrink.gray(picture(1080, 24) { _, _ -> gray(77) }, 1080, 24, 4, 4320, 2.625)!!
    assertEquals(205 to 4, phone.width to phone.height)
    assertTrue(phone.pixels.all { it.toInt() == 77 })
  }

  @Test fun `電話の細かさの絵を縮めても、本文の枠は dp で合う`() {
    val k = 2.625
    // 幅 412dp × 高さ 800dp に、縦の列を 10 本(幅 16dp・間 12dp・上 100dp から下 700dp)
    val w = (412 * k).toInt()
    val h = (800 * k).toInt()
    val b = picture(w, h) { x, y ->
      val dx = x / k - 60
      gray(if (y / k in 100.0..700.0 && dx in 0.0..268.0 && dx % 28 < 16 && (y / k).toInt() % 18 < 15) 40 else 250)
    }
    val r = PageFrames.textRect(Shrink.gray(b, w, h, 4, w * 4, k)!!, BodyInsets(60.0, 40.0))!!
    assertTrue("$r", r.vertical && r.sure)
    for ((want, got) in listOf(60.0 to r.left, 100.0 to r.top, 328.0 to r.right, 699.0 to r.bottom)) assertEquals(want, got, 2.0)
  }

  private val seen = ArrayList<List<PageTracker.Event>>()
  private val watcher = PageWatcher(gate, BodyInsets(0.0, 0.0)) { _, e -> seen += e }

  /** 縦の列が並ぶページ。[n] で字が替わる。 */
  private fun page(n: Int): GrayFrame {
    val px = ByteArray(200 * 160) { 250.toByte() }
    for (c in 0 until 10) for (y in 20 until 140) for (x in 0 until 6) if ((x * 7 + y * 5 + c + n * 11) % 3 == 0) px[y * 200 + 150 - c * 10 + x] = 30
    return GrayFrame(200, 160, px, 0.5)
  }

  /** [read]: 見回りの間に、始めた読書アプリが前だと読み直しているか。 */
  private fun show(p: CaptureGate.Pass, n: Int, times: Int = 2, read: Boolean = true) = repeat(times) {
    if (read && gate.open) gate.reading(true)
    gate.wrong(holding = gate.shooting)
    watcher.step(p, page(n), up)
    up += PageWatcher.INTERVAL_MS
  }

  private fun turns() = seen.flatten().count { it == PageTracker.Event.Turn }
  private fun pages() = seen.flatten().count { it is PageTracker.Event.Page }

  @Test fun `めくりとページを知らせる。離れている間と、そこで替わったページは数えない`() {
    val p = open()
    show(p, 0, 7)
    assertEquals(0 to 1, turns() to pages())
    show(p, 1)
    show(p, 2)
    assertEquals(2 to 3, turns() to pages())
    gate.reading(false)
    show(p, 3, 4)
    assertEquals("離れている間に知らせた", 3, pages())
    gate.reading(true)
    show(p, 4, 7)
    assertEquals(2 to 4, turns() to pages())
  }

  @Test fun `始めた読書アプリの共有だと決まるまで、見つけたことを渡さない`() {
    val p = open()
    show(p, 0, 7, read = false) // ほかのアプリへ移ったが、離れたとまだ分かっていない
    assertEquals("決まる前に渡した", 0, seen.size)
    gate.reading(false)
    show(p, 0, 1)
    gate.reading(true)
    show(p, 1, 2)
    assertEquals(0, seen.size)
    show(p, 1, 5)
    assertEquals("決まる前に見つけたものが混ざった", 0 to 1, turns() to pages())
  }

  @Test fun `決まる前に見つけたページは、決まったら渡す`() {
    val p = open()
    show(p, 0, 2)
    assertEquals(0, seen.size)
    show(p, 0, 5)
    assertEquals(0 to 1, turns() to pages())
  }

  @Test fun `次の計測は、前の計測のページと比べない`() {
    show(open(), 0, 7)
    val b = open()
    show(b, 1, 7)
    assertEquals(0 to 2, turns() to pages())
    watcher.stop()
    gate.close()
    show(b, 2, 4)
    assertEquals(2, pages())
  }
}
