package yomirin.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import yomirin.shell.ShareProbe.Kind

/** よみりんの画面で覆っている間に端末が言うことから、共有のしかたを見分ける。 */
class ShareProbeTest {
  private var now = 1_000L

  /** [says]: 経った時間ごとに、端末が知らせること。20 秒まで見る。 */
  private fun run(asks: Boolean = true, vararg says: Pair<Int, ShareProbe.() -> Unit>): Pair<Kind?, Int> {
    val p = ShareProbe(asks, now)
    for (t in 0..20_000 step 50) {
      says.filter { it.first == t }.forEach { it.second(p) }
      p.step(now + t)
      if (p.answer != null) return p.answer to t
    }
    return null to 20_000
  }

  private val cover: ShareProbe.() -> Unit = { covered(true) }
  private val uncover: ShareProbe.() -> Unit = { covered(false) }
  private val hidden: ShareProbe.() -> Unit = { visible(false) }
  private val seen: ShareProbe.() -> Unit = { visible(true) }
  private val ours: ShareProbe.() -> Unit = { recorded(true) }
  private val notOurs: ShareProbe.() -> Unit = { recorded(false) }

  @Test fun `覆ったら相手が見えなくなり、よみりんは録られていなければ、1つのアプリ`() {
    assertEquals(Kind.APP to 500 + ShareProbe.HOLD_MS.toInt(), run(true, 0 to seen, 450 to cover, 500 to hidden, 500 to notOurs))
  }

  @Test fun `よみりんの画面が録られていれば全体。相手が見えないという知らせが来ていても`() {
    assertEquals(Kind.WHOLE to 100, run(true, 0 to cover, 0 to seen, 100 to ours))
    assertEquals(Kind.WHOLE to 200, run(true, 0 to cover, 0 to hidden, 0 to notOurs, 200 to ours))
  }

  @Test fun `1つのアプリと決めたあとでも、よみりんが録られていると分かれば全体`() {
    val p = ShareProbe(true, 0)
    p.covered(true); p.visible(false); p.recorded(false)
    for (t in 0L..500L step 50) p.step(t)
    assertEquals(Kind.APP, p.answer)
    p.recorded(true)
    assertEquals(Kind.WHOLE, p.answer)
  }

  @Test fun `手がかりが1つでも欠けたら、1つのアプリとは言わず、時間が来たら分からないとする`() {
    val late = ShareProbe.LIMIT_MS.toInt() + 50
    assertEquals("何も来ない", Kind.UNKNOWN to late, run(true))
    assertEquals("覆えていない", Kind.UNKNOWN to late, run(true, 0 to hidden, 0 to notOurs))
    assertEquals("相手が見えたまま", Kind.UNKNOWN to late, run(true, 0 to cover, 0 to seen, 0 to notOurs))
    assertEquals("見えるかの知らせが無い", Kind.UNKNOWN to late, run(true, 0 to cover, 0 to notOurs))
    assertEquals("録られているかの答えが無い", Kind.UNKNOWN to late, run(true, 0 to cover, 0 to hidden))
    assertEquals("覆う前の答えしか無い", Kind.UNKNOWN to late, run(true, 0 to notOurs, 50 to cover, 50 to hidden))
  }

  @Test fun `覆うのをやめた・相手がまた見えたなら、初めから数え直す`() {
    assertEquals(Kind.UNKNOWN, run(true, 0 to cover, 0 to hidden, 0 to notOurs, 300 to uncover).first)
    assertEquals(Kind.UNKNOWN, run(true, 0 to cover, 0 to hidden, 0 to notOurs, 300 to seen).first)
    assertEquals(Kind.APP to 1_400, run(true, 0 to cover, 0 to hidden, 0 to notOurs, 300 to seen, 1_000 to hidden))
  }

  @Test fun `録られているかを聞けない端末では、相手が見えなくなったことだけで決める`() {
    assertEquals(Kind.APP to 400, run(false, 0 to cover, 0 to hidden))
    assertEquals(Kind.UNKNOWN, run(false, 0 to cover, 0 to seen).first)
    assertNull(ShareProbe(false, 0).answer)
  }
}
