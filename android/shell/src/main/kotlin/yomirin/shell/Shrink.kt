// 撮った絵を、めくりを見るための小さな灰色のコマに縮める(#79)。Mac は撮るときに小さく撮れるが、Android の画面の共有は1つの大きさで
// しか受け取れないので、自分で縮める。大きさは Mac と同じ(1dp を 0.5px)。1px に入る元の画素の明るさを平均する
// (間引くと、細い字の線が抜けたり残ったりして、同じページが替わって見える)。

package yomirin.shell

import java.nio.ByteBuffer

object Shrink {
  /** 1dp を何 px で見るか。 */
  const val PX_PER_DP = 0.5

  /**
   * [rgba] は、1画素が [pixelStride] バイト(初めの3つが赤・緑・青)、1行が [rowStride] バイトの絵。[density] は 1dp あたりの px。
   * 読む位置は動かさない。[go] が偽になったら、途中でやめて null を返す。
   */
  fun gray(rgba: ByteBuffer, width: Int, height: Int, pixelStride: Int, rowStride: Int, density: Double, go: () -> Boolean = { true }): GrayFrame? {
    require(width > 0 && height > 0 && pixelStride >= 3 && rowStride >= width * pixelStride && density >= PX_PER_DP) { "大きさが合わない" }
    val step = density / PX_PER_DP
    val w = maxOf(1, (width / step).toInt())
    val h = maxOf(1, (height / step).toInt())
    val xs = IntArray(w + 1) { minOf(width, (it * step).toInt()) }
    val out = ByteArray(w * h)
    val row = ByteArray((width - 1) * pixelStride + 3)
    val lines = rgba.duplicate() // 位置を決めて読む get(位置, 配列) は Android 15 から
    val sums = LongArray(w)
    for (y in 0 until h) {
      val from = (y * step).toInt()
      val to = minOf(height, ((y + 1) * step).toInt())
      sums.fill(0)
      if (!go()) return null
      for (yy in from until to) {
        lines.position(yy * rowStride)
        lines.get(row)
        for (x in 0 until w) {
          var r = 0
          var g = 0
          var b = 0
          var i = xs[x] * pixelStride
          val end = xs[x + 1] * pixelStride
          while (i < end) {
            r += row[i].toInt() and 0xff
            g += row[i + 1].toInt() and 0xff
            b += row[i + 2].toInt() and 0xff
            i += pixelStride
          }
          sums[x] += (299 * r + 587 * g + 114 * b).toLong()
        }
      }
      for (x in 0 until w) {
        val n = 1000L * (xs[x + 1] - xs[x]) * (to - from)
        out[y * w + x] = ((sums[x] + n / 2) / n).toInt().toByte()
      }
    }
    return GrayFrame(w, h, out, PX_PER_DP)
  }
}
