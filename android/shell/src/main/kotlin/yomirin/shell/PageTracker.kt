// 撮ったコマを順に受けて、本文の枠・めくり・新しいページを決める(#79)。Mac の PageWatcher.swift の TurnDetector と PageTracker を
// 移したもので、決まりは Mac と同じ(PageFrames.kt の頭の注意も同じ)。撮り方と時計から切り離してある。
//
// 比べ直し(初めのコマ・読書アプリが前に戻った・画面の大きさが変わった)のあとは:
// - 2枚続けて同じコマになるまで読まない(画面が動いている途中・描きかけのコマを読まない)
// - 2 秒の間に落ち着いた大きな変化は、描き直しとして読み直し、めくりに数えない
//   (本の上の絵・拡張の「開いた直後はめくりではない」と同じ。読書アプリは前に出た直後にページを描き直すことがある)

package yomirin.shell

import kotlin.math.abs

/** めくりの見分け: はっきり変わったコマのあと、落ち着いたコマが来たら1回。時刻は、どこから数えてもよい ms。 */
internal class TurnDetector {
  /** NONE のほかは、動いて落ち着いた。SOON は、前のめくりから 1 秒以内。 */
  enum class Settled { NONE, TURN, SOON }

  var moving = false
    private set
  private var lastTurn: Long? = null

  /** コマの変わり方を入れる。 */
  fun settle(change: Double, replaced: Boolean, nowMs: Long): Settled {
    if (change >= MOVED || replaced) {
      moving = true
      return Settled.NONE
    }
    if (!moving || change >= SETTLED) return Settled.NONE
    moving = false
    val soon = lastTurn?.let { nowMs - it < MIN_GAP_MS } == true
    lastTurn = nowMs
    return if (soon) Settled.SOON else Settled.TURN
  }

  fun reset() {
    moving = false
  }

  companion object {
    /** 本文の範囲で、これより多く変われば「動いている」(字の少ないページは PageFrames.replaced でも見る)。 */
    const val MOVED = 0.03

    /** これより少なければ「落ち着いた」。 */
    const val SETTLED = 0.004

    /** 前のめくりからこれより短ければ、続けてめくったのか描き直しなのかを、字が替わったかで見分ける(PageTracker)。 */
    const val MIN_GAP_MS = 1_000L
  }
}

/** 1本の列から呼ぶ(スレッドをまたいで同時に呼ばない)。 */
class PageTracker(private val insets: BodyInsets) {
  sealed interface Event {
    /** 本文の枠が変わった。 */
    data class Text(val rect: TextRect) : Event

    /** めくった(Text のあと、Page の前に来る)。 */
    data object Turn : Event

    /** 新しいページが落ち着いた。本文を読むのはここから。 */
    data class Page(val rect: TextRect) : Event

    /** 本のページでない画面に替わった(読み終えた画面・ページの一覧など)。[sideways]: 本の書き方と違う向きの字の画面。 */
    data class Other(val sideways: Boolean) : Event
  }

  private var prev: GrayFrame? = null

  /** 最後に読ませたページのコマ(前から外れて戻ったときに、同じページを読み直さない)。 */
  var pageFrame: GrayFrame? = null
    private set

  /** 始めた本だと確かめられた、いちばん新しいページのコマ。本を確かめられない間にめくったかは、これと比べて決める。 */
  private var base: GrayFrame? = null

  /** 読書アプリは前にあるまま、見るのを止めていた(本を確かめられない・撮れない・渡したページを使えなかった)。 */
  private var held = false

  /** この本の書き方(縦書きか)と地の明るさ。最初のページで決める。 */
  var vertical: Boolean? = null
    private set
  private var background: Int? = null

  /** 始めた本だと確かめられたページで決めた書き方と地の明るさ(確かめで弾いた画面で決めたものは、ここに戻す)。 */
  private var sureVertical: Boolean? = null
  private var sureBackground: Int? = null
  private var sureBacked = false

  /** 地の明るさを、2ページ続けて見て決めたか(1ページだけなら、暗い表紙かもしれない)。 */
  private var backed = false

