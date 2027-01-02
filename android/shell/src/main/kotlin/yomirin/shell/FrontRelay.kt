// 前のアプリの知らせを、読んで(UsageFeed)渡す(SessionDriver)つなぎ目(#78)。UsageFeed は読んだ時点で「知らせた」と覚えるので、
// 渡した先が失敗したら(記録に書けなかったなど)、その知らせは取っておき、次の周で、起きた順に渡し直す。
// 渡し直しても、離脱の回数・離れていた時間・出来事の行(tab_escape・tab_return)は二重にならない(核は、出来事といまの状態を
// まとめて書き、書けなければ両方とも戻す・#87)。時刻は渡し直したときのものになる。

package yomirin.shell

class FrontRelay(private val feed: UsageFeed, private val to: suspend (FrontSignal) -> Unit) {
  private val waiting = ArrayDeque<FrontSignal>()

  /** 前のアプリを読む。渡すのは deliver。分けてあるのは、渡せなくても、前が分かった時点で本の上の窓を出し入れするため。 */
  fun read(wallMs: Long, upMs: Long) {
    waiting += feed.poll(wallMs, upMs)
  }

  /** 読んだ分を渡す。渡す先が投げたら、そのまま投げる(続けるかは呼ぶ側が決める)。 */
  suspend fun deliver() {
    while (waiting.isNotEmpty()) {
      to(waiting.first())
      waiting.removeFirst()
    }
  }
}
