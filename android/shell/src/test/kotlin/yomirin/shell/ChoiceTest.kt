package yomirin.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ChoiceTest {
  @Test fun `選んだ本は読書アプリごとに残り、空なら選んでいないに戻る`() = rig {
    assertNull(books.current(kindle))
    books.choose(kindle, " 走れ\"メロス\" ")
    books.choose(play, "こころ")
    assertEquals("走れ\"メロス\"", books.current(kindle)!!.title)
    assertEquals("kindle:走れ\"メロス\"", books.current(kindle)!!.key)
    assertEquals(listOf(1, 2), listOf(books.current(kindle)!!.windowId, books.current(play)!!.windowId))
    assertNull(books.choose(kindle, "　 "))
    assertNull(books.current(kindle))
    assertEquals("こころ", books.current(play)!!.title)
  }

  @Test fun `操作を見ていなければ、秒は分からない`() {
    var now = 1_000L
    val clock = TouchClock { now }
    assertNull(clock.seconds())
    clock.touched()
    now += 2_500
    assertEquals(2.5, clock.seconds()!!, 0.0)
    clock.forget()
    assertNull(clock.seconds())
  }
}
