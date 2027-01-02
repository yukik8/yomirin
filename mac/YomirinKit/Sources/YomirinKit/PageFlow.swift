// 撮ったコマで見つけためくりと新しいページを、始めた本のものだと確かめてから、核と本の上の絵へ渡す(#75)。
//   1. めくり・新しいページのたびに、窓全体をもう1枚撮る。その1枚で本を確かめ(SessionDriver.verify)、確かめた同じ1枚から
//      本文を読む。だから、読んだ字が別の本や一覧のものだった、は起きない(窓の題で見分けるアプリは、撮ったあとの題で見る)
//   2. 確かめられなければ、めくりも数えず、字も読まず、絵には「いまのページは分からない」と伝える
//   3. 字を読んでいる間に、終わった・本が替わった・前から外れた・次のページになったら、読んだ字を捨てる
//      (前から外れただけなら、同じページに戻ったときに読み直す)
// 絵と字はメモリの中だけ。

import CoreGraphics
import Foundation

@MainActor
public final class PageFlow {
  public typealias Read = @MainActor (_ shot: Shot, _ text: TextRect) async throws -> ReadPage
  /// 本の上の絵へ(そのセッションの絵にだけ届ける)
  public typealias Send = @MainActor (_ session: String, _ msg: [String: Any]) -> Void

  private struct Batch {
    let pass: CaptureGate.Pass
    let session: String
    let events: [PageTracker.Event]
    let number: Int
    /// 知らせたページのコマ(確かめられたら、次のめくりを見分ける基準にする)
    let frame: GrayFrame?
    let layout: Int
    /// 読み終えた画面らしいか(分からなければ nil)
    let dimmed: Bool?
    /// 欄の幅が替わったための比べ直しの間か(PageWatcher.recast)
    let recast: Bool
  }

  private let driver: SessionDriver
  public let watcher: PageWatcher
  private let core: SessionDriver.Core
  private let read: Read
  private let send: Send
  private var queue: [Batch] = []
  private var draining = false
  /// 待っているものが無いか(テスト用)
  var idle: Bool { queue.isEmpty && running == 0 && next == nil }
  /// 走っているものの数(やめた計測の、まだ返らないものも数える)
  private var running = 0
  /// いちばん新しいページの番号(古いページの字を捨てる)
  private var latest = 0
  private var reading = false
  private var next: (Batch, Shot, TextRect)?
  /// 下の帯のページ表示が、最後のページか
  private var atLastPage = false
  /// 下の帯のページ表示(無ければ nil)と、最後に確かめた画面のときのページ表示
  private var place: Int?
  private var seenPlace: Int?
  /// いまの欄の幅で組まれ、落ち着いたページと一緒に読めた番号(まだなら nil)。番号は組み直しでも替わりうるので、前の幅のときの番号とは比べない
  private var castPlace: Int?
  /// castPlace と一緒に見えていたコマ。番号だけが遅れて替わった・番号を読み違えたのを、めくりと取り違えないため、本文の字も比べる
  private var castFrame: GrayFrame?
  /// 本の書き方と違う向きの画面が、始めた本の進んだページだと確かめられた回数(本の書き方のページを見たら 0 に戻す)
  private var sideways = 0
  /// 横に開いた欄(注釈)の幅と、それが替わって本文が組み直された回数
  private var pane: CGFloat = 0
  private var layout = 0
  /// そのうち、ページの表示が毎回進んで続いた数
  private var inRow = 0
  /// stop のたびに増やす(前の計測で待ったままのものが、次の計測の列と読みを止めない)
  private var generation = 0
  /// 1ページの文字認識を待つ長さ(ふつうは 1〜2 秒)
  var readLimit: Duration = .seconds(20)
  /// やめた(終わり・始め直し)
  public var onStop: (() -> Void)?

