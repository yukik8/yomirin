package yomirin.shell

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Test
import yomirin.shell.PageFlow.Seen
import yomirin.shell.PageTracker.Event

/** 見つけたものを、確かめてから渡す(PageFlow)。切り抜きは、番号だけの作りもの。 */
class PageFlowTest {
  private val rect = TextRect(10.0, 20.0, 300.0, 600.0, vertical = true)
  private val turned = listOf(Event.Turn, Event.Page(rect))

  private class Bench(val scope: CoroutineScope, verify: suspend (Int?) -> Seen, read: suspend (Int, TextRect) -> ReadPage?) {
    val said = ArrayList<String>()
    var breaks = false
    val flow = PageFlow(scope, verify, read, object : PageFlow.Out {
      override suspend fun turned(session: String, sure: Boolean) { if (breaks) error("書けない"); said += if (sure) "めくり" else "記録だけ" }
      override fun text(session: String, rect: TextRect) { said += "枠" }
      override fun page(session: String, page: ReadPage) { said += "字${page.parts}" }
      override fun gone(session: String) { said += "消えた" }
      override fun again() { said += "もう一度" }
    }).apply { start("s") }

    /** 動けるものが無くなるまで進める。 */
    suspend fun settle() = repeat(50) { yield() }

    suspend fun take(vararg events: Event, cut: Int? = null) {
      flow.take("s", events.toList(), cut)
      settle()
    }
  }

  private fun page(n: Int) = ReadPage(emptyList(), 1.0, 1, 0, n)

  private fun bench(
    verify: suspend (Int?) -> Seen = { Seen.BOOK }, read: suspend (Int, TextRect) -> ReadPage? = { n, _ -> page(n) }, body: suspend Bench.() -> Unit,
  ) = runBlocking {
    coroutineScope {
      val scope = CoroutineScope(coroutineContext + SupervisorJob(coroutineContext.job) + CoroutineExceptionHandler { _, _ -> })
      Bench(scope, verify, read).body()
      coroutineContext.job.cancelChildren()
    }
  }

  @Test fun `始めた本なら、枠、めくり、字の順に渡す`() = bench {
    take(Event.Text(rect), Event.Turn, Event.Page(rect), cut = 1)
    assertEquals(listOf("枠", "めくり", "字1"), said)
  }

  @Test fun `分からないなら、めくりを回数のまま記録にだけ渡し、読みもしない`() {
    var reads = 0
    bench({ Seen.UNSURE }, { n, _ -> page(n).also { reads++ } }) {
      take(Event.Text(rect), Event.Turn, Event.Page(rect), Event.Turn, Event.Page(rect), cut = 1)
      assertEquals(listOf("記録だけ", "記録だけ"), said)
      assertEquals(0, reads)
    }
  }

  @Test fun `違う本なら、めくりも渡さない`() = bench({ Seen.OTHER }) {
    take(Event.Text(rect), Event.Turn, Event.Page(rect), cut = 1)
    assertEquals(emptyList<String>(), said)
  }

  @Test fun `渡したあとで、違う・分からない・一覧になったら、1回だけ消えたと伝える`() {
    for (after in listOf(Seen.OTHER, Seen.UNSURE)) bench({ if (it == 1) Seen.BOOK else after }) {
      take(Event.Text(rect), Event.Page(rect), cut = 1)
      said.clear()
      take(Event.Page(rect), cut = 2)
      take(Event.Page(rect), cut = 3)
      assertEquals(listOf("消えた"), said)
    }
    bench {
      take(Event.Page(rect), cut = 1)
      said.clear()
      take(Event.Other(sideways = true))
      take(Event.Other(sideways = true))
      assertEquals(listOf("消えた"), said)
    }
  }

  @Test fun `確かめが返らない・失敗したら、分からないとみて記録にだけ入れる`() {
    bench({ CompletableDeferred<Seen>().await() }) {
      take(Event.Turn)
      assertEquals(emptyList<String>(), said)
      kotlinx.coroutines.delay(PageFlow.VERIFY_MS + 300)
      assertEquals(listOf("記録だけ"), said)
    }
    bench({ error("読めない") }) {
      take(Event.Turn)
      assertEquals(listOf("記録だけ"), said)
    }
  }

  @Test fun `確かめている間に次々めくっても、順番と回数を落とさない。字は、いちばん新しいページだけ読む`() {
    val gate = CompletableDeferred<Unit>()
    bench({ gate.await(); Seen.BOOK }) {
      for (n in 1..3) take(*turned.toTypedArray(), cut = n)
      assertEquals(emptyList<String>(), said)
      gate.complete(Unit)
      settle()
      assertEquals(listOf("めくり", "めくり", "めくり", "字3"), said)
    }
  }

  @Test fun `読んでいる間に次のページになったら、前の字を捨てて、新しいページだけ渡す`() {
    val gates = List(4) { CompletableDeferred<Unit>() }
    val reads = ArrayList<Int>()
    bench(read = { n, _ -> reads += n; gates[n].await(); page(n) }) {
      for (n in 1..3) take(*turned.toTypedArray(), cut = n)
      gates.forEach { it.complete(Unit) }
      settle()
      assertEquals(listOf("めくり", "めくり", "めくり", "字3"), said)
      assertEquals("間のページは読まない", listOf(1, 3), reads)
    }
  }

  @Test fun `読んでいる間に離れたら、字を使わず、もう一度知らせてもらう`() {
    val gate = CompletableDeferred<Unit>()
    bench(read = { n, _ -> gate.await(); page(n) }) {
      take(Event.Page(rect), cut = 1)
      flow.reading(false)
      gate.complete(Unit)
      settle()
      assertEquals(listOf("もう一度"), said)
      flow.reading(true)
      take(Event.Page(rect), cut = 2)
      assertEquals(listOf("もう一度", "字2"), said)
    }
  }

  @Test fun `読んでいる間に一覧を開いたら、字を使わない`() {
    val gate = CompletableDeferred<Unit>()
    bench(read = { n, _ -> gate.await(); page(n) }) {
      take(Event.Page(rect), cut = 1)
      take(Event.Other(sideways = true))
      gate.complete(Unit)
      settle()
      assertEquals(listOf("消えた"), said)
    }
  }

  @Test fun `終わったら、待っているものも途中のものも渡さず、次の計測に混ざらない`() {
    val gate = CompletableDeferred<Unit>()
    bench({ if (it == 9) Seen.BOOK else { gate.await(); Seen.BOOK } }) {
      for (n in 1..2) take(*turned.toTypedArray(), cut = n)
      flow.stop()
      flow.start("次")
      flow.take("s", turned, 3) // 前の計測の遅れた知らせ
      flow.take("次", turned, 9)
      settle()
      gate.complete(Unit)
      settle()
      assertEquals(listOf("めくり", "字9"), said)
    }
  }

  @Test fun `渡す先で失敗しても、次のめくりからは渡す`() = bench {
    breaks = true
    take(Event.Turn)
    breaks = false
    take(Event.Turn)
    assertEquals(listOf("めくり"), said)
  }

  @Test fun `読めなければ、何も渡さない`() = bench(read = { _, _ -> null }) {
    take(*turned.toTypedArray(), cut = 1)
    assertEquals(listOf("めくり"), said)
  }

  @Test fun `切り抜きが無ければ、読まない`() = bench {
    take(*turned.toTypedArray())
    assertEquals(listOf("めくり"), said)
  }
}
