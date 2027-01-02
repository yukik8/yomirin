// よみりんの窓で開いた本の計測(#75)。撮った本の PageFlow にあたる所で、核と本の上の絵へ同じ合図を送る。
// 窓が知っている事実(どのページの絵が出たか)をそのまま渡すので、1枚も撮らず、めくりを推し量らない。
//   1. めくりと字は、そのページの絵が出てから渡す(重いページの絵を待つ間に、見えていないページを読んだことにしない)
//   2. 渡す前に、始めた本の窓が前にあるかを確かめる。無ければ渡さず、戻ってから、いま見えているページを渡す
//   3. 演出を描かない枠は、字の所ではなく紙の全部(番号・注・図の上にも描かない)

import CoreGraphics
import Foundation

@MainActor
public final class BookFlow {
  enum Event: Equatable {
    /// そのページの絵が出た
    case shown(Int)
    /// めくった先の絵が来ないので、前のページを外して白い紙にした
    case blank
    /// 窓の大きさが替わって、紙の場所が替わった
    case moved
    /// 最後のページから、さらに進もうとした
    case past
  }

  private struct Live {
    let pass: CaptureGate.Pass
    let session: String
    let window: BookWindowController
  }

  private let driver: SessionDriver
  private let core: SessionDriver.Core
  private let send: PageFlow.Send
  private var live: Live?
  private var queue: [Event] = []
  private var draining = false
  /// 絵に渡した、いちばん新しいページ(渡していなければ nil)
  private var given: Int?
  /// 絵に渡した枠と、その1枚の組み方(Leaf.form)
  private var framed: TextRect?
  private var form = 0
  /// 始めたときに、まだページの絵が出ていなかった
  private var waited = false
  /// いまのページを標本にしないと、絵に伝えた(待った時間が読んだ時間に入る・途中で組み直して、見えている字が替わった)
  private var skipping = false
  /// そのページの字(窓の大きさが替わったら、場所だけ直して渡し直す)
  private var read: (index: Int, page: ReadPage)?
  private var reading: Task<Void, Never>?
  /// 待っているものが無いか(テスト用)
  var idle: Bool { queue.isEmpty && !draining && reading == nil }

  public init(driver: SessionDriver, core: @escaping SessionDriver.Core, send: @escaping PageFlow.Send) {
    self.driver = driver
    self.core = core
    self.send = send
  }

  /// セッションが始まった。
  public func start(_ window: BookWindowController) {
    stop()
    guard let pass = driver.live?.pass, let session = driver.sessionID else { return }
    live = Live(pass: pass, session: session, window: window)
    window.onEvent = { [weak self] in self?.take($0) }
    if let i = window.shown { take(.shown(i)) } else { waited = true }
  }

  /// 終わった。待っている分は捨てる。
  public func stop() {
    live?.window.onEvent = nil
    live = nil
    queue = []
    (given, framed, waited, skipping) = (nil, nil, false, false)
    read = nil
    reading?.cancel()
    reading = nil
  }

  /// 本の窓が前に戻ってきた。離れている間に替わったページか、窓の大きさがあれば渡す。
  public func returned() {
    guard let w = live?.window, let i = w.shown else { return }
    if i != given { take(.shown(i)) } else if frame != framed || w.leaf?.form != form { take(.moved) }
  }

  /// 重ねた絵が動き始め、設定をたずねてきた。それまでに送った合図は捨てられていることがあるので、いまのページの分を渡し直す
  /// (枠は設定の返事に入る。絵は、同じページの字と「最後のページ」を2回受け取っても、1回と数える)。
  public func resend() {
    guard let l = live, let given else { return }
    if skipping { send(l.session, ["type": "rs_visible", "on": false]) }
    if l.window.leaf?.id == given, l.window.leaf?.isLast == true { send(l.session, ["type": "rs_book_end"]) }
    if let read, read.index == given { sendPage(read.page, l) }
  }

  private func take(_ e: Event) {
    queue.append(e)
    guard !draining else { return }
    draining = true
    Task {
      while !queue.isEmpty { await handle(queue.removeFirst()) }
      draining = false
    }
  }

