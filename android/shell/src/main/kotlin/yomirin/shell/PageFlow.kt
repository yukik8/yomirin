// 見つけためくりとページを、始めた本のものかを確かめてから渡す(#79)。Mac の PageFlow.swift にあたる。
//   1. 見つけた順に1つずつ確かめる(verify)。確かめるのは、見つけたコマと同じ1枚から切り出したもの(C)なので、撮り直さない
//   2. 始めた本のページなら、枠 → めくり → 読んだ字の順に渡す。違う・分からないなら、本の上の絵へは何も渡さない
//   3. 字を読むのは列の外で。読んでいる間に、終わった・離れた・次のページになったら、読んだ字を捨てる
//
// 確かめの答えが「分からない」のめくりは、記録にだけ入れる(時間・離脱・θ・読む速さ・要約には使わない。#79 で決めた)。
// Mac は「分からない」も「違う」と同じに扱う。
//
// 絵も字もメモリの中だけ(約束 11)。メソッドは、どれも [scope] の1本のスレッドから呼ぶ。

package yomirin.shell

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** [C] は、確かめと読み取りに使う切り抜き。 */
class PageFlow<C : Any>(
  private val scope: CoroutineScope,
  /** 始めた本のページか。 */
  private val verify: suspend (C?) -> Seen,
  /** 本文を読む。読めなければ null(「0 字のページ」とは言わない)。 */
  private val read: suspend (C, TextRect) -> ReadPage?,
  private val out: Out,
) {
  enum class Seen {
    /** 始めた本のページ。 */
    BOOK,

    /** 始めた本のページではない(一覧・別の本など)。 */
    OTHER,

    /** 分からない。 */
    UNSURE,
  }

  /** 渡す先。[session] は、撮った計測の番号。 */
  interface Out {
    /** めくった。[sure]: 始めた本だと確かめた。偽なら、記録にだけ入れる。 */
    suspend fun turned(session: String, sure: Boolean)

    /** ここから下は、始めた本だと確かめたページだけ。 */
    fun text(session: String, rect: TextRect)

    fun page(session: String, page: ReadPage)

    /** 渡してあったページは、もういまのページではない。 */
    fun gone(session: String)

    /** 字を使わなかった。同じページがまだ見えていれば(戻ったら)、もう一度知らせてほしい。 */
    fun again()
  }

  private class Batch<C>(val events: List<PageTracker.Event>, val cut: C?, val number: Int)

  private var session: String? = null
  private var here = true
  private val queue = ArrayDeque<Batch<C>>()
  private var draining = false

  /** いちばん新しいページの番号(古いページの字を捨てる)。 */
  private var latest = 0

  /** 渡してあるページがあるか。 */
  private var shown = false
  private var reading = false
  private var next: Pair<Batch<C>, TextRect>? = null

  /** start・stop のたびに増やす(前の計測で待ったままのものが、次の計測に混ざらない)。 */
  private var generation = 0

  /** 計測が始まった。 */
  fun start(session: String) {
    stop()
    this.session = session
  }

  /** 計測が終わった。待っている分は、確かめも読みもせずに捨てる。 */
  fun stop() {
    session = null
    here = true
    queue.clear()
    next = null
    draining = false
    reading = false
    shown = false
    latest++
    generation++
  }

  /** 始めた読書アプリが前にあるか。離れたら、読みかけの字を捨てる。 */
  fun reading(on: Boolean) {
    here = on
  }

  /** 見つけたこと。[cut] は、見つけたコマと同じ1枚から切り出したもの(切り出していなければ null)。 */
  fun take(session: String, events: List<PageTracker.Event>, cut: C?) {
    if (session != this.session || events.isEmpty()) return
    if (events.none { it is PageTracker.Event.Other }) latest++ // 一覧などを開いただけなら、読みかけのページはいまのページのまま
    queue += Batch(events, cut, latest)
    if (draining) return
    draining = true
    val g = generation
    scope.launch {
      try {
        while (g == generation) handle(session, queue.removeFirstOrNull() ?: break, g)
      } finally { // 渡す先で失敗しても、次に見つけたときに残りから続ける
        if (g == generation) draining = false
      }
    }
  }

  private suspend fun handle(session: String, b: Batch<C>, g: Int) {
    if (b.events.any { it is PageTracker.Event.Other }) return gone(session) // 本のページでない画面
    val seen = check(b.cut)
    if (g != generation) return
    if (seen != Seen.BOOK) {
      gone(session)
      if (seen == Seen.UNSURE) repeat(b.events.count { it == PageTracker.Event.Turn }) { if (g == generation) out.turned(session, sure = false) }
      return
    }
    for (e in b.events) {
      if (g != generation) return
      when (e) {
        is PageTracker.Event.Text -> {
          shown = true
          out.text(session, e.rect)
        }
        PageTracker.Event.Turn -> out.turned(session, sure = true)
        is PageTracker.Event.Page -> {
          shown = true
          if (b.cut != null) readLater(session, b, e.rect)
        }
        is PageTracker.Event.Other -> Unit
      }
    }
  }

  /** 確かめられなかった・時間がかかりすぎたら「分からない」(記録のめくりを待たせない)。 */
  private suspend fun check(cut: C?): Seen = try {
    withTimeoutOrNull(VERIFY_MS) { verify(cut) } ?: Seen.UNSURE
  } catch (e: CancellationException) {
    throw e
  } catch (_: Exception) {
    Seen.UNSURE
  }

  private fun gone(session: String) {
    latest++ // 前のページの読みかけも使わない
    next = null
    if (!shown) return
    shown = false
    out.gone(session)
  }

  /** めくりを待たせないよう、列の外で読む。読んでいる間に来た分は、いちばん新しいものだけ読む。 */
  private fun readLater(session: String, b: Batch<C>, rect: TextRect) {
    if (reading) {
      next = b to rect
      return
    }
    reading = true
    val g = generation
    scope.launch {
      try {
        readNow(session, b, rect, g)
      } finally {
        if (g == generation) reading = false
      }
      if (g != generation) return@launch
      next?.let { (b, rect) ->
        next = null
        readLater(session, b, rect)
      }
    }
  }

  private suspend fun readNow(session: String, b: Batch<C>, rect: TextRect, g: Int) {
    if (b.number != latest) return
    if (!here) return out.again()
    val page = try {
      withTimeoutOrNull(READ_MS) { read(b.cut!!, rect) }
    } catch (e: CancellationException) {
      throw e
    } catch (_: Exception) {
      null
    }
    if (g != generation || b.number != latest) return
    if (!here) return out.again() // 同じページに戻ったら読み直す
    if (page != null) out.page(session, page)
  }

  companion object {
    /** 1つの確かめを待つ長さ。 */
    const val VERIFY_MS = 1_000L

    /** 1ページの字を待つ長さ(Mac と同じ)。 */
    const val READ_MS = 20_000L
  }
}
