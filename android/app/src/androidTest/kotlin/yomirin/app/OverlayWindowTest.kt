package yomirin.app

import android.content.ComponentName
import android.content.Intent
import android.hardware.input.InputManager
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import yomirin.shell.Box

/** 重ねる窓: 触れない画面を残さないこと。下に別のアプリの画面を置き、操作がどちらへ届いたかを見る。 */
@RunWith(AndroidJUnit4::class)
class OverlayWindowTest {
  private val inst = InstrumentationRegistry.getInstrumentation()
  private val ui = UiDevice.getInstance(inst)
  private lateinit var window: OverlayWindow
  private val asked = ArrayList<String>()
  private val w get() = ui.displayWidth
  private val h get() = ui.displayHeight

  private fun sh(c: String) = ParcelFileDescriptor.AutoCloseInputStream(inst.uiAutomation.executeShellCommand(c)).use { it.readBytes().decodeToString() }
  private fun <T> main(body: () -> T): T {
    var out: Result<T>? = null
    inst.runOnMainSync { out = runCatching(body) }
    return out!!.getOrThrow()
  }

  private fun waitFor(what: String, ms: Long = 12_000, ok: () -> Boolean) {
    val t = SystemClock.elapsedRealtime()
    while (!main(ok)) {
      assertTrue("待っても来ない: $what", SystemClock.elapsedRealtime() - t < ms)
      SystemClock.sleep(50)
    }
  }

  private fun js(code: String): String {
    val done = CountDownLatch(1)
    var out = ""
    main { window.evaluate(code) { out = it; done.countDown() } }
    assertTrue("JS が答えない: $code", done.await(5, TimeUnit.SECONDS))
    return out
  }

  /** ここに触れたら、下の画面に届いたか。 */
  private fun reaches(x: Int, y: Int): Boolean {
    val before = sh("logcat -d -s UNDER:I").lines().count { "down" in it }
    ui.click(x, y)
    SystemClock.sleep(500)
    return sh("logcat -d -s UNDER:I").lines().count { "down" in it } > before
  }

  private fun rect() = JSONObject().put("type", "rs_text").put("rect", JSONObject().put("left", 60).put("top", 140).put("right", 350).put("bottom", 620))

  private fun start() {
    main {
      window.attach("s1")
      window.follow(true)
      window.send(rect())
    }
    waitFor("絵が始まる") { asked.any { "get_status" in it } && window.isVisible }
    SystemClock.sleep(1_200)
  }

  @Before fun setUp() {
    window = make()
    openUnder()
  }

  private fun make(through: Float = inst.targetContext.getSystemService(InputManager::class.java).maximumObscuringOpacityForTouch) =
    main {
      OverlayWindow(inst.targetContext, inst.targetContext.shell.env, through) { method, args, _ ->
        asked += "$method ${args.opt(0)}"
        when (method) {
          "settings" -> JSONObject().put("demo", false).put("turn_mode", "edge")
          else -> JSONObject().put("ok", true).put("session", JSONObject().put("state", "active").put("theta", 8)).put("state", JSONObject())
        }
      }
    }

