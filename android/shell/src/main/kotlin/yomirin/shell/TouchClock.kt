// 最後の操作からの秒(#78 の決めていないこと 3)。Mac の CGEventSource にあたるものは Android に無いので、確かに見た操作だけを
// 覚える: 本人が始めたとき(通知の「はい」「読む」)と、計測中に読書アプリの画面に触れたこと(app の TouchWatch。どこを
// 触ったかは見えない)。見ていなければ null(分からない)を返し、核はその間を読書時間に数えない。

package yomirin.shell

class TouchClock(private val upMs: () -> Long) {
  private var last: Long? = null

  fun touched() {
    last = upMs()
  }

  fun forget() {
    last = null
  }

  fun seconds(): Double? = last?.let { (upMs() - it).coerceAtLeast(0) / 1000.0 }
}
