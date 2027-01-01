// 前のアプリの知らせを、読んで(UsageFeed)渡す(SessionDriver)つなぎ目(#78)。UsageFeed は読んだ時点で「知らせた」と覚えるので、
// 渡した先が失敗したら(記録に書けなかったなど)、その知らせは取っておき、次の周で、起きた順に渡し直す。
// 離脱の回数と離れていた時間は、渡し直しても二重に数えない(核は、出来事を書いてから、いまの状態を書く)。ただし、出来事は書けて
// 状態だけ書けなかったときは、渡し直すたびに出来事の行(tab_escape・tab_return)が1つ増える。時刻は渡し直したときのものになる。

package yomirin.shell

class FrontRelay(private val feed: UsageFeed, private val deliver: suspend (FrontSignal) -> Unit) {
  private val waiting = ArrayDeque<FrontSignal>()

  /** 渡す先が投げたら、そのまま投げる(続けるかは呼ぶ側が決める)。 */
  suspend fun poll(wallMs: Long, upMs: Long) {
    waiting += feed.poll(wallMs, upMs)
    while (waiting.isNotEmpty()) {
      deliver(waiting.first())
      waiting.removeFirst()
    }
  }
}