  /** めくったら白い画面になった時刻(白いページか、次のページが出るまでの間か、まだ分からない)。 */
  private var whiteSince: Long? = null

  /** 下の帯のページの表示が進んでいた(めくりを見落としたかもしれない)。 */
  private var advanced = false

  /** 地の明るさの違う画面が続いた回数と、その明るさ(続けば、本人が地の色を替えたとみなす)。 */
  private var oddBackground = 0
  private var oddCount = 0
  private val detector = TurnDetector()

  /** 下の帯のページの番号が、最後のページか(渡す側が入れる)。 */
  var atEnd = false

  /** いまの本文の枠(まだ測っていなければ null)。 */
  var rect: TextRect? = null
    private set

  /** 比べ直した時刻と、まだ2枚続けて同じコマが来ていないか。 */
  private var since: Long? = null
  private var unsettled = false

  /** 最後に知らせたページを、もう一度知らせるか。 */
  private var again = false

  /** いまのページを読み直した回数(読み取りの失敗)。 */
  private var retries = 0

  /** 読書アプリが前に無くなった。戻ったら、そのときのコマから比べ直す(離れている間に替わったページは、めくりに数えない)。 */
  fun lost() {
    hold()
    held = false
    base = null
  }

  /**
   * 読書アプリは前にあるが、見られない。また見られるようになって、ページが替わっていたら、めくり1回とする(何回めくったかは
   * 分からない)。
   */
  fun hold() {
    prev = null
    whiteSince = null
    advanced = false
    detector.reset()
    held = true
  }

  /** 最後に見たコマが、本の地を半分ほど暗く覆った画面か(地の暗い本では、見分けられないので null)。 */
  val dimmed: Boolean?
    get() {
      val p = prev ?: return null
      val bg = background?.takeIf { it >= 128 } ?: return null
      return PageFrames.isDimmed(p, base, bg, insets, top = false)
    }

  /** 下の帯のページの表示が、最後に確かめたページから少し進んだ(戻った)。画面の字も替わっていれば、めくりとして出す。 */
  fun placeAdvanced() {
    advanced = true
  }

  /** めくりの動きの途中か(落ち着くのを待っている)。 */
  val moving: Boolean get() = detector.moving || (unsettled && prev != null)

  /** 渡したページを使えなかった(始めた本だと確かめられなかった)。次に落ち着いたコマを、もう一度ページとして出す。 */
  fun forget() {
    hold()
    pageFrame = null
    vertical = sureVertical
    background = sureBackground
    backed = sureBacked
    oddCount = 0
  }

  /**
   * 渡したページは、始めた本のものだった。ここで決めた書き方と地の明るさを、この本のものとする。
   * 返すのは、前に確かめたページからめくったと言えるか。めくりは見つけたときに直前の1枚と比べて決めるが、その1枚があとで
   * 捨てられていることがある(一覧をページと取り違え、確かめている間に元のページへ戻った)。
   */
  fun confirm(frame: GrayFrame?): Boolean {
    sureVertical = vertical
    sureBackground = background
    sureBacked = backed
    val before = base
    base = frame
    return before == null || frame == null || isTurn(before, frame)
  }

  /**
   * めくりと見つけたコマは一覧で、確かめる1枚を撮ったときにはもう閉じていたか: ページの番号が前のまま([samePlace])・コマの上の帯の
   * 明るさが前に確かめたページと違う・撮った直後にはもうそのコマでない([still] でない)、の3つがそろったとき。
   * そうなら forget し、次に落ち着いたコマを、前に確かめたページと比べて決める。
   */
  fun wasList(frame: GrayFrame?, samePlace: Boolean, still: Boolean): Boolean {
    val before = base
    return samePlace && !still && before != null && frame != null && PageFrames.topChanged(before, frame, insets)
  }

  /** 書き方を決め直す(違う向きの画面が、始めた本のページだと確かめられた)。次に落ち着いたコマで決め、ページとして出す。 */
  fun redecide() {
    sureVertical = null
    sureBackground = null
    sureBacked = false
    forget()
  }