  public init(
    driver: SessionDriver, core: @escaping SessionDriver.Core, send: @escaping Send,
    read: @escaping Read = { try await PageReader.read($0, text: $1) }
  ) {
    self.driver = driver
    self.core = core
    self.send = send
    self.read = read
    watcher = PageWatcher(gate: driver.gate)
    watcher.onEvents = { [weak self] pass, events in self?.take(pass, events) }
    driver.onStop = { [weak self] in self?.stop() }
    driver.onLost = { [weak self] in self?.lost() }
    driver.onBands = { [weak self] info in self?.bandsRead(info) }
    driver.isMoving = { [weak self] in self?.watcher.moving ?? false }
  }

  /// セッションが始まった。
  public func start(insets: BodyInsets, timer: Bool = true) {
    stop()
    guard let pass = driver.live?.pass else { return }
    watcher.start(pass, insets: insets, timer: timer, isInFront: { [weak self] in self?.driver.isInFront(pass) ?? false }) { [weak self] in
      guard let self else { return false }
      // 読み終えた画面にはページの表示が無く、本を確かめられない。最後のページのあとだけは、離れたと決まるまで見る
      return self.driver.isHere(pass) || (self.atLastPage && self.driver.isInFront(pass))
    }
  }

  /// 終わった。待っている分は撮りも読みもせずに捨てる。
  public func stop() {
    watcher.stop()
    queue = []
    next = nil
    latest += 1
    atLastPage = false
    (place, seenPlace, castPlace, castFrame, sideways, inRow) = (nil, nil, nil, nil, 0, 0)
    pane = 0
    layout += 1
    generation += 1
    draining = false
    reading = false
    onStop?()
  }

  /// 始めた本の画面だと言えなくなった。
  public func lost() {
    (castPlace, castFrame) = (nil, nil)
    if driver.hasLeft { watcher.lost() }
    if let session = driver.sessionID { send(session, ["type": "rs_visible", "on": false]) }
  }

  /// 帯を読んだ。最後のページに着いたら、本の上の絵に知らせる(フィナーレは次の「読み終えた」画面で)。
  public func bandsRead(_ info: BookBands.Info) {
    place = info.page
    // 見回りで読んだページの表示が進んでいるのに、めくりに気づいていない。番号の読み違い(11 → 1)で数えないよう、近いときだけ
    if !draining, Self.advanced(seenPlace, place) { watcher.placeAdvanced() }
    if let p = info.pane, abs(p - pane) > 16 { // 字の位置の読みの揺れより大きく替わった
      AppModel.debug("横の欄: \(Int(pane)) → \(Int(p)) pt(組み直しはめくりに数えない)")
      pane = p
      (castPlace, castFrame) = (nil, nil)
      layout += 1
      watcher.setPane(p)
    }
    guard let session = driver.sessionID, let page = info.page, let total = info.total else { return }
    let last = page >= total
    guard last != atLastPage else { return }
    atLastPage = last
    watcher.atEnd(last)
    if last {
      AppModel.debug("最後のページに着いた")
      send(session, ["type": "rs_book_end"])
    }
  }

  /// 1回のめくりでページの表示が進む(戻る)範囲か
  private static func advanced(_ from: Int?, _ to: Int?) -> Bool {
    guard let from, let to else { return false }
    return (1...3).contains(abs(to - from))
  }

  func take(_ pass: CaptureGate.Pass, _ events: [PageTracker.Event]) {
    guard let session = driver.sessionID, driver.live?.pass == pass else { return }
    if !events.contains(where: \.isOther) { latest += 1 } // 一覧などを開いただけなら、読みかけのページはいまのページのまま
    queue.append(Batch(pass: pass, session: session, events: events, number: latest, frame: watcher.shown, layout: layout, dimmed: watcher.dimmed, recast: watcher.recast))
    guard !draining else { return }
    draining = true
    Task { await drain(generation) }
  }

  private func drain(_ g: Int) async {
    running += 1
    defer { running -= 1 }
    while g == generation, !queue.isEmpty { await handle(queue.removeFirst()) }
    if g == generation { draining = false }
  }