  private func handle(_ e: Event) async {
    guard let l = live else { return }
    guard await isHere(l) else {
      // 前に無い間に替わったページ。戻ったら(returned)渡す
      if live?.pass == l.pass, case .shown(let i) = e, i != given {
        given = nil
        drop()
        send(l.session, ["type": "rs_page_gone"])
      }
      return
    }
    switch e {
    case .shown(let i):
      guard let leaf = l.window.leaf, i == leaf.id else { return } // もう次のページに替わった
      guard i != given else { return move(l) } // 絵を待つ間に、元のページへ戻った
      let turned = given != nil
      (given, form) = (i, leaf.form)
      skipping = waited && !turned
      waited = false
      drop()
      sendFrame(l)
      if skipping { send(l.session, ["type": "rs_visible", "on": false]) }
      if turned {
        AppModel.debug("めくり")
        _ = try? await core("onTurn", [l.pass.windowID, l.session])
        guard live?.pass == l.pass else { return }
      }
      if leaf.isLast { send(l.session, ["type": "rs_book_end"]) }
      readPage(leaf, l)
    case .blank:
      // 待つ時間を、前のページを読んだ時間に入れない(絵は、離脱を挟んだページと同じく標本にしない。核の離脱には数えない)
      send(l.session, ["type": "rs_visible", "on": false])
    case .moved:
      if given != nil { move(l) }
    case .past:
      if let leaf = l.window.leaf, leaf.isLast, given == leaf.id { send(l.session, ["type": "rs_book_end_screen"]) }
    }
  }

  /// 紙の場所が替わっていれば、枠と字の場所だけを渡し直す(同じ知らせが重なって来ても1回)。
  /// 組み直して見えている字が替わったら、字も取り直す。めくりではないが、読んだ字の数が決まらないので標本にはしない。
  private func move(_ l: Live) {
    if let leaf = l.window.leaf, leaf.id == given, leaf.form != form {
      (form, skipping) = (leaf.form, true)
      drop()
      sendFrame(l)
      send(l.session, ["type": "rs_visible", "on": false])
      if leaf.isLast { send(l.session, ["type": "rs_book_end"]) }
      return readPage(leaf, l)
    }
    guard frame != framed else { return }
    sendFrame(l)
    if let read, read.index == given { sendPage(read.page, l) }
  }

  /// 始めた本の窓が前にあるか。nil は、確かめる間に前の窓の知らせが重なった印なので、もう一度見る。
  private func isHere(_ l: Live) async -> Bool {
    for _ in 0..<5 {
      let v = await driver.check(fresh: true)
      guard live?.pass == l.pass else { return false }
      if let v { return v == .same }
    }
    return false
  }

  private func drop() {
    reading?.cancel()
    reading = nil
    read = nil
  }

  private func readPage(_ leaf: Leaf, _ l: Live) {
    reading = Task { [weak self] in
      let p = try? await l.window.book.read(leaf)
      guard !Task.isCancelled, let self, live?.pass == l.pass, given == leaf.id, form == leaf.form else { return }
      reading = nil
      guard let p else { return AppModel.debug("本文を読み取れなかった(このページは読まない)") }
      AppModel.debug("ページを読んだ: \(p.lines.count) 行・\(p.ms) ms")
      read = (leaf.id, p)
      sendPage(p, l)
    }
  }

  /// 演出を描かない枠(いまの紙)
  var frame: TextRect? {
    guard let w = live?.window else { return nil }
    let r = w.sheet
    return TextRect(left: r.minX, top: r.minY, right: r.maxX, bottom: r.maxY, vertical: w.book.rightToLeft ?? false)
  }

  private func sendFrame(_ l: Live) {
    framed = frame
    if let frame { send(l.session, ["type": "rs_text", "rect": frame.dict]) }
  }

  /// 字の箱を、ページの中の pt から、窓の中の pt(左上が原点)に直して渡す。
  private func sendPage(_ page: ReadPage, _ l: Live) {
    guard let size = l.window.view.page, size.width > 0 else { return }
    let r = l.window.sheet, k = r.width / size.width
    var page = page
    for i in page.lines.indices {
      let b = page.lines[i].box
      page.lines[i].box = CGRect(x: r.minX + b.minX * k, y: r.minY + b.minY * k, width: b.width * k, height: b.height * k)
    }
    send(l.session, ["type": "rs_page", "page": page.dict])
  }
}