  /** 最後に知らせたページのままか。 */
  fun shows(frame: GrayFrame): Boolean = PageFrames.samePage(pageFrame, frame, insets)

  /** 知らせたページを読めなかった(撮る間に表示が動いた)。同じページが落ち着いていたら、もう一度出す(めくりではない)。 */
  fun readAgain() {
    again = true
  }

  /** 知らせたページの字を読み取れなかった。もう一度出す(1ページに2回まで。読めないページを休みなく読み直さない)。 */
  fun retry(): Boolean {
    if (retries >= MAX_RETRIES) return false
    retries++
    again = true
    return true
  }

  /** コマを1枚渡す。撮れなかったら null。返すのは、起きた順の出来事。 */
  fun feed(frame: GrayFrame?, nowMs: Long): List<Event> {
    if (frame == null) {
      hold()
      return emptyList()
    }
    return look(frame, nowMs).also { prev = frame }
  }

  private fun look(frame: GrayFrame, nowMs: Long): List<Event> {
    val p = prev
    if (p == null || !p.sameSize(frame)) {
      detector.reset()
      // 前にあるまま見られなかっただけなら、画面の描き直しは無い。続けてのめくりをすぐ数える
      if (!(held && base?.sameSize(frame) == true)) since = nowMs
      unsettled = true
      return emptyList()
    }
    val moved = PageFrames.change(p, frame, insets)
    val replaced = PageFrames.replaced(p, frame, insets)
    val still = moved < TurnDetector.SETTLED && !replaced
    if (unsettled) {
      if (!still) return emptyList()
      unsettled = false
      if (shows(frame)) base = pageFrame
      val turned = held && base?.let { isTurn(it, frame) } == true
      held = false
      // 戻ったら(見られるようになったら)もう読み終えた画面だった、もある。ページでない画面なら知らせる
      return accept(frame, turn = turned, changed = true)
    }
    val known = rect
    if (again && still && known != null && shows(frame)) {
      again = false
      detector.reset()
      return listOf(Event.Page(known))
    }
    val settled = detector.settle(moved, replaced, nowMs)
    if (settled == TurnDetector.Settled.NONE) {
      if (detector.moving || moved >= TurnDetector.SETTLED) {
        whiteSince = null
        return emptyList()
      }
      if (whiteSince?.let { nowMs - it >= WHITE_MS } == true) { // 白いままなので、白いページ
        whiteSince = null
        return accept(frame, turn = (pageFrame ?: base)?.let { isTurn(it, frame) } ?: true, changed = true)
      }
      return if (advanced) missed(frame) else emptyList()
    }
    if (since?.let { nowMs - it < GRACE_MS } == true) return accept(frame, turn = false, changed = true)
    if (wentWhite(frame)) {
      whiteSince = nowMs
      return emptyList()
    }
    // めくったのは、前のページの字が別の字に替わったときだけ。字が残っていれば、字を選んだ・色を付けた・消した・描き足した。
    // どちらでも新しい中身は渡す(前のページの字のまま次のめくりまで過ごさない)。
    // 渡したページを使えなかったあと(一覧が開く途中をページと取り違えた)は、最後に確かめたページと比べる
    val turned = (pageFrame ?: base)?.let { isTurn(it, frame) } ?: true
    return accept(frame, turn = turned, changed = turned || settled == TurnDetector.Settled.TURN)
  }

  /**
   * 字のあるページから、地の明るさはそのままで白い画面に替わったか。次のページが出るまでの間かもしれないので、受けずに少し待つ。
   */
  private fun wentWhite(frame: GrayFrame): Boolean {
    val p = pageFrame ?: return false
    if (PageFrames.ink(frame, insets) >= PageFrames.FEW_INK || PageFrames.ink(p, insets) < PageFrames.FEW_INK) return false
    return background?.let { abs(PageFrames.background(frame) - it) <= PageFrames.BACKGROUND_SHIFT } ?: true
  }

