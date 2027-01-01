package yomirin.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OverlayGateTest {
  private var t = 0L
  private val card = Box(50, 1000, 400, 1300)
  private val all = Box(0, 0, 1080, 2400)
  private fun gate() = OverlayGate(0.8f) { t }.apply {
    attach("a"); front(true); resized(1080, 2400); text(1080, 2400)
  }

  @Test fun `本文の枠が来るまで・読書アプリが前でない間は出さない`() {
    val g = OverlayGate(0.8f) { t }
    assertFalse(g.visible)
    g.attach("a"); g.front(true); g.resized(1080, 2400)
    assertFalse(g.visible)
    assertEquals(0f, g.alpha)
    g.text(1080, 2400)
    assertTrue(g.visible)
    g.hits("a", listOf(all))
    g.front(false)
    assertFalse(g.visible)
    assertEquals(emptyList<Box>(), g.touchable)
  }

  @Test fun `触れるのは知らせてきた所だけで、濃くするのは全体が触れるときだけ`() {
    val g = gate()
    assertEquals(emptyList<Box>(), g.touchable)
    g.hits("a", listOf(card))
    assertEquals(listOf(card), g.touchable)
    assertEquals(0.8f, g.alpha)
    g.hits("a", listOf(Box(-5, -5, 1090, 2405)))
    assertEquals(listOf(all), g.touchable)
    assertEquals(1f, g.alpha)
    g.hits("a", emptyList())
    assertEquals(0.8f, g.alpha)
    g.hits("前のセッション", listOf(all))
    assertEquals(emptyList<Box>(), g.touchable)
  }

  @Test fun `画面が回ったら、次の枠が来るまで隠して触れない`() {
    val g = gate()
    g.hits("a", listOf(all))
    g.resized(2400, 1080)
    assertFalse(g.visible)
    assertEquals(0f, g.alpha)
    assertEquals(emptyList<Box>(), g.touchable)
    g.text(2400, 1080)
    assertTrue(g.visible)
    assertEquals("古い大きさの押せる所は残さない", emptyList<Box>(), g.touchable)
  }

  @Test fun `回ったあとの枠が、大きさの知らせより先に届いても出る`() {
    val g = gate()
    g.text(2400, 1080)
    assertFalse("まだ前の大きさ", g.visible)
    g.resized(2400, 1080)
    assertTrue(g.visible)
  }

  @Test fun `固まったら外し、そのセッションでは出し直さない`() {
    val g = gate()
    g.hits("a", listOf(all))
    g.asked(); t += 2_000; g.answered(); g.asked(); t += 2_000
    assertFalse(g.overdue())
    g.asked(); t += 600 // 答えが無いまま、たずね直しても、数え直さない
    assertTrue(g.overdue())
    g.died()
    assertEquals(emptyList<Box>(), g.touchable)
    g.text(1080, 2400); g.hits("a", listOf(all))
    assertFalse(g.visible)
    g.attach("b"); g.resized(1080, 2400); g.text(1080, 2400)
    assertTrue("次のセッションでは出せる", g.visible)
  }

  @Test fun `終わりを伝えたらすぐ触れなくし、片付けが来なくても外す`() {
    val g = gate()
    g.hits("a", listOf(all))
    g.stop()
    assertEquals(emptyList<Box>(), g.touchable)
    assertTrue("お祝いの間は見せる", g.visible)
    g.hits("a", listOf(all))
    assertEquals(emptyList<Box>(), g.touchable)
    t += 9_000; g.stop(); t += 1_001
    assertTrue(g.overdue())
    assertFalse(g.done("前のセッション"))
    assertTrue(g.done("a"))
    assertFalse(g.alive)
  }

  @Test fun `全体が触れる最中に片付けたら手放し、次のセッションは枠が来てから出す`() {
    val g = gate()
    g.hits("a", listOf(all))
    assertTrue(g.done("a"))
    assertFalse(g.alive || g.visible)
    g.hits("a", listOf(all)) // 前の絵から遅れて届いた
    assertEquals(emptyList<Box>(), g.touchable)
    g.attach("b"); g.front(true); g.resized(1080, 2400)
    assertFalse("前の枠を使い回さない", g.visible)
    g.text(1080, 2400)
    g.hits("a", listOf(all))
    assertTrue(g.visible)
    assertEquals(emptyList<Box>(), g.touchable)
    assertFalse("前の絵の片付けで、いまの窓を外さない", g.done("a"))
    assertTrue(g.visible)
  }
}
