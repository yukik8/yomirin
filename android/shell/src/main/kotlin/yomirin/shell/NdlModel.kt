// 縦の字が1列に並んだ絵を、国立国会図書館の NDLOCR-Lite の行の読み取り(CC BY 4.0・8 ビットに変えたもの)で読む(#79)。
// モデルの出どころと作り方は android/ocr-model/。動かすのは ONNX Runtime 1.28.0(統計の送信が入る前の版。上げるときは中身を見直す)。

package yomirin.shell

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import java.io.Closeable
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.abs
import kotlin.math.exp

/** [model] はファイルの中身(direct な ByteBuffer。開くときに写すので、あとは手放してよい)、[chars] は字の表。1本のスレッドから呼ぶ。 */
class NdlModel(model: ByteBuffer, chars: String, threads: Int = 1) : ColumnModel, Closeable {
  private val table: List<String> = chars.codePoints().toArray().map { String(Character.toChars(it)) }
  private val env = OrtEnvironment.getEnvironment()
  private val session: OrtSession = OrtSession.SessionOptions().use { o ->
    o.setIntraOpNumThreads(threads)
    o.setInterOpNumThreads(1)
    env.createSession(model, o)
  }
  private val name = session.inputNames.single()
  private val input: FloatBuffer = ByteBuffer.allocateDirect(3 * H * W * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()

  override fun read(f: GrayFrame, cols: Span, rows: Span): ColumnModel.Read {
    shrink(f, cols, rows, input)
    OnnxTensor.createTensor(env, input, longArrayOf(1, 3, H.toLong(), W.toLong())).use { t ->
      session.run(mapOf(name to t)).use { r ->
        val out = r[0] as OnnxTensor
        val shape = out.info.shape
        check(shape[2].toInt() == table.size + 1) { "字の表と合わない" }
        return decode(out.floatBuffer, shape[1].toInt(), table)
      }
    }
  }

  override fun close() = session.close()

  companion object {
    internal const val W = 256
    internal const val H = 24

    /**
     * 縦の絵を反時計回りに 90 度回し、W×H に縮めて、-1〜1 の3色に並べる。縮めるときは、元の画素を面で平均する(#79 の比べと
     * 同じ縮め方)。
     */
    internal fun shrink(f: GrayFrame, cols: Span, rows: Span, to: FloatBuffer) {
      val across = weights(cols.size, H)
      val along = weights(rows.size, W)
      // 先に横(字の幅)を H 個に縮める
      val half = FloatArray(H * rows.size)
      for (y in 0 until rows.size) for (oy in 0 until H) {
        val w = across[H - 1 - oy] // 回したあとの上は、元の絵の右
        var v = 0f
        for (i in w.share.indices) v += f.at(cols.from + w.from + i, rows.from + y) * w.share[i]
        half[oy * rows.size + y] = v
      }
      for (oy in 0 until H) for (ox in 0 until W) {
        val w = along[ox]
        var v = 0f
        for (i in w.share.indices) v += half[oy * rows.size + w.from + i] * w.share[i]
        for (c in 0 until 3) to.put((c * H + oy) * W + ox, v / 127.5f - 1)
      }
      to.rewind()
    }

    private class Weights(val from: Int, val share: FloatArray)

    /** [size] 個を [n] 個にするときの混ぜ方: 近いほど重い三角。縮めるときは、その分だけ広く混ぜる。 */
    private fun weights(size: Int, n: Int): List<Weights> {
      val scale = size.toDouble() / n
      val reach = maxOf(scale, 1.0)
      return List(n) { i ->
        val c = (i + 0.5) * scale
        val from = maxOf(0, (c - reach + 0.5).toInt())
        val to = minOf(size, maxOf(from + 1, (c + reach + 0.5).toInt()))
        val raw = DoubleArray(to - from) { maxOf(0.0, 1 - abs(from + it + 0.5 - c) / reach) }
        val sum = raw.sum()
        Weights(from, FloatArray(raw.size) { if (sum > 0) (raw[it] / sum).toFloat() else 1f / raw.size })
      }
    }

    /** [steps] 個の答えから、いちばん強い字を順に取る。番号 0 は終わりの印。 */
    internal fun decode(scores: FloatBuffer, steps: Int, table: List<String>): ColumnModel.Read {
      val n = table.size + 1
      val text = StringBuilder()
      val sure = ArrayList<Double>()
      for (s in 0 until steps) {
        var best = 0
        for (k in 1 until n) if (scores.get(s * n + k) > scores.get(s * n + best)) best = k
        if (best == 0) break
        val top = scores.get(s * n + best)
        var sum = 0.0
        for (k in 0 until n) sum += exp((scores.get(s * n + k) - top).toDouble())
        text.append(table[best - 1])
        sure += 1 / sum
      }
      return ColumnModel.Read(text.toString(), sure)
    }
  }
}