  /**
   * ページの表示は進んだのに、めくりに気づいていない。字の少ないページどうしで、同じ位置に同じ字が残った(「第一部」→「第二部」)。
   * 大きく違う画面は、ふつうの見分けに任せる(一覧など)。
   */
  private fun missed(frame: GrayFrame): List<Event> {
    advanced = false
    val p = pageFrame ?: return emptyList()
    if (PageFrames.change(p, frame, insets) >= TurnDetector.MOVED || !PageFrames.touched(p, frame, insets)) return emptyList()
    pageFrame = null
    return accept(frame, turn = true).also { if (it.isEmpty()) pageFrame = p }
  }

  /** 前のページの字が消え、いまのページの字が新しく現れたか。濃い色で選ぶと選んだ所も字に見えるので、両側から見る。 */
  private fun isTurn(a: GrayFrame, b: GrayFrame): Boolean = PageFrames.replaced(a, b, insets) && PageFrames.replaced(b, a, insets)

  /**
   * 落ち着いたコマを受ける。新しいページなら枠と(めくりなら)めくりとページを、ページでない画面に替わったなら Other を返す。
   * [changed]: 画面が大きく替わって落ち着いた(字を選んだだけなどではない)。
   */
  private fun accept(frame: GrayFrame, turn: Boolean, changed: Boolean = false): List<Event> {
    if (!isPage(frame)) {
      // 読書アプリの一覧や読み終えた画面に替わった(そこから同じページに戻ったのは数えない)
      if (!changed || shows(frame)) return emptyList()
      return listOf(Event.Other(sideways = !isCovered(frame) && PageFrames.isPage(frame, insets, vertical = null, background = background, last = pageFrame)))
    }
    val out = ArrayList<Event>()
    PageFrames.textRect(frame, insets)?.let { seen ->
      if (seen.sure && vertical == null) vertical = seen.vertical
      val r = if (seen.sure) seen else seen.copy(vertical = vertical ?: seen.vertical)
      // 枠はめくるたびに少し替わる(字の少ないページ)。知らせるのは大きく替わったときだけ
      if (!r.near(rect)) out += Event.Text(r)
      rect = r
    }
    if (turn) out += Event.Turn
    if (background == null) {
      background = PageFrames.background(frame)
    } else if (base?.let { !PageFrames.samePage(it, frame, insets) } == true) {
      backed = true
    }
    pageFrame = frame
    advanced = false
    again = false
    retries = 0
    rect?.let { out += Event.Page(it) }
    return out
  }

  /** 落ち着いたコマが新しいページか(PageFrames.isPage)。地の明るさの違う画面が3回続いたら、地の色を替えたとみなして受ける。 */
  private fun isPage(frame: GrayFrame): Boolean {
    val bg = PageFrames.background(frame)
    val usual = background
    if (usual != null && !backed && bg - usual > PageFrames.BACKGROUND_SHIFT) {
      // 最初の1ページだけが暗かった(表紙)。書き方も、このページから決め直す(読み終えた画面は暗くなるほうなので、これには入らない)
      background = bg
      vertical = null
      oddCount = 0
    } else if (usual != null && abs(bg - usual) > PageFrames.BACKGROUND_SHIFT) {
      oddCount = if (oddCount > 0 && abs(oddBackground - bg) <= 10) oddCount + 1 else 1
      oddBackground = bg
      if (oddCount >= 3) {
        background = bg
        oddCount = 0
      }
    } else {
      oddCount = 0
    }
    // 読み終えた画面に明るい札が大きく重なると、いちばん多い明るさは本と同じになる
    return !isCovered(frame) && PageFrames.isPage(frame, insets, vertical, background, last = pageFrame)
  }

  /** 本のページを暗く覆った画面か。途中のページでは、上の帯まで暗いときだけ(両端が灰色のページを落とさない)。 */
  private fun isCovered(frame: GrayFrame): Boolean {
    val bg = background?.takeIf { it >= 128 } ?: return false
    return PageFrames.isDimmed(frame, base, bg, insets, top = !atEnd) == true
  }

  companion object {
    private const val GRACE_MS = 2_000L
    private const val MAX_RETRIES = 2

    /** 白い画面のままなら、これだけ待って白いページとする。 */
    private const val WHITE_MS = 1_000L
  }
}