  private func handle(_ b: Batch) async {
    guard driver.gate.isOpen(b.pass) else { return }
    if b.events.contains(where: \.isOther) {
      // 本のページでない画面。最後のページのあとなら読み終えた。途中なら、見ていた間を標本にしない
      var finished = atLastPage
      if finished { // 最後のページで一覧や検索を開いただけなら、読み終えた画面ではない(フィナーレを使い切らない)
        if let shot = try? await driver.gate.shoot(b.pass, .whole(pxPerPt: nil)) { _ = await driver.verify(shot, b.pass) }
        guard driver.gate.isOpen(b.pass) else { return }
        // 一覧らしいが本を確かめられない画面もある。地の明るい本では、地を半分ほど暗く覆った画面だけを、読み終えた画面とする
        finished = !driver.isAside && b.dimmed != false
      }
      send(b.session, finished ? ["type": "rs_book_end_screen"] : ["type": "rs_visible", "on": false])
      if !finished, b.events.contains(.other(sideways: true)) { await lookSideways(b) }
      return
    }
    let shot = try? await driver.gate.shoot(b.pass, .whole(pxPerPt: nil))
    // この1枚が、見つけたときのページのものか。撮った直後のコマで見る(本を確かめたあとだと、撮るときだけ次のページで、確かめている間に
    // 戻ったときに、次のページの字を付けてしまう)。めくりを数えるのを遅らせないよう、本の確かめと並べて撮る
    let still = Task { await watcher.stillShowing(b.pass, b.frame) }
    guard driver.gate.isOpen(b.pass) else { return }
    guard let shot, await driver.verify(shot, b.pass) else {
      guard driver.gate.isOpen(b.pass) else { return }
      AppModel.debug("ページを使わない(始めた本だと確かめられない)")
      watcher.forget()
      (castPlace, castFrame) = (nil, nil)
      latest += 1 // 前のページの読みかけも使わない
      send(b.session, ["type": "rs_page_gone"])
      return
    }
    // 欄の開け閉めで組み直されたコマだった。欄を外したコマで、ページとして出し直される
    guard b.layout == layout else {
      // 組み直しはもう済んで落ち着いていたなら、この1枚の番号が、組み直したページの番号
      let (now, number) = (layout, place)
      if await still.value, now == layout, driver.gate.isOpen(b.pass) { (castPlace, castFrame) = (number, watcher.looked) }
      return
    }
    // 始めた本だと確かめたのは、この1枚。見つけたコマのほうは、もう閉じた一覧だったかもしれない(Kindle で一覧から注釈の欄を開くと、
    // 欄だけが先に出た途中の画面が 0.1 秒ほど挟まり、幅も読めない)。ページの番号も前のままなら、まだめくりと決めない。
    // 次に落ち着いたコマを、前に確かめたページと比べて決める。めくってすぐ戻したときは、コマがふつうのページなので、数える
    if b.events.contains(.turn), let place, place == seenPlace, watcher.wasList(b.pass, b.frame, samePlace: true, still: await still.value) {
      guard driver.gate.isOpen(b.pass) else { return }
      watcher.forget()
      latest += 1
      send(b.session, ["type": "rs_page_gone"])
      return
    }
    // ページの表示が進んでいれば、同じ位置に同じ字が残るページへのめくりでも、めくり
    let moved = watcher.confirm(b.pass, b.frame) || Self.advanced(seenPlace, place)
    // 欄の開け閉めのすぐあとの大きな変化は、描き直しと見分けられず、めくりとして知らせて来ない。組み直したページから番号が
    // 進んで(戻って)いて、本文の字も替わっていれば、めくり
    let late = b.recast && !b.events.contains(.turn) && Self.advanced(castPlace, place) && watcher.replaced(castFrame, b.frame)
    let (now, number) = (layout, place)
    (castPlace, castFrame) = (nil, nil)
    seenPlace = place
    (sideways, inRow) = (0, 0)
    for e in b.events {
      switch e {
      case .text(let r): send(b.session, ["type": "rs_text", "rect": r.dict])
      case .turn:
        guard moved else { break } // 比べた1枚が捨てられていた。前に確かめたページのまま
        AppModel.debug("めくり")
        _ = try? await core("onTurn", [b.pass.windowID, b.session])
      case .page(let r):
        if late {
          AppModel.debug("めくり(欄の開け閉めのすぐあと。番号で決めた)")
          _ = try? await core("onTurn", [b.pass.windowID, b.session])
        }
        if await still.value {
          if now == layout { (castPlace, castFrame) = (number, b.frame) }
          readLater(b, shot, r)
        } else {
          watcher.readAgain(b.pass)
        }
      case .other: break
      }
    }
  }

