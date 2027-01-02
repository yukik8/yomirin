// 共有されたのが「1つのアプリ」か「画面全体」かを見分ける(#79)。端末は直接には教えてくれない。端末の API には触らない。
//
// 全体の共有では、ほかのアプリや通知も、よみりん自身の絵も撮れてしまうので、撮らない。見分けが済むまでは、1枚も受け取らない。
//
// 許しをもらった直後に、よみりんの不透明な画面(ShareActivity)で本を覆い、その間に端末が言うことを聞く:
//   - 写している相手が見えなくなった(Android 14 から) … 1つのアプリの共有。覆ったのは画面だけなので、全体の共有なら見えたまま。
//     ただし、写し始める瞬間に画面が消えていると、全体の共有でも「見えない」と1回知らせ、点いても知らせ直さない(Android 14)
//   - よみりんの画面が録られている(Android 15 から) … 全体の共有
// 1つのアプリとするのは、覆っている間ずっと「相手が見えない」で、「よみりんは録られていない」ともそろったときだけ。
// 録られているかを答えられない Android 14 では、だから必ず UNKNOWN になる(そもそも共有をたずねない・ScreenCapture の shareable)。
// 通知の幕が開いていても、ほかの窓を隠す画面でも、答えは変わらない(重ねた窓が写るかで推し量る形は、窓が隠れると間違えた)。
// LIMIT_MS で決まらなければ UNKNOWN で、呼ぶ側は全体と同じに扱う(撮らない側に倒す)。

package yomirin.shell

/** 1回の共有に1つ。1本の列から呼ぶ。 */
class ShareProbe(private val startMs: Long) {
  /** OTHER は、1つのアプリの共有でも、選ばれたのが始めた読書アプリではなさそうなとき(CaptureGate の wrong。ここでは答えない)。 */
  enum class Kind { APP, WHOLE, UNKNOWN, OTHER }

  /** 答え。決まるまで null。全体だと分かったら、あとからでも WHOLE に替わる。 */
  var answer: Kind? = null
    private set

  private var covered = false
  private var visible: Boolean? = null
  private var recorded: Boolean? = null
  private var since: Long? = null

  /** よみりんの不透明な画面が、いちばん前に出た・引いた。 */
  fun covered(on: Boolean) {
    if (on == covered) return
    covered = on
    since = null
    recorded = null // 覆う前に聞いた答えは使わない(覆っていなければ、全体の共有でも「録られていない」)
  }

  /** 写している相手が見えるか(端末の知らせ)。 */
  fun visible(on: Boolean) {
    visible = on
    since = null
  }

  /** いま、よみりんの画面が録られているか(端末の答え)。録られていれば、いつ分かっても全体。 */
  fun recorded(on: Boolean) {
    if (on) answer = Kind.WHOLE else if (covered) recorded = false
  }

  fun step(nowMs: Long) {
    if (answer != null) return
    if (nowMs - startMs > LIMIT_MS) {
      answer = Kind.UNKNOWN
      return
    }
    if (!covered || visible != false || recorded != false) {
      since = null
      return
    }
    if (nowMs - (since ?: nowMs.also { since = it }) >= HOLD_MS) answer = Kind.APP
  }

  companion object {
    /** これだけ続けてそろっていれば決める(覆う前後に、知らせが行き来することがある)。 */
    const val HOLD_MS = 400L

    /** ここまでに決まらなければ、分からないとする。 */
    const val LIMIT_MS = 5_000L
  }
}
