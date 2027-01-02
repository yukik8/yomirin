// 開発版だけの、読み取りの速さ・メモリ・正しさを端末で測る所(#79)。読むのは自作の文だけで、画面は撮らない。計測・核・記録にも触らない。
// 測るのは画面(OcrBenchActivity)を離れても続く。見張りを入れてホームに戻れば、本番と同じ「後ろの、前面サービスを持つアプリ」の
// 速さになる(前にいるアプリより遅い CPU に回されることがある)。

package yomirin.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.os.BatteryManager
import android.os.Debug
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.text.Normalizer
import java.util.Locale
import kotlin.concurrent.thread
import kotlinx.coroutines.flow.MutableStateFlow
import yomirin.shell.GrayFrame
import yomirin.shell.NdlModel
import yomirin.shell.PageReader

/** 自作の文を、端末の字で縦に組む。 */
class DrawnPage(c: Context, text: String, private val sizeDp: Int, private val ruby: Boolean) {
  private val density = c.resources.displayMetrics.density.toDouble()
  private val width = c.resources.displayMetrics.widthPixels
  private val height = c.resources.displayMetrics.heightPixels

  /** 1字か、ふりがなの付いた1語。段落の頭は字下げ1つ。 */
  private class Token(val text: String, val ruby: String?, val starts: Boolean)

  private val tokens: List<Token> = text.trim().lines().flatMap { line ->
    Regex("｜(.+?)《(.+?)》|(.)").findAll(line).mapIndexed { i, m ->
      if (m.groupValues[1].isNotEmpty()) Token(m.groupValues[1], m.groupValues[2], i == 0) else Token(m.groupValues[3], null, i == 0)
    }.toList()
  }
  private var at = 0

  class Made(val image: Bitmap, val frame: GrayFrame, val text: String)

  /** 続きから1ページ。終わりまで来たら初めに戻る。 */
  fun next(): Made {
    val em = sizeDp * density
    val image = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(image).apply { drawColor(0xfffdfdfb.toInt()) }
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
      color = 0xff111111.toInt()
      typeface = Typeface.SERIF
      textLocale = Locale.JAPAN
      fontFeatureSettings = "'vert'"
    }
    fun draw(s: String, x: Double, y: Double, size: Double) {
      paint.textSize = size.toFloat()
      canvas.drawText(s, x.toFloat(), (y + size * 0.88).toFloat(), paint)
    }
    val (left, right) = 28 * density to width - 28 * density
    val (top, bottom) = 96 * density to height - 72 * density
    val shown = StringBuilder()
    var x = right - em * 1.4
    var y = top
    var first = true
    while (true) {
      val t = tokens[at]
      if (t.starts && !first) { x -= em * 1.9; y = top }
      if (t.starts && t.text !in "「―") y += em
      if (y + em * t.text.length > bottom) { x -= em * 1.9; y = top }
      if (x < left) break
      first = false
      if (ruby && t.ruby != null) {
        val step = maxOf(em * t.text.length / t.ruby.length, em / 2)
        t.ruby.forEachIndexed { i, r -> draw(r.toString(), x + em * 1.02, y + step * i, em / 2) }
      }
      for (s in t.text) { draw(s.toString(), x, y, em); y += em }
      shown.append(t.text)
      at = (at + 1) % tokens.size
    }
    return Made(image, body(image, left, top, right, bottom), shown.toString())
  }

  /** 本文の枠を 12dp 広めに、灰色で写し取る。 */
  private fun body(image: Bitmap, left: Double, top: Double, right: Double, bottom: Double): GrayFrame {
    val pad = 12 * density
    val x = (left - pad).toInt()
    val y = (top - pad).toInt()
    val w = (right + pad).toInt() - x
    val h = (bottom + pad).toInt() - y
    val row = IntArray(w)
    val out = ByteArray(w * h)
    for (j in 0 until h) {
      image.getPixels(row, 0, w, x, y + j, w, 1)
      for (i in 0 until w) out[j * w + i] = ((Color.red(row[i]) * 299 + Color.green(row[i]) * 587 + Color.blue(row[i]) * 114) / 1000).toByte()
    }
    return GrayFrame(w, h, out, density)
  }
}

object OcrBench {
  /** [minutes] が 0 なら、スレッド 1・2・4 で [pages] ページずつ。でなければ [threads] で、[everyS] 秒に1ページを続ける。 */
  class Plan(sizeDp: Int = 18, val ruby: Boolean = true, pages: Int = 5, minutes: Int = 0, everyS: Int = 30, threads: Int = 2, /** 比べるモデル(アプリの外部ファイルの所に adb で置いたもの) */ val model: String? = null) {
    // 外から来る値なので、限りの中に収める。字の大きさが 0 だと1ページが終わらず、間が 0 だと休まず読み続ける
    val sizeDp = sizeDp.coerceIn(10, 40)
    val pages = pages.coerceIn(1, 50)
    val minutes = minutes.coerceIn(0, 60)
    val everyS = everyS.coerceIn(5, 600)
    val threads = threads.coerceIn(1, 8)
  }

  val log = MutableStateFlow("")
  val page = MutableStateFlow<Bitmap?>(null)
  val running = MutableStateFlow(false)
  @Volatile var inFront = false
  @Volatile private var stopping = false

  fun stop() { stopping = true }

