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
  }

  private let driver: SessionDriver
  public let watcher: PageWatcher
  private let core: SessionDriver.Core
  private let read: Read
  private let send: Send
  private var queue: [Batch] = []
  private var draining = false
  /// 待っているものが無いか(テスト用)
  var idle: Bool { queue.isEmpty && !draining && !reading && next == nil }
  /// いちばん新しいページの番号(古いページの字を捨てる)
  private var latest = 0
  private var reading = false
  private var next: (Batch, Shot, TextRect)?
  /// 下の帯のページ表示が、最後のページか
  private var atLastPage = false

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
  }

  /// セッションが始まった。
  public func start(insets: BodyInsets, timer: Bool = true) {
    stop()
    guard let pass = driver.live?.pass else { return }
    watcher.start(pass, insets: insets, timer: timer) { [weak self] in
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
  }

  /// 始めた本の画面だと言えなくなった。
  public func lost() {
    if let session = driver.sessionID { send(session, ["type": "rs_visible", "on": false]) }
  }

  /// 帯を読んだ。最後のページに着いたら、本の上の絵に知らせる(フィナーレは次の「読み終えた」画面で)。
  public func bandsRead(_ info: BookBands.Info) {
    guard let session = driver.sessionID, let page = info.page, let total = info.total else { return }
    let last = page >= total
    guard last != atLastPage else { return }
    atLastPage = last
    if last {
      AppModel.debug("最後のページに着いた")
      send(session, ["type": "rs_book_end"])
    }
  }

  func take(_ pass: CaptureGate.Pass, _ events: [PageTracker.Event]) {
    guard let session = driver.sessionID, driver.live?.pass == pass else { return }
    if !events.contains(.other) { latest += 1 } // 一覧などを開いただけなら、読みかけのページはいまのページのまま
    queue.append(Batch(pass: pass, session: session, events: events, number: latest))
    guard !draining else { return }
    draining = true
    Task { await drain() }
  }

  private func drain() async {
    while !queue.isEmpty { await handle(queue.removeFirst()) }
    draining = false
  }

  private func handle(_ b: Batch) async {
    guard driver.gate.isOpen(b.pass) else { return }
    if b.events.contains(.other) {
      // 本のページでない画面。最後のページのあとなら読み終えた。途中なら、見ていた間を標本にしない
      send(b.session, atLastPage ? ["type": "rs_book_end_screen"] : ["type": "rs_visible", "on": false])
      return
    }
    let shot = try? await driver.gate.shoot(b.pass, .whole(pxPerPt: nil))
    guard driver.gate.isOpen(b.pass) else { return }
    guard let shot, await driver.verify(shot, b.pass) else {
      guard driver.gate.isOpen(b.pass) else { return }
      AppModel.debug("ページを使わない(始めた本だと確かめられない)")
      watcher.forget()
      latest += 1 // 前のページの読みかけも使わない
      send(b.session, ["type": "rs_page_gone"])
      return
    }
    for e in b.events {
      switch e {
      case .text(let r): send(b.session, ["type": "rs_text", "rect": r.dict])
      case .turn:
        AppModel.debug("めくり")
        _ = try? await core("onTurn", [b.pass.windowID, b.session])
      case .page(let r):
        // 撮るまでに次へめくられていたら、この1枚の字は次のページのもの。見つけたときのページのままのときだけ読む
        if await watcher.stillShowing(b.pass) { readLater(b, shot, r) } else { watcher.readAgain(b.pass) }
      case .other: break
      }
    }
  }

  /// 字を読む(1ページ 1 秒ほど)。めくりを待たせないよう列の外で。読んでいる間に来た分は、いちばん新しいものだけ読む。
  private func readLater(_ b: Batch, _ shot: Shot, _ rect: TextRect) {
    guard !reading else {
      next = (b, shot, rect)
      return
    }
    reading = true
    Task { [weak self] in
      await self?.readNow(b, shot, rect)
      guard let self else { return }
      self.reading = false
      if let (b, shot, rect) = self.next {
        self.next = nil
        self.readLater(b, shot, rect)
      }
    }
  }

  private func readNow(_ b: Batch, _ shot: Shot, _ rect: TextRect) async {
    guard b.number == latest, driver.isHere(b.pass) else { return drop(b) }
    guard let page = try? await read(shot, rect) else { return }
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