  private fun openUnder() {
    inst.context.startActivity(Intent().setComponent(ComponentName(inst.context.packageName, UnderActivity::class.java.name)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
    waitFor("下の画面が出る") { ui.currentPackageName == inst.context.packageName }
    SystemClock.sleep(700)
    assertTrue("重ねる前は届く", reaches(w / 2, h / 2))
  }

  @After fun tearDown() {
    main { window.attach("終わり") } // 窓を外す
    ui.setOrientationNatural()
    ui.unfreezeRotation()
    ui.pressHome()
  }

  @Test fun 本文の枠が来るまで窓を作らず_来ても下へ通す() {
    main {
      window.attach("s1")
      window.follow(true)
      window.send(JSONObject().put("type", "rs_page_turn"))
    }
    assertFalse(main { window.isOpen })
    start()
    for ((x, y) in listOf(w / 2 to h / 2, w / 2 to h * 9 / 10, 20 to h / 2)) assertTrue("$x,$y が届かない", reaches(x, y))
    main { window.follow(false) }
    assertFalse(main { window.isVisible })
  }

  @Test fun 触れるのはくまの所だけで_フィナーレの間は全体_閉じたら戻る() {
    start()
    val b = peek()
    assertTrue("くまは角の小さい所だけ: $b", (b.right - b.left) < w / 2 && (b.bottom - b.top) < h / 3)
    assertFalse("くまの上は下へ通さない", reaches((b.left + b.right) / 2, b.top + (b.bottom - b.top) / 3))
    waitFor("くまが引っ込む", 15_000) { window.touchable.isEmpty() }
    peek()
    assertTrue("くまが居る間も、くまの外は下へ", reaches(w / 2, h / 3))
    waitFor("くまが引っ込む", 15_000) { window.touchable.isEmpty() }
    js("__overlay({type:'rs_debug', show:'finale'})")
    waitFor("全体が触れる") { window.touchable == listOf(Box(0, 0, w, h)) }
    SystemClock.sleep(300)
    assertFalse("フィナーレの間は下へ通さない", reaches(w / 2, h / 3))
    main { window.send(JSONObject().put("type", "rs_stop").put("celebrate", false)) }
    assertEquals("終わりを伝えたらすぐ触れない", emptyList<Box>(), main { window.touchable })
    waitFor("窓が外れる") { !window.isOpen }
    assertTrue(reaches(w / 2, h / 3))
  }

  @Test fun 計測が終わったら_片付けの合図が来なくても触れなくし_しばらくで外す() {
    start()
    peek()
    main { window.stop() }
    assertEquals(emptyList<Box>(), main { window.touchable })
    waitFor("窓が外れる", 18_000) { !window.isOpen }
    main { window.send(rect()) } // 遅れて届いた枠
    assertFalse(main { window.isOpen })
  }

  @Test fun 絵の部品が作れなくても落ちず_そのセッションでは出さない() {
    var tries = 0
    val broken = main {
      OverlayWindow(inst.targetContext, inst.targetContext.shell.env, newWeb = { tries++; error("作れない") }) { _, _, _ -> null }
    }
    main {
      broken.attach("s1")
      broken.follow(true)
      broken.send(rect())
      broken.send(rect())
      broken.follow(false)
      broken.follow(true)
    }
    assertFalse(main { broken.isOpen })
    assertEquals(1, tries)
  }

  private fun peek(): Box {
    js("__overlay({type:'rs_debug', show:'peek'})")
    waitFor("くまの所が触れる") { window.touchable.isNotEmpty() }
    SystemClock.sleep(600) // 出きるまで
    return main { window.touchable }.single()
  }

  @Test fun 一部だけ触れる窓は_濃すぎると下への操作も止まる_だから上限を守る() {
    main { window.attach("終わり") }
    window = make(through = 1f)
    start()
    peek()
    assertFalse("濃い窓でも下へ通った(上限の確かめになっていない)", reaches(w / 2, h / 3))
  }

  private fun finale() {
    start()
    js("__overlay({type:'rs_debug', show:'finale'})")
    waitFor("全体が触れる") { window.touchable.isNotEmpty() }
  }

  @Test fun 絵が落ちたら_窓ごと外す() {
    finale()
    main { window.crashForTest() }
    waitFor("外れる") { !window.isOpen }
    assertEquals("絵が落ちた", main { window.closedBy })
    assertTrue(reaches(w / 2, h / 3))
    main { window.send(rect()) }
    assertFalse("そのセッションでは出し直さない", main { window.isOpen })
  }

  @Test fun 絵が固まったら_窓ごと外す() {
    finale()
    main { window.evaluate("for(;;){}") }
    val t = SystemClock.elapsedRealtime()
    waitFor("外れる") { !window.isOpen }
    val took = SystemClock.elapsedRealtime() - t
    android.util.Log.println(if (took > 6_000) android.util.Log.WARN else android.util.Log.INFO, "FLOW", "固まってから外れるまで $took ms(ふつうは 5 秒ほど。6 秒を超えたら警告)")
    assertTrue(reaches(w / 2, h / 3))
  }

  @Test fun 許可が切れたら_窓ごと外す() {
    finale()
    val id = inst.targetContext.packageName
    try {
      sh("appops set $id SYSTEM_ALERT_WINDOW ignore")
      waitFor("外れる") { !window.isOpen }
      assertTrue(reaches(w / 2, h / 3))
    } finally {
      sh("appops set $id SYSTEM_ALERT_WINDOW allow")
    }
  }

  @Test fun 画面が回ったら_次の枠が来るまで隠す() {
    finale()
    ui.setOrientationLeft()
    waitFor("隠れる") { !window.isVisible }
    SystemClock.sleep(800)
    assertEquals(emptyList<Box>(), main { window.touchable })
    assertTrue(reaches(w / 2, h / 2))
    main { window.send(rect()) }
    waitFor("また出る") { window.isVisible }
    waitFor("フィナーレが自分で閉じる", 15_000) { window.touchable.isEmpty() }
    SystemClock.sleep(500)
    assertTrue("出たまま", main { window.isVisible })
    val b = peek()
    assertTrue("いまの大きさの角: $b / $w x $h", b.bottom > h * 3 / 4 && b.right <= w)
    assertTrue(reaches(w / 2, h / 3))
  }
}
