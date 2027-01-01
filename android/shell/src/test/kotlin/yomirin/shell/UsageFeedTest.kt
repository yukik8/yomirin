package yomirin.shell

import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import yomirin.shell.RawEvent.Kind

class UsageFeedTest {
  private val apps = ReadingApps(listOf(ReadingApp("kindle", setOf("k")), ReadingApp("play_books", setOf("p"))))
  private val store = ArrayList<RawEvent>()
  private var readable = true
  private var device = UsageFeed.Device(screenOn = true, locked = false)
  private val feed = UsageFeed(apps, { a, b -> if (readable) store.filter { it.atMs in a..b } else null }, { device })

  private fun put(at: Long, kind: Kind, app: String = "", activity: String = "a") = run { store += RawEvent(at, kind, app, activity) }

  private fun poll(at: Long, up: Long = at) = feed.poll(at, up).joinToString(" ") {
    when (it) {
      is FrontSignal.ReadingAppInFront -> it.app.site
      is FrontSignal.NoReadingAppInFront -> "-"
      is FrontSignal.Unsure -> "?" + it.app.site
    }
  }

  @Test fun `見始めたときに、もう前にある読書アプリが分かる`() {
    put(T - 600_000, Kind.RESUMED, "x")
    put(T - 500_000, Kind.PAUSED, "x")
    put(T - 499_990, Kind.RESUMED, "k")
    assertEquals("kindle", poll(T))
    assertEquals("", poll(T + 1_000))
  }

  @Test fun `鍵の出来事が来なくても、端末の実際の状態に合わせる`() {
    put(T - 100, Kind.RESUMED, "k")
    assertEquals("kindle", poll(T))
    device = UsageFeed.Device(screenOn = true, locked = true)
    assertEquals("?kindle", poll(T + 1_000))
    device = UsageFeed.Device(screenOn = true, locked = false)
    assertEquals("kindle", poll(T + 2_000))
    put(T + 2_100, Kind.LOCKED) // 開いた出来事だけが抜けた
    assertEquals("", poll(T + 3_000))
  }

  @Test fun `見始めたとき、昔の行き来は知らせない`() {
    for (i in 0..9) {
      put(T - 10_000 + i * 100, Kind.RESUMED, if (i % 2 == 0) "k" else "x")
      put(T - 10_000 + i * 100 + 50, Kind.PAUSED, if (i % 2 == 0) "k" else "x")
    }
    put(T - 1_000, Kind.RESUMED, "x")
    assertEquals("-", poll(T))
  }

  @Test fun `画面の切り替わりの一瞬は「分からない」を省き、離れてすぐ戻ったのは省かない`() {
    put(T - 100, Kind.RESUMED, "k", "list")
    poll(T)
    put(T + 100, Kind.PAUSED, "k", "list")
    put(T + 110, Kind.RESUMED, "k", "page")
    assertEquals("", poll(T + 1_000))
    put(T + 1_100, Kind.PAUSED, "k", "page")
    put(T + 1_110, Kind.RESUMED, "x")
    put(T + 1_500, Kind.PAUSED, "x")
    put(T + 1_510, Kind.RESUMED, "k", "page")
    assertEquals("- kindle", poll(T + 2_000))
    put(T + 2_100, Kind.PAUSED, "k", "page")
    assertEquals("?kindle", poll(T + 3_000))
  }

  @Test fun `重ねて読んでも、同じ出来事は1回だけ。遅れて書き込まれたら、読み直して並べ直す`() {
    put(T - 100, Kind.RESUMED, "k")
    poll(T)
    put(T + 1_000, Kind.PAUSED, "k")
    put(T + 1_010, Kind.RESUMED, "x")
    assertEquals("-", poll(T + 1_500))
    assertEquals("", poll(T + 1_600))
    put(T + 1_005, Kind.RESUMED, "p") // 遅れて来た、もっと前のもの
    put(T + 1_007, Kind.PAUSED, "p")
    assertEquals("-", poll(T + 2_000))
    assertEquals("Front.Elsewhere", feed.front.toString())
  }

  @Test fun `許可が切れた・時計が変わったら、前のまま信じない`() {
    put(T - 100, Kind.RESUMED, "k")
    assertEquals("kindle", poll(T))
    readable = false
    assertEquals("?kindle", poll(T + 1_000))
    assertEquals("", poll(T + 2_000))
    assertTrue(feed.front is Front.Unknown)
    readable = true
    assertEquals("kindle", poll(T + 3_000))
    // 時計が1時間戻る(起動からの時間は進む)。端末の記録がまだ前の時刻のままなら、分からない
    assertEquals("?kindle", poll(T - 3_600_000, T + 4_000))
  }

  @Test fun `再起動の前に前だったものは信じない`() {
    put(T - 10_000, Kind.RESUMED, "k")
    put(T - 5_000, Kind.BOOTED)
    assertEquals("", poll(T))
    put(T + 10, Kind.RESUMED, "k")
    assertEquals("kindle", poll(T + 1_000))
  }

  @Test fun `鍵がかかったまま見始めたら、開けて前に出るまで分からない`() {
    device = UsageFeed.Device(screenOn = true, locked = true)
    put(T - 100, Kind.RESUMED, "k")
    assertEquals("", poll(T))
    put(T + 500, Kind.UNLOCKED)
    device = UsageFeed.Device(screenOn = true, locked = false)
    assertEquals("kindle", poll(T + 1_000))
  }

  /** どこで区切って読んでも、最後に分かることは、時刻の順に全部読んだときと同じ。 */
  @Test fun `区切り方で答えが変わらない(作りものの乱数 500 列)`() = repeat(500) { seed ->
    val r = Random(seed)
    store.clear()
    val feed = UsageFeed(apps, { a, b -> store.filter { it.atMs in a..b } }, { UsageFeed.Device(true, false) })
    var now = T
    var on: String? = null
    val whole = FrontTracker(apps).apply { feed(FrontEvent.ScreenOn(T - 1)); feed(FrontEvent.Unlocked(T - 1)) }
    feed.poll(now, now)
    repeat(40) {
      now += r.nextLong(1, 800)
      on?.let { store += RawEvent(now, Kind.PAUSED, it, "a"); whole.feed(FrontEvent.Paused(now, it, "a")) }
      on = listOf("k", "p", "x", "y", null).random(r)
      on?.let { store += RawEvent(now, Kind.RESUMED, it, "a"); whole.feed(FrontEvent.Resumed(now, it, "a")) }
      if (r.nextInt(3) == 0) {
        feed.poll(now, now)
        assertEquals("seed $seed", whole.front.toString(), feed.front.toString())
      }
    }
  }

  @Test fun `アプリの名前を文字列に出さない`() = assertEquals("RawEvent(RESUMED, 5)", RawEvent(5, Kind.RESUMED, "secret", "secret").toString())

  private companion object {
    const val T = 1_800_000_000_000L
  }
}
