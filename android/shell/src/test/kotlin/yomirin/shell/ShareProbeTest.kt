package yomirin.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import yomirin.shell.ShareProbe.Kind

/** 1px の印が撮った絵に出るかで、共有のしかたを見分ける。 */
class ShareProbeTest {
  private val p = ShareProbe()
  private var now = 0L
  private val painted = ArrayList<Int>()

  /** [whole]: 印が写るか。[late]: 写るまでの遅れ。[base]: その時刻の地の色。[shown]: 窓が出ているか。 */
  private fun run(whole: Boolean, late: Long = 60, maxMs: Long = 20_000, shown: (Long) -> Boolean = { true }, base: (Long) -> Int = { PAPER }): Kind? {
    val log = ArrayList<Pair<Long, Int?>>()
    val end = now + maxMs
    while (p.answer == null && now < end) {
      log += now to p.paint
      p.paint?.let { if (painted.lastOrNull() != it) painted += it }
      val seen = log.lastOrNull { it.first <= now - late }?.second
      val b = base(now)
      p.step(if (whole && seen != null) mix(b, seen) else b, shown(now), now)
      now += 50
    }
    return p.answer
  }

  /** 端末は、窓を 8 割の濃さで重ねる。 */
  private fun mix(b: Int, c: Int) = intArrayOf(16, 8, 0).fold(0) { a, s -> a or (((b shr s and 0xff) * 2 + (c shr s and 0xff) * 8 + 5) / 10 shl s) }

  @Test fun `印が写らなければ1つのアプリ。写れば全体。1枚では決めない`() {
    assertEquals(Kind.APP, run(whole = false))
    assertEquals(ShareProbe.SAME_ROUNDS, p.same)
    assertTrue("${p.spentMs} ms", p.spentMs in 1_500..4_000)
    assertNull("塗ったまま", p.paint)
  }

  @Test fun `印が写れば全体`() {
    assertEquals(Kind.WHOLE, run(whole = true))
    assertEquals(ShareProbe.SAW_ROUNDS, p.saw)
    assertNull("塗ったまま", p.paint)
  }

  @Test fun `暗い地でも明るい地でも、地の色のすぐ近くを塗る`() {
    for (c in listOf(0x000000, 0xffffff, 0x7f8081)) {
      val q = ShareProbeTest()
      assertEquals(Kind.WHOLE, q.run(whole = true) { c })
      for (x in q.painted) for (s in listOf(16, 8, 0)) assertEquals(8, kotlin.math.abs((x shr s and 0xff) - (c shr s and 0xff)))
    }
  }

  @Test fun `写るのが遅くても、全体を1つのアプリとは言わない`() {
    for (late in 0L..1_500L step 50) {
      val got = ShareProbeTest().run(whole = true, late = late)
      assertTrue("遅れ $late ms で $got", got != Kind.APP)
    }
  }

  @Test fun `途中でページが替わった回は数えず、落ち着いてから決める`() {
    assertEquals(Kind.APP, run(whole = false) { t -> if (t in 400..900) 0x202020 + (t / 50).toInt() else PAPER })
    assertTrue(p.unclear > 0)
    assertEquals(0, p.saw)
  }

  @Test fun `地の色が動き続ける・窓が出ない・撮れないなら、分からないとする`() {
    assertEquals(Kind.UNKNOWN, run(whole = false) { t -> PAPER - (t / 50 % 40).toInt() })
    assertEquals(Kind.UNKNOWN, ShareProbeTest().run(whole = false, shown = { false }))
    val q = ShareProbe()
    for (t in 0L..13_000L step 50) q.step(null, true, t)
    assertEquals(Kind.UNKNOWN, q.answer)
    assertNull(q.paint)
  }

  @Test fun `離れている間の時間は数えず、塗ったままにしない。戻ったら続ける`() {
    run(whole = false, maxMs = 400)
    assertTrue("塗っている途中でない", p.paint != null)
    repeat(3) {
      p.pause()
      assertNull(p.paint)
      now += 20_000
    }
    assertEquals(Kind.APP, run(whole = false))
  }

  private companion object {
    const val PAPER = 0xfdfaf3
  }
}