  fun start(context: Context, plan: Plan): Boolean {
    if (!running.compareAndSet(expect = false, update = true)) return false
    val app = context.applicationContext
    stopping = false
    log.value = ""
    thread(name = "yomirin-ocr-bench") {
      try {
        run(app, plan)
      } catch (e: Exception) {
        say("測れなかった: ${e.javaClass.simpleName}: ${e.message}")
      } catch (e: OutOfMemoryError) {
        say("メモリが足りない")
      } finally {
        say("終わり")
        running.value = false
      }
    }
    return true
  }

  /** 画面とログの両方へ。自作の文の成績だけで、本の字は入らない。 */
  private fun say(s: String) {
    Log.i("yomirin", "読み取りの試し: $s")
    log.value += s + "\n"
  }

  private fun run(c: Context, plan: Plan) {
    val pages = DrawnPage(c, c.assets.open("ocr-text.txt").use { it.readBytes().decodeToString() }, plan.sizeDp, plan.ruby)
    say("${android.os.Build.MODEL} / Android ${android.os.Build.VERSION.RELEASE} / 字 ${plan.sizeDp}dp / ${plan.model ?: "同梱のモデル"}")
    if (plan.minutes == 0) {
      for (threads in listOf(1, 2, 4)) if (!stopping) measure(c, plan, pages, threads) { it > plan.pages }
    } else {
      val until = SystemClock.elapsedRealtime() + plan.minutes * 60_000L
      measure(c, plan, pages, plan.threads) { SystemClock.elapsedRealtime() >= until }
    }
  }

  private fun measure(c: Context, plan: Plan, pages: DrawnPage, threads: Int, done: (Int) -> Boolean) {
    val before = pss()
    val charge = charge(c)
    val t0 = SystemClock.elapsedRealtime()
    model(c, plan.model, threads).use { model ->
      say("── スレッド $threads: 開くのに ${SystemClock.elapsedRealtime() - t0} ms、メモリ +${pss() - before} MB")
      val reader = PageReader(model)
      val times = ArrayList<Long>()
      var top = 0
      var wrong = 0
      var all = 0
      var n = 0
      while (!stopping && !done(n)) {
        val made = pages.next()
        page.value = made.image
        val start = SystemClock.elapsedRealtime()
        val read = reader.vertical(made.frame) { !stopping }
        val ms = SystemClock.elapsedRealtime() - start
        if (stopping) break
        val want = norm(made.text)
        val bad = distance(norm(read?.lines?.joinToString("") { it.text } ?: ""), want)
        top = maxOf(top, pss() - before)
        say("${if (n == 0) "初めの1枚" else "$n"}: ${ms} ms、${want.length} 字で誤り $bad、確かさ ${"%.3f".format(read?.sure ?: 0.0)}、${read?.parts ?: 0} 枚、${heat(c)}、${if (inFront) "前" else "後ろ"}")
        if (n++ > 0) { times += ms; wrong += bad; all += want.length } // 初めの1枚は準備が入るので、まとめに入れない
        val rest = plan.everyS * 1_000L - ms
        if (plan.minutes > 0) { val end = SystemClock.elapsedRealtime() + rest; while (!stopping && SystemClock.elapsedRealtime() < end) SystemClock.sleep(200) }
      }
      if (times.isNotEmpty()) {
        val s = times.sorted()
        say("まとめ: ${s.size} ページ、1ページの真ん中 ${s[s.size / 2]} ms・最長 ${s.last()} ms、誤り ${"%.2f".format(100.0 * wrong / all)}%、メモリは最大 +$top MB、電池 ${charge(c) - charge} µAh")
      }
    }
  }

  fun model(c: Context, file: String?, threads: Int): NdlModel {
    val bytes: ByteBuffer = if (file == null) {
      c.assets.openFd("ndl-24x256-30-q8.onnx").use { a -> FileInputStream(a.fileDescriptor).use { it.channel.map(FileChannel.MapMode.READ_ONLY, a.startOffset, a.declaredLength) } }
    } else {
      val f = File(c.getExternalFilesDir(null), File(file).name)
      FileInputStream(f).use { it.channel.map(FileChannel.MapMode.READ_ONLY, 0, f.length()) }
    }
    return NdlModel(bytes, c.assets.open("ndl-chars.txt").use { it.readBytes().decodeToString() }, threads)
  }

  /** アプリ全体の、実際に使っているメモリ(MB)。 */
  private fun pss(): Int = Debug.MemoryInfo().also { Debug.getMemoryInfo(it) }.totalPss / 1024

  private fun charge(c: Context) = c.getSystemService(BatteryManager::class.java).getIntProperty(BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER)

  /** 熱: 0 は何もない、1〜6 は強いほど熱い。余裕は 1.0 で、端末が遅くし始める。 */
  private fun heat(c: Context) = c.getSystemService(PowerManager::class.java).run { "熱 $currentThermalStatus(余裕 ${"%.2f".format(getThermalHeadroom(0))})" }

  /** 誤りを数える前の整え方は tools/ocr-bench/bench.py と同じ。 */
  internal fun norm(s: String) = Normalizer.normalize(s, Normalizer.Form.NFKC).replace(Regex("[\\s…‥・.·]"), "")

  internal fun distance(a: String, b: String): Int {
    var prev = IntArray(b.length + 1) { it }
    for (i in a.indices) {
      val row = IntArray(b.length + 1)
      row[0] = i + 1
      for (j in b.indices) row[j + 1] = minOf(prev[j] + if (a[i] == b[j]) 0 else 1, prev[j + 1] + 1, row[j] + 1)
      prev = row
    }
    return prev[b.length]
  }
}