  /// 本の書き方と違う向きの字の画面に替わった。ページの一覧か、書き方を決めた最初のページ(横書きの扉など)のほうが例外だったか。
  /// 始めた本だと確かめられ続け、その間にページの表示が2回進めば、本のページとみなして書き方を決め直す
  /// (ページの表示から番号を読めない本は、確かめられた画面が3つ続いたら)。
  /// 番号が同じ画面は、同じ番号の続きのページか、一覧か分からない。一覧はいつも横書きなので、縦書きの画面なら続きのページとみて
  /// 数を残す。横書きなら、続けて2回進んだときか、あわせて4回進んだときだけ決め直す(一覧を少し送っただけで、一覧を本文として読まない)。
  private func lookSideways(_ b: Batch) async {
    let shot = try? await driver.gate.shoot(b.pass, .whole(pxPerPt: nil))
    guard let shot, await driver.verify(shot, b.pass), driver.gate.isOpen(b.pass) else {
      (sideways, inRow) = (0, 0)
      return
    }
    guard place == nil || place != seenPlace else {
      inRow = 0
      return
    }
    seenPlace = place
    sideways += 1
    inRow += 1
    let maybeList = watcher.vertical != false
    let enough = place == nil ? sideways >= 3 : inRow >= 2 || sideways >= (maybeList ? 4 : 2)
    guard enough else { return }
    inRow = 0
    sideways = 0
    AppModel.debug("本の書き方を決め直す")
    watcher.redecide(b.pass)
  }

  /// 字を読む(1ページ 1 秒ほど)。めくりを待たせないよう列の外で。読んでいる間に来た分は、いちばん新しいものだけ読む。
  private func readLater(_ b: Batch, _ shot: Shot, _ rect: TextRect) {
    guard !reading else {
      next = (b, shot, rect)
      return
    }
    reading = true
    let g = generation
    running += 1
    Task { [weak self] in
      await self?.readNow(b, shot, rect)
      self?.running -= 1
      guard let self, g == self.generation else { return }
      self.reading = false
      if let (b, shot, rect) = self.next {
        self.next = nil
        self.readLater(b, shot, rect)
      }
    }
  }

  private func readNow(_ b: Batch, _ shot: Shot, _ rect: TextRect) async {
    guard b.number == latest, driver.isHere(b.pass) else { return drop(b) }
    let read = self.read
    guard let page = try? await within(readLimit, { try await read(shot, rect) }) else {
      let again = b.number == latest && watcher.retry(b.pass)
      AppModel.debug("本文を読み取れなかった(\(again ? "読み直す" : "このページは読まない"))")
      return
    }
    guard b.number == latest, driver.isHere(b.pass) else {
      AppModel.debug("読んだページを捨てた(終わった・前から外れた・次のページになった)")
      return drop(b)
    }
    AppModel.debug("ページを読んだ: 列 \(page.columns)・ふりがな \(page.ruby)・列に入らない行 \(page.missed)・読み直し \(page.reread)・\(page.lines.count) 行・\(page.ms) ms")
    send(b.session, ["type": "rs_page", "page": page.dict])
  }

  /// 字を使わなかった。前から外れただけなら(次のページになった・終わった、でなければ)、戻ったときに同じページを読み直す。
  private func drop(_ b: Batch) {
    if b.number == latest { watcher.readAgain(b.pass) }
  }
}
