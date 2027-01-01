package yomirin.shell

import kotlin.random.Random
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FrontTrackerTest {
  private val packages = mapOf("k" to "test.reader.one", "p" to "test.reader.two", "x" to "test.secret.x", "y" to "test.secret.y")
  private val apps = ReadingApps(
    listOf(ReadingApp("kindle", setOf(packages.getValue("k"))), ReadingApp("play_books", setOf(packages.getValue("p")))),
  )

  private fun event(token: String): FrontEvent {
    val f = token.split(":")
    val t = f[0].toLong()
    fun app() = packages.getValue(f[2].substringBefore("/"))
    fun screen() = f[2].substringAfter("/", "main")
    return when (f[1]) {
      "R" -> FrontEvent.Resumed(t, app(), screen())
      "P" -> FrontEvent.Paused(t, app(), screen())
      "S" -> FrontEvent.Stopped(t, app(), screen())
      "off" -> FrontEvent.ScreenOff(t)
      "on" -> FrontEvent.ScreenOn(t)
      "lock" -> FrontEvent.Locked(t)
      "unlock" -> FrontEvent.Unlocked(t)
      "gap" -> FrontEvent.Gap(t)
      else -> error("知らない種類: $token")
    }
  }

  private fun show(s: FrontSignal): String = when (s) {
    is FrontSignal.ReadingAppInFront -> "${s.atMs}:${s.app.site}"
    is FrontSignal.NoReadingAppInFront -> "${s.atMs}:-"
    is FrontSignal.Unsure -> "${s.atMs}:?${s.app.site}"
  }

  private fun rows(): List<List<String>> =
    checkNotNull(javaClass.getResource("/front-scenarios.tsv")).readText(Charsets.UTF_8).lines()
      .filter { it.isNotBlank() && !it.startsWith("#") }.map { it.split("\t") }

  @Test fun `架空の列の表のとおりに知らせる`() {
    val rows = rows()
    assertEquals("表の行の数", 56, rows.size)
    for ((name, events, signals, last) in rows) {
      val t = FrontTracker(apps)
      if (!events.startsWith("! ")) for (told in listOf("0:on", "0:unlock")) assertNull(name, t.feed(event(told)))
      val got = events.removePrefix("! ").split(" ").mapNotNull { t.feed(event(it)) }.joinToString(" ", transform = ::show)
      assertEquals(name, signals, got)
      assertEquals(name, "Front.$last", t.front.toString())
    }
  }

  @Test fun `何も渡していなければ分からない`() = assertEquals("Front.Unknown(NOT_SEEN)", FrontTracker(apps).front.toString())

  @Test fun `分からなくなったら1回だけ言い、離脱は分かるときだけ、同じ知らせは続かない(作りものの乱数 2000 列)`() {
    var signals = 0
    var unknowns = 0
    repeat(2_000) { seed ->
      val r = Random(seed)
      val t = FrontTracker(apps)
      var clock = 0L
      var before: String? = null
      repeat(60) {
        clock += r.nextLong(0, 50)
        val at = if (r.nextInt(20) == 0) clock - 100 else clock
        val who = packages.keys.random(r) + "/" + r.nextInt(2)
        val kind = listOf("R", "R", "R", "P", "P", "P", "S", "off", "on", "on", "lock", "unlock", "unlock", "gap").random(r)
        val s = t.feed(event(if (kind in "RPS") "$at:$kind:$who" else "$at:$kind"))
        val f = t.front
        if (f is Front.Unknown) {
          unknowns++
          // 読書アプリが前だと言っていたときだけ、Unsure を1回。離脱・戻りは言わない
          val expected = before?.takeIf { it != "-" }
          assertEquals("分からなくなった時の知らせ(seed $seed)", expected, (s as? FrontSignal.Unsure)?.app?.site)
          if (expected == null) assertNull("分からないのに知らせた(seed $seed)", s) else before = null
        } else if (s != null) {
          signals++
          val now = show(s).substringAfter(":")
          assertNotEquals("同じ知らせが続いた(seed $seed)", before, now)
          assertEquals("知らせと front が違う(seed $seed)", now, if (f is Front.Reading) f.app.site else "-")
          before = now
        } else {
          assertEquals("替わったのに知らせない(seed $seed)", before, if (f is Front.Reading) f.app.site else "-")
        }
      }
    }
    assertTrue("試した知らせ $signals・分からない $unknowns", signals > 1_000 && unknowns > 1_000)
  }

  @Test fun `画面か鍵の出来事が遅れて届いたら、渡し直されるまで離脱も戻りも知らせない(作りものの乱数 2000 列)`() {
    repeat(2_000) { seed ->
      val r = Random(seed)
      val t = FrontTracker(apps)
      for (told in listOf("0:on", "0:unlock", "1000:R:k")) t.feed(event(told))
      val (late, again) = listOf("off" to "on", "on" to "on", "lock" to "unlock", "unlock" to "unlock").random(r)
      val s = t.feed(event("${r.nextInt(1, 1000)}:$late"))
      assertTrue("読書アプリが前だと言った後なので、分からないと言う(seed $seed)", s is FrontSignal.Unsure)
      var clock = 1000L
      repeat(20) {
        clock += r.nextLong(0, 50)
        // 遅れたのと別の方(画面なら鍵)は渡してもよい。それだけでは分かったことにしない
        val other = if (again == "on") "unlock" else "on"
        val who = packages.keys.random(r)
        assertNull("渡し直していないのに知らせた(seed $seed)", t.feed(event(listOf("$clock:R:$who", "$clock:P:$who", "$clock:$other").random(r))))
        assertTrue("seed $seed", t.front is Front.Unknown)
      }
      t.feed(event("$clock:$again"))
      for (p in packages.keys) t.feed(event("$clock:P:$p"))
      t.feed(event("$clock:R:k"))
      assertEquals("渡し直したら持ち直す(seed $seed)", "Front.Reading(kindle)", t.front.toString())
    }
  }

  @Test fun `ほかのアプリの名前を、どの文字列にも出さない`() {
    val t = FrontTracker(apps)
    val e = event("10:R:x")
    val texts = listOf(e.toString(), event("11:P:x").toString(), t.feed(e).toString(), t.front.toString(), t.toString())
    for (s in texts) assertFalse(s, s.contains("secret"))
  }
}
