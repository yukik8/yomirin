import CoreGraphics
import Foundation
import Testing
@testable import YomirinKit

/// 作りものの画面 + 本物の核 + めくりと本文の受け渡し。読んだ字は「撮ったときに写っていた本とページ」にする
/// (字がどの本のものかを、行き先のセッションと突き合わせる)。
@MainActor
final class FlowRig {
  let r: Rig
  var flow: PageFlow!
  var sent: [(session: String, type: String, text: String)] = []
  /// 読んだ回数と、読んでいる途中に挟むもの
  var reads = 0
  var duringRead: (() async -> Void)?
  var clock = Date(timeIntervalSince1970: 5_000)
  /// あと何回、読み取りを失敗させるか
  var failReads = 0
  var onRead: ((TextRect) -> Void)?
  private var names: [Int: String] = [:]
  private var seed = 0

  init() async throws {
    r = try await Rig()
    flow = PageFlow(
      driver: r.driver, core: { [weak r] fn, args in try await r?.core.invoke(fn, args) },
      send: { [weak self] session, msg in
        let lines = (msg["page"] as? [String: Any])?["lines"] as? [[String: Any]]
        self?.sent.append((session, msg["type"] as! String, lines?.first?["t"] as? String ?? ""))
      },
      read: { [weak self] shot, rect in
        guard let self else { throw CancellationError() }
        self.reads += 1
        self.onRead?(rect)
        let name = self.names[Int(BookBands.pixels(shot.image, rows: 1)[0])] ?? "?"
        if let f = self.duringRead { await f() }
        if self.failReads > 0 { self.failReads -= 1; throw CancellationError() }
        return ReadPage(vertical: rect.vertical, lines: [ReadLine(text: name, box: CGRect(x: 0, y: 0, width: 10, height: 10))])
      }
    )
  }

  /// 字の画素か(ページごとに違う柄。規則的な柄だと、何ページかごとに同じ絵に戻ってしまう)
  private func ink(_ x: Int, _ y: Int) -> Bool {
    var h = UInt64(x) &* 1_000_003 ^ UInt64(y) &* 10_007 ^ UInt64(seed) &* 0x9E37_79B9_7F4A_7C15
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    return (h ^ (h >> 27)) % 3 == 0
  }

  /// 本のページを見せる(title が nil なら柱の無いページ)
  func show(_ title: String?, page: Int, columns: Int = 8, across: Bool = false, pane: CGFloat = 0, percent: String = "%") {
    seed += 1
    r.screen.show(title, page: page, pane: pane, percent: percent)
    let w = 200, h = 150
    var px = [UInt8](repeating: 250, count: w * h)
    if across { // 横書きの行
      for l in 0..<5 {
        for y in (52 + l * 12)..<(59 + l * 12) { for x in 30..<170 where ink(x, y) { px[y * w + x] = 30 } }
      }
    }
    let side = Int(pane / 2) // 欄は暗い地に白い横書きの字。本文は左へ寄り、組み直される
    for y in 0..<(side > 0 ? h : 0) { for x in (w - side)..<w { px[y * w + x] = (60..<100).contains(y) && x % 3 == 0 && y % 10 < 6 ? 250 : 25 } }
    for c in 0..<(across ? 0 : columns) {
      for y in 52..<115 { for x in (170 - side - c * 14)..<(178 - side - c * 14) where ink(x, y) { px[y * w + x] = 30 } }
    }
    r.screen.scenes[r.screen.scenes.count - 1].frame = GrayFrame(width: w, height: h, pixels: px, scale: 0.5)
    names[r.screen.scenes.count - 1] = "\(title ?? "なし")・\(page)"
  }

  private(set) var hung = false
  /// 次から返らなくする(frame: 見張りのコマ、page: 本文の1枚、band: 帯の文字認識、text: 本文の文字認識)
  func hang(_ at: PageFlowTests.Hang) {
    let forever: () async -> Void = { [weak self] in
      self?.hung = true
      await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
    }
    var n = 0
    switch at {
    case .frame: r.screen.duringShot = forever
    case .page: r.screen.duringShot = { n += 1; if n == 2 { await forever() } }
    case .band: r.screen.duringRead = forever
    case .text: duringRead = forever
    }
  }
  func unhang() {
    r.screen.duringShot = nil
    r.screen.duringRead = nil
    duringRead = nil
  }

  /// 本文は同じ絵のまま、ページの番号だけを替える(帯の絵も替わるので、読み直される)
  func renumber(_ page: Int, pane: CGFloat) {
    let frame = r.screen.scenes.last!.frame
    r.screen.show("作りものの本A", page: page, pane: pane)
    r.screen.scenes[r.screen.scenes.count - 1].frame = frame
    names[r.screen.scenes.count - 1] = "作りものの本A・\(page)"
  }

  /// いま見せている画面のコマを描き替える
  func repaint(_ edit: (GrayFrame) -> GrayFrame) {
    let i = r.screen.scenes.count - 1
    r.screen.scenes[i].frame = edit(r.screen.scenes[i].frame!)
  }

  func start(_ title: String, paint: ((GrayFrame) -> GrayFrame)? = nil) async throws {
    show(title, page: 1)
    if let paint { repaint(paint) }
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    await steps(2)
    clock += 3 // 開いた直後の描き直しの間を過ぎる
    await steps(1)
  }

  /// 0.4 秒ごとのコマを n 枚
  func steps(_ n: Int, settle: Bool = true) async {
    for _ in 0..<n {
      clock += 0.4
      await flow.watcher.step(at: clock)
      if settle { await idle() }
    }
  }
  func idle() async { await until { self.flow.idle } }
  /// そうなるまで待つ(長くて数秒)
  func until(_ done: () -> Bool) async {
    for _ in 0..<2_000 {
      if done() { return }
      try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("待っても来ない")
  }
  var texts: [String] { sent.filter { $0.type == "rs_page" }.map(\.text) }
  var turns: Int { r.sent.filter { $0 == "rs_page_turn" }.count }
  var session: String { r.driver.sessionID ?? "" }
}

@MainActor
@Suite("めくりと本文の受け渡し: 始めた本の・いまの計測の・いまのページの字だけを渡す", .serialized)
struct PageFlowTests {
  @Test("ふつうの流れ: 始めのページを読み、めくるたびに1回数えて新しいページの字を渡す")
  func normal() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    #expect(f.texts == ["作りものの本A・1"] && f.turns == 0)
    for n in 2...4 {
      f.show("作りものの本A", page: n, columns: n == 3 ? 1 : 8) // 3ページ目は字が少ない
      f.clock += 5
      await f.steps(3)
    }
    #expect(f.texts == (1...4).map { "作りものの本A・\($0)" })
    #expect(f.turns == 3)
    #expect(f.sent.allSatisfy { $0.session == f.session })
  }

  @Test("めくりながら読んでいる間の鼓動: 始めの 20 秒から数える。90 秒さわっていなければ数えず、さわれば続きから")
  func ticksWhileTurning() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    for n in 2...5 {
      f.show("作りものの本A", page: n)
      f.clock += 5
      await f.steps(3)
      await f.r.poll()
      if n == 4 { f.r.idle = 300 } // 人の操作が無い(アプリ宛てに送ったキーでめくったときも、こうなる)
      if n == 5 { f.r.idle = 2 }
      await f.r.driver.tick()
    }
    #expect(f.turns == 4)
    #expect((try await f.r.current()?["read_ms"] as? NSNumber)?.intValue == 60_000)
  }

  @Test("最初のページだけ横書き(扉)の縦書きの本: 2ページ進めば書き方を決め直し、あとのめくりと字を渡す")
  func coverAcross() async throws {
    let f = try await FlowRig()
    f.show("作りものの本A", page: 1, across: true)
    await f.r.go(Rig.kindle())
    try #require(await f.r.driver.read() == .started)
    f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    await f.steps(2)
    for n in 2...6 {
      f.show("作りものの本A", page: n)
      f.clock += 5
      await f.steps(5)
      await f.r.poll()
    }
    #expect(f.texts == [1, 3, 4, 5, 6].map { "作りものの本A・\($0)" })
    #expect(f.turns == 4)
  }

  @Test("横書きの扉から始まり、同じページ番号の画面が2〜3枚ずつ続く本(字が大きい・窓が狭い)でも、書き方を決め直す", arguments: [2, 3])
  func coverAcrossSlowNumbers(_ screens: Int) async throws {
    let f = try await FlowRig()
    f.show("作りものの本A", page: 1, across: true)
    await f.r.go(Rig.kindle())
    try #require(await f.r.driver.read() == .started)
    f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    await f.steps(2)
    for n in 1...12 {
      f.show("作りものの本A", page: 1 + n / screens)
      f.clock += 5
      await f.steps(5)
      await f.r.poll()
    }
    // 番号が2回進んだ画面(2 × screens 枚目)で決め直し、そこから数える
    #expect(f.turns == 12 - (2 * screens - 1))
    #expect(f.texts.count == 1 + f.turns)
  }

  @Test("横に注釈の欄を開いても、本を確かめられ、開け閉めの組み直しはめくりに数えず、欄の字は本文に入れない。欄を開いたままのめくりは数える。% を読み損ねても同じ", arguments: [false, true], ["%", "?"])
  func sidePane(_ openFirst: Bool, _ percent: String) async throws {
    let f = try await FlowRig()
    var rects: [TextRect] = []
    f.onRead = { rects.append($0) }
    let go = { (page: Int, pane: CGFloat) in
      f.show("作りものの本A", page: page, columns: pane > 0 ? 4 : 8, pane: pane, percent: percent)
      f.clock += 5
      await f.steps(6)
      await f.r.poll()
      await f.steps(3)
      #expect(f.r.driver.live != nil && f.r.driver.isHere(f.r.driver.live!.pass), "\(page)・欄 \(pane)")
    }
    f.show("作りものの本A", page: 3, columns: openFirst ? 4 : 8, pane: openFirst ? 204 : 0, percent: percent)
    await f.r.go(Rig.kindle())
    try #require(await f.r.driver.read() == .started)
    f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    await f.steps(6)
    await go(3, openFirst ? 0 : 204) // 開ける(閉じる)
    #expect(f.turns == 0)
    await go(4, openFirst ? 0 : 204)
    #expect(f.turns == 1)
    await go(4, openFirst ? 204 : 0)
    #expect(f.turns == 1)
    await go(5, openFirst ? 204 : 0)
    #expect(f.turns == 2)
    #expect(f.texts == [3, 3, 4, 4, 5].map { "作りものの本A・\($0)" })
    #expect(rects.allSatisfy { $0.right <= 400 && $0.vertical })
    #expect(rects.enumerated().allSatisfy { i, r in ((i == 1 || i == 2) != openFirst) ? r.right <= 196 : true })
  }

  @Test("注釈の欄を開け閉めしたすぐあとにめくっても、ページの番号が進んでいれば(戻っていれば)1回数える", arguments: [true, false], [1, 2, 4, 6])
  func turnAfterPane(_ closing: Bool, _ wait: Int) async throws {
    for step in [1, -1] {
      let f = try await FlowRig()
      try await f.start("作りものの本A")
      let go = { (page: Int, open: Bool) in f.show("作りものの本A", page: page, columns: open ? 4 : 8, pane: open ? 204 : 0) }
      go(2, closing)
      f.clock += 5
      await f.steps(8)
      f.clock += 5
      await f.steps(2)
      let n = f.turns
      go(2, !closing)
      await f.steps(2 + wait) // 2枚めで、欄の幅が替わったと分かる
      #expect(f.turns == n)
      go(2 + step, !closing)
      await f.steps(8)
      #expect(f.turns == n + 1 && f.texts.last == "作りものの本A・\(2 + step)", "\(step)")
      f.clock += 5
      await f.steps(2)
      go(2 + step * 2, !closing) // そのあとの、ふつうのめくり
      await f.steps(4)
      #expect(f.turns == n + 2)
    }
  }

  /// 欄の開け閉めのあとに起きる、めくりでないこと
  enum NotTurn: CaseIterable {
    /// 組み直しで番号が1つ替わった・組み直しの途中で番号だけ先に(あとに)替わった・同じ番号のまま、あとから描き直した
    case renumbered, halfway, redrawn
    /// 欄の幅が替わったと分かった1枚のすぐあとに、組み直しが続いて番号も替わった
    case settling
    /// すぐ窓の大きさを替えて、番号も替わった・ほかのアプリへ行って、戻ったら番号が替わっていた
    case resized, away
    /// 番号が読めない・遠くの番号に替わった
    case noNumber, far
  }
  @Test("注釈の欄を開け閉めしたすぐあとの、めくりでない変化は数えない", arguments: [true, false], NotTurn.allCases)
  func notTurnAfterPane(_ closing: Bool, _ what: NotTurn) async throws {
    for wait in [1, 4] { // 欄の幅が替わったと分かってから 2 秒まで
      let f = try await FlowRig()
      try await f.start("作りものの本A")
      let go = { (page: Int, open: Bool) in
        f.show("作りものの本A", page: page, columns: open ? 4 : 8, pane: open ? 204 : 0)
        if what == .noNumber { f.r.screen.scenes[f.r.screen.scenes.count - 1].bottom.removeFirst() }
      }
      go(5, closing)
      f.clock += 5
      await f.steps(8)
      f.clock += 5
      await f.steps(2)
      let n = f.turns
      switch what {
      case .renumbered:
        go(6, !closing)
        await f.steps(2 + wait)
        go(6, !closing)
      case .halfway: // 欄だけが先に開いて(閉じて)、0.4 秒ごとに組み直しが続く
        go(5, !closing)
        await f.r.driver.check()
        await f.steps(1)
        for k in 0..<wait { go(k % 2 == 0 ? 5 : 6, !closing); await f.steps(1) }
        go(6, !closing)
      case .settling:
        go(5, !closing)
        await f.steps(wait == 1 ? 1 : 0)
        f.r.screen.beforeShot = { area in
          guard area.pxPerPt == nil, case .whole = area else { return }
          f.r.screen.beforeShot = nil
          f.r.screen.afterShot = { f.r.screen.afterShot = nil; go(6, !closing) }
        }
      case .redrawn:
        go(5, !closing)
        await f.steps(2 + wait)
        go(5, !closing)
      case .resized:
        go(5, !closing)
        await f.steps(2 + wait)
        f.r.screen.size.height += 20
        go(6, !closing)
        let i = f.r.screen.scenes.count - 1
        f.r.screen.scenes[i].bottom = f.r.screen.scenes[i].bottom.map { BookBands.Line($0.text, $0.box.offsetBy(dx: 0, dy: 20)) }
        f.repaint { GrayFrame(width: $0.width, height: $0.height + 10, pixels: $0.pixels + [UInt8](repeating: 250, count: $0.width * 10), scale: $0.scale) }
      case .away:
        go(5, !closing)
        await f.steps(2 + wait)
        await f.r.go(.none)
        await f.steps(1)
        go(6, !closing)
        await f.r.go(Rig.kindle())
      case .noNumber, .far:
        go(5, !closing)
        await f.steps(2 + wait)
        go(what == .far ? 15 : 6, !closing)
      }
      await f.steps(8)
      #expect(f.turns == n, "\(wait)")
      let last = switch what { case .redrawn: 5; case .far: 15; default: 6 }
      #expect(f.texts.last == "作りものの本A・\(last)", "\(wait)") // 替わった先は読んでいる(使えずに捨てたから数えなかった、のではない)
    }
  }

  @Test("計測中に全画面へ替える・戻す: 本の窓が消えて同じ番号で戻るまで、終わらない。離脱にもめくりにもしない。その前とあとのめくりは数える", arguments: [false, true])
  func fullScreen(_ askedByCore: Bool) async throws {
    let f = try await FlowRig(), t = ReadingAppsTests.Windows(), d = f.r.driver!
    try await f.start("作りものの本A")
    d.onLost = { f.flow.lost() }
    d.isAwaited = { t.w.isAwaited($0) }
    var calls: [() async -> Void] = []
    t.w.onChange = { s in calls.append { await d.frontChanged(s) } }
    t.w.onClosed = { id, at in calls.append { await d.windowClosed(id, at: at) } }
    /// 窓の並びが替わり、見回りが1回来た
    func see(_ s: FrontState, _ open: Set<Int>, _ seconds: TimeInterval) async {
      f.r.front = s
      f.r.screen.fails = !open.contains(7)
      t.poll(s, open, after: seconds)
      f.r.time += seconds
      let now = calls
      calls = []
      for c in now { await c() }
      await d.poll()
      await f.steps(1)
    }
    func resize(_ height: CGFloat, page: Int) {
      f.show("作りものの本A", page: page) // 大きさが替わると、字の並びも替わる
      let add = height - 300, i = f.r.screen.scenes.count - 1
      f.r.screen.size.height = height
      f.r.screen.scenes[i].bottom = f.r.screen.scenes[i].bottom.map { BookBands.Line($0.text, $0.box.offsetBy(dx: 0, dy: add)) }
      f.repaint { GrayFrame(width: $0.width, height: $0.height + Int(add) / 2, pixels: $0.pixels + [UInt8](repeating: 250, count: $0.width * Int(add) / 2), scale: $0.scale) }
    }
    let k = Rig.kindle(), id = d.sessionID
    await see(k, [7], 1)
    f.show("作りものの本A", page: 2)
    f.clock += 5
    for _ in 0..<4 { await see(k, [7], 1) }
    #expect(f.turns == 1)
    for (n, height) in [(2, 340.0), (3, 300.0)] { // 全画面へ・戻す
      await see(Rig.kindle(48 + n), [48 + n], 0.3)
      if askedByCore { #expect(t.w.isAlive(7)) }
      await d.tick() // ちょうど鼓動が来ても、離脱にしない
      await see(Rig.kindle(48 + n), [48 + n], 0.3)
      resize(height, page: n)
      for _ in 0..<8 { await see(k, [7], 1) }
      #expect(d.sessionID == id && d.measuring && f.turns == n - 1 && f.texts.last == "作りものの本A・\(n)", "\(height) \(f.turns) \(f.texts)")
      resize(height, page: n + 1)
      f.clock += 5
      for _ in 0..<5 { await see(k, [7], 1) }
      #expect(f.turns == n && f.texts.last == "作りものの本A・\(n + 1)", "\(height) \(f.turns)")
    }
    let s = try await f.r.current()
    #expect((s?["escapes"] as? NSNumber)?.intValue == 0 && s?["state"] as? String == "active")
    // 本当に閉じたら、終わる(閉じてすぐほかのアプリへ移った・アプリごと終えた、も同じ)。離脱にはしない
    await see(.none, [], 0.5)
    if askedByCore { t.running = false }
    for _ in 0..<(askedByCore ? 1 : 6) { await see(Rig.chrome("作りものの本B"), [9], 1) }
    #expect(d.live == nil && !d.measuring)
    let rec = try #require(try f.r.rows("sessions").first)
    #expect(rec["reason"] as? String == "close" && (rec["escapes"] as? NSNumber)?.intValue == 0 && (rec["away_total_ms"] as? NSNumber)?.intValue == 0)
  }

  enum NumberOnly: CaseIterable {
    /// 本文は同じまま、番号だけが遅れて替わった・そのうえ本文の読み取りが1度失敗した・番号を1枚だけ読み違えた・本文に色が付き、番号も替わった
    case late, failed, misread, tinted
  }

  @Test("注釈の欄を開け閉めしたすぐあとに、ページの番号だけが替わっても(読み違えても)、本文が同じなら数えない", arguments: [true, false], NumberOnly.allCases)
  func numberOnlyAfterPane(_ closing: Bool, _ what: NumberOnly) async throws {
    let waits = switch what { case .late: [2, 3]; case .failed: [2, 3, 4]; case .misread: [1, 3]; case .tinted: [2, 3, 4, 5, 6] }
    for wait in waits {
      let f = try await FlowRig()
      try await f.start("作りものの本A")
      let go = { (page: Int, open: Bool) in f.show("作りものの本A", page: page, columns: open ? 4 : 8, pane: open ? 204 : 0) }
      go(5, closing)
      f.clock += 5
      await f.steps(8)
      f.clock += 5
      await f.steps(2)
      let n = f.turns
      go(5, !closing)
      if what == .failed { f.failReads = 1 }
      await f.steps(wait)
      f.renumber(6, pane: closing ? 0 : 204)
      if what == .misread {
        await f.steps(1)
        f.renumber(5, pane: closing ? 0 : 204)
      }
      if what == .tinted { f.repaint { GrayFrame(width: $0.width, height: $0.height, pixels: $0.pixels.enumerated().map { i, v in v == 250 && (60..<90).contains(i / 200) && i % 200 < 90 ? 215 : v }, scale: $0.scale) } }
      await f.steps(8)
      #expect(f.turns == n, "\(wait)")
    }
  }

  @Test("縦書きの扉から始まる横書きの本で、同じページ番号の画面が2〜3枚ずつ続いても、番号が4回進めば書き方を決め直す", arguments: [2, 3])
  func coverDownSlowNumbers(_ screens: Int) async throws {
    let f = try await FlowRig()
    f.show("作りものの本A", page: 1)
    await f.r.go(Rig.kindle())
    try #require(await f.r.driver.read() == .started)
    f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    await f.steps(2)
    for n in 1...16 {
      f.show("作りものの本A", page: 1 + n / screens, across: true)
      f.clock += 5
      await f.steps(5)
      await f.r.poll()
    }
    #expect(f.turns == 16 - (4 * screens - 1))
    #expect(f.texts.count == 1 + f.turns)
  }

  @Test("縦書きの本の途中で横書きの一覧を送り、番号が 4→4→5 と進んでも、一覧を読まず、戻ったあとのめくりを落とさない", arguments: [[4, 4, 5], [3, 4, 4, 5]])
  func overviewSlowNumbers(_ list: [Int]) async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    for n in 2...3 {
      f.show("作りものの本A", page: n)
      f.clock += 5
      await f.steps(4)
      await f.r.poll()
    }
    for n in list {
      f.show("作りものの本A", page: n, across: true)
      f.clock += 5
      await f.steps(4)
      await f.r.poll()
    }
    for n in 5...6 {
      f.show("作りものの本A", page: n)
      f.clock += 5
      await f.steps(4)
      await f.r.poll()
    }
    #expect(f.turns == 4)
    #expect(f.texts == [1, 2, 3, 5, 6].map { "作りものの本A・\($0)" })
  }

  @Test("本の途中で横書きの画面(ページの一覧)を開いて送っても、ページの表示が進まなければ、ページと数えず書き方も決め直さない")
  func overviewScrolled() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    for _ in 0..<4 {
      f.show("作りものの本A", page: 1, across: true)
      f.clock += 5
      await f.steps(4)
      await f.r.poll()
    }
    #expect(f.turns == 0 && f.texts == ["作りものの本A・1"])
    f.show("作りものの本A", page: 2)
    f.clock += 5
    await f.steps(4)
    #expect(f.turns == 1 && f.texts == ["作りものの本A・1", "作りものの本A・2"])
  }

  @Test("始めた本だと確かめられなかった横書きの画面では、本の書き方を決めない")
  func rejectedAcross() async throws {
    let f = try await FlowRig()
    f.show("作りものの本A", page: 1)
    await f.r.go(Rig.kindle())
    try #require(await f.r.driver.read() == .started)
    f.show(nil, page: 2, across: true) // 読み始める前に、書名の無い横書きのページへ
    f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    await f.steps(3)
    for n in 3...4 {
      f.show("作りものの本A", page: n)
      await f.r.poll()
      f.clock += 5
      await f.steps(3)
    }
    #expect(f.texts == ["作りものの本A・3", "作りものの本A・4"])
    #expect(f.turns == 1)
  }

  @Test("本文の読み取りが1度失敗しても、同じページを読み直す(めくりは増えない)。失敗し続けるページは3回でやめ、次のページは読む")
  func readFails() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    for (n, fails) in [(2, 1), (3, 100), (4, 2)] {
      f.show("作りものの本A", page: n)
      f.clock += 5
      f.failReads = fails
      let before = f.reads
      await f.steps(12)
      #expect(f.reads - before == min(3, fails + 1), "\(n) ページ目")
    }
    #expect(f.texts == [1, 2, 4].map { "作りものの本A・\($0)" })
    #expect(f.turns == 3)
  }

  /// めくりの動きの最中に見回りが重なって、本を確かめられなくなったところまで進める
  func unsureMidTurn(_ f: FlowRig) async throws {
    try await f.start("作りものの本A")
    f.show(nil, page: 2, columns: 3) // 動きの途中の絵: 帯も本文も途中
    f.clock += 5
    await f.r.poll()
    await f.steps(1)
    #expect(f.turns == 0)
  }

  @Test("めくりの途中で本を確かめられなくなり、同じ本に戻ったら、めくりを1回数える。2回めくっていても1回", arguments: [1, 2])
  func unsureThenSame(_ turns: Int) async throws {
    let f = try await FlowRig()
    try await unsureMidTurn(f)
    if turns == 2 {
      f.show(nil, page: 2)
      await f.r.poll()
      await f.steps(2)
    }
    f.show("作りものの本A", page: 1 + turns)
    await f.r.poll()
    await f.steps(4)
    #expect(f.turns == 1)
    #expect(f.texts == ["作りものの本A・1", "作りものの本A・\(1 + turns)"])
    // 戻ってすぐ(2 秒以内)のめくりも数える
    f.show("作りものの本A", page: 4)
    await f.steps(3)
    #expect(f.turns == 2)
  }

  @Test("本を確かめられなくなっても、ページが替わっていなければ数えない・読み直さない")
  func unsureSamePage() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    let page = f.r.screen.scenes.last!
    f.show(nil, page: 1, columns: 3)
    await f.r.poll(2)
    await f.steps(2)
    f.r.screen.scenes.append(page)
    await f.r.poll()
    await f.steps(4)
    #expect(f.turns == 0 && f.texts.count == 1)
  }

  @Test("確かめられない間にほかのアプリへ移ったら、戻ったときにページが替わっていても数えない", arguments: [true, false])
  func unsureThenAway(_ seen: Bool) async throws {
    let f = try await FlowRig()
    try await unsureMidTurn(f)
    await f.r.go(.none)
    if seen { await f.steps(2) } // 離れている間に見回りが来なくても同じ
    f.show("作りものの本A", page: 3)
    await f.r.go(Rig.kindle())
    await f.steps(4)
    #expect(f.turns == 0)
    #expect(f.texts == ["作りものの本A・1", "作りものの本A・3"])
    // 離れて戻ったあと、めくりの途中で確かめられなくなったときは、また数える
    f.show(nil, page: 4, columns: 3)
    f.clock += 5
    await f.r.poll(2)
    await f.steps(1)
    f.show("作りものの本A", page: 4)
    await f.r.poll()
    await f.steps(4)
    #expect(f.turns == 1)
  }

  @Test("確かめられない間に別の本になったら・そのまま終えたら、数えない", arguments: [true, false])
  func unsureThenOther(_ other: Bool) async throws {
    let f = try await FlowRig()
    try await unsureMidTurn(f)
    if other {
      f.show("まったく別の話", page: 1)
      await f.r.poll(3)
      await f.steps(3)
    } else {
      await f.r.driver.end()
      await f.steps(3)
    }
    #expect(try await f.r.current() == nil)
    #expect(f.turns == 0 && f.texts.count == 1)
  }

  @Test("めくりの動きの途中は、見回りの確かめを待つ。動きが続いても、2 秒より先へは延ばさない")
  func pollWaitsForMotion() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    func bands() -> Int { f.r.screen.shots.filter { $0.pxPerPt == nil }.count }
    f.show("作りものの本A", page: 2)
    f.clock += 5
    await f.steps(1) // 動いた
    var n = bands()
    f.r.time += 2
    await f.r.driver.poll()
    #expect(bands() == n, "動きの途中に撮った")
    f.r.time += 2
    await f.r.driver.poll()
    #expect(bands() > n, "延ばし続けた")
    await f.steps(1) // 落ち着いた
    #expect(f.turns == 1)
    n = bands()
    f.r.time += 2
    await f.r.driver.poll()
    #expect(bands() > n)
  }

  /// 止まったまま返らない所
  enum Hang: CaseIterable { case frame, page, band, text }

  @Test("撮影・帯の文字認識・本文の文字認識が返ってこなくても、時間で諦めて続ける。次のめくりから戻る", arguments: Hang.allCases)
  func hangs(_ at: Hang) async throws {
    let f = try await FlowRig()
    f.r.driver.gate.limit = .milliseconds(100)
    f.r.driver.reader.limit = .milliseconds(100)
    f.flow.readLimit = .milliseconds(100)
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    await f.steps(1)
    f.hang(at)
    await f.steps(2)
    f.unhang()
    await f.r.poll(2)
    await f.steps(3)
    f.show("作りものの本A", page: 3)
    f.clock += 5
    await f.steps(4)
    #expect(f.texts.last == "作りものの本A・3")
    #expect(f.turns >= 1)
  }

  @Test("返ってこないまま終えて始め直しても、新しい計測は待たされない", arguments: Hang.allCases)
  func hangsThenRestart(_ at: Hang) async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    await f.steps(1)
    f.hang(at)
    let stuck = Task { await f.steps(1, settle: false) }
    await f.until { f.hung }
    await f.r.driver.end()
    f.unhang()
    f.show("まったく別の話", page: 1)
    #expect(await f.r.driver.read() == .started)
    f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    await f.steps(3, settle: false)
    await f.until { f.texts.count == 2 }
    #expect(f.texts == ["作りものの本A・1", "まったく別の話・1"])
    stuck.cancel()
  }

  @Test("終えたら、絵の知らせを待たずに、クリックを本へ返す合図が出る")
  func stopSignal() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    var n = 0
    f.flow.onStop = { n += 1 }
    await f.r.driver.end()
    #expect(n >= 1)
  }

  @Test("0.8 秒おきに続けてめくる: どちらも数え、古いページの字は渡さない")
  func fast() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.clock += 5
    var stuck = true
    f.duringRead = { while stuck { try? await Task.sleep(for: .milliseconds(1)) } } // 2ページ目を読んでいる間に
    f.show("作りものの本A", page: 2)
    await f.steps(2, settle: false)
    await f.until { f.reads == 2 }
    f.show("作りものの本A", page: 3)
    await f.steps(2, settle: false)
    await f.until { f.turns == 2 }
    stuck = false
    await f.idle()
    #expect(f.turns == 2)
    #expect(f.texts == ["作りものの本A・1", "作りものの本A・3"])
  }

  @Test("字を読んでいる間に終えたら、渡さず、待っていたページも撮らない・読まない")
  func endWhileReading() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    var shots = 0
    f.duringRead = { await f.r.driver.end(); shots = f.r.screen.shots.count }
    await f.steps(2)
    #expect(f.reads == 2)
    #expect(f.texts == ["作りものの本A・1"])
    #expect(f.flow.watcher.text == nil, "見張りが残っている")
    f.show("作りものの本A", page: 3)
    await f.steps(5)
    await f.r.poll(3)
    #expect(f.r.screen.shots.count == shots && f.reads == 2, "終えたあとに撮った・読んだ")
  }

  @Test("撮っている間に終えたら、その1枚を読まない")
  func endWhileShooting() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    await f.steps(1)
    var n = 0
    f.r.screen.duringShot = { n += 1; if n == 2 { await f.r.driver.end() } } // 見張りのコマのあと、本文の1枚の途中
    let turns = f.turns
    await f.steps(1)
    #expect(n == 2)
    #expect(f.reads == 1 && f.turns == turns && f.texts.count == 1)
  }

  @Test("同じ窓で本が替わったら: 替わった本のめくりも字も、前の本のセッションに入れない", arguments: [("作りものの本A", "まったく別の話"), ("作りものの物語 上", "作りものの物語 下")])
  func switched(_ a: String, _ b: String) async throws {
    let f = try await FlowRig()
    try await f.start(a)
    let old = f.session
    f.show(b, page: 9)
    f.clock += 5
    await f.steps(4)
    await f.r.poll(2)
    #expect(try await f.r.current() == nil)
    #expect(f.turns == 0)
    #expect(f.texts == ["\(a)・1"])
    let n = f.r.screen.shots.count
    await f.steps(4)
    #expect(f.r.screen.shots.count == n)
    // もう一度「読む」と、新しい本のセッションにだけ渡る
    try await f.start(b)
    #expect(f.session != old)
    let fresh = f.sent.filter { $0.session == f.session && $0.type == "rs_page" }.map(\.text)
    #expect(fresh.count == 1 && fresh[0].hasPrefix(b))
    #expect(f.sent.filter { $0.session == old && $0.text.hasPrefix(b) }.isEmpty)
  }

  @Test("前の本の字を読んでいる間に、同じ窓で別の本を始めても、新しいセッションに渡さない")
  func lateAcrossSessions() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    f.duringRead = {
      f.duringRead = nil
      await f.r.driver.end()
      f.show("まったく別の話", page: 1)
      #expect(await f.r.driver.read() == .started)
      f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    }
    await f.steps(2)
    #expect(f.r.driver.live?.book.title == "まったく別の話")
    #expect(f.texts == ["作りものの本A・1"])
  }

  @Test("字を読んでいる間にほかのアプリへ行ったら渡さない。離れている間は撮らない")
  func away() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    f.duringRead = { f.duringRead = nil; await f.r.go(.none) }
    await f.steps(2)
    #expect(f.texts.count == 1)
    let n = f.r.screen.shots.count
    await f.steps(4)
    #expect(f.r.screen.shots.count == n)
  }

  @Test("字を読んでいる間にほかのアプリへ行って同じページに戻ったら、読み直して渡す(めくりは増えない)")
  func awayAndBack() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    f.duringRead = { f.duringRead = nil; await f.r.go(.none) }
    await f.steps(4)
    #expect(f.texts == ["作りものの本A・1"])
    await f.r.go(Rig.kindle())
    await f.steps(5)
    #expect(f.texts == ["作りものの本A・1", "作りものの本A・2"])
    #expect(f.turns == 1 && f.reads == 3)
  }

  @Test("字を読んでいる間に一覧を開いても、読んでいたページの字は失わない。一覧の字は読まない")
  func listWhileReading() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    let scene = f.r.screen.scenes.last!
    var stuck = true
    f.duringRead = { while stuck { try? await Task.sleep(for: .milliseconds(1)) } }
    await f.steps(2, settle: false)
    await f.until { f.reads == 2 }
    f.r.screen.showLibrary()
    f.r.screen.scenes[f.r.screen.scenes.count - 1].frame = GrayFrame(width: 200, height: 150, pixels: scene.frame!.pixels.map { $0 == 250 ? 110 : 20 }, scale: 0.5)
    f.clock += 5
    await f.steps(2, settle: false)
    await f.until { f.sent.contains { $0.type == "rs_visible" } }
    stuck = false
    await f.idle()
    f.r.screen.scenes.append(scene)
    await f.r.poll()
    await f.steps(5)
    #expect(f.texts == ["作りものの本A・1", "作りものの本A・2"])
    #expect(f.turns == 1)
  }

  @Test("書名の無いページ: めくりも字も使わず、絵に伝える。書名のあるページに戻ったら続き")
  func untitled() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show(nil, page: 2)
    f.clock += 5
    await f.steps(4)
    #expect(f.turns == 0 && f.texts.count == 1)
    #expect(f.sent.contains { $0.type == "rs_page_gone" })
    #expect((try await f.r.current()?["escapes"] as? NSNumber)?.intValue == 0)
    f.show("作りものの本A", page: 3)
    await f.r.poll()
    await f.steps(3)
    #expect(f.texts.last == "作りものの本A・3")
    #expect(f.turns == 1) // 書名の無いページをはさんで進んだ
    #expect(f.texts.allSatisfy { !$0.hasPrefix("なし") })
  }

  @Test("最後のページのあと、ページの表示の無い暗い画面に替わったら、読み終えたと伝える")
  func finished() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 23)
    f.clock += 5
    await f.steps(3)
    #expect(f.sent.contains { $0.type == "rs_book_end" })
    let page = f.r.screen.scenes.last!.frame!
    f.r.screen.showLibrary()
    f.r.screen.scenes[f.r.screen.scenes.count - 1].frame = GrayFrame(width: page.width, height: page.height, pixels: page.pixels.map { $0 == 250 ? 110 : 20 }, scale: 0.5)
    await f.r.poll() // 見回りが先に「本を確かめられない」と言っても
    f.clock += 5
    await f.steps(2)
    #expect(f.sent.contains { $0.type == "rs_book_end_screen" })
    #expect(!f.texts.contains("?"))
  }

  @Test("最後のページで一覧を開いても、読み終えたと伝えない。閉じて読み終えた画面に替わったら伝える。開いている間は字を読み直さない")
  func overviewAtEnd() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 23)
    f.clock += 5
    await f.steps(3)
    let page = f.r.screen.scenes.last!.frame!
    let dark = GrayFrame(width: page.width, height: page.height, pixels: page.pixels.map { $0 == 250 ? 110 : 20 }, scale: 0.5)
    f.r.screen.showOverview("作りものの本A", page: 23)
    f.r.screen.scenes[f.r.screen.scenes.count - 1].frame = dark
    f.clock += 5
    await f.steps(4)
    #expect(!f.sent.contains { $0.type == "rs_book_end_screen" })
    await f.r.poll()
    var reads = 0
    f.r.screen.duringRead = { reads += 1 }
    for _ in 0..<5 { await f.r.poll() }
    #expect(reads == 0)
    f.r.screen.duringRead = nil
    f.show("作りものの本A", page: 23)
    await f.r.poll()
    f.clock += 5
    await f.steps(3)
    f.r.screen.showLibrary()
    f.r.screen.scenes[f.r.screen.scenes.count - 1].frame = dark
    f.clock += 5
    await f.steps(4)
    #expect(f.sent.contains { $0.type == "rs_book_end_screen" })
  }

  @Test("最後のページで一覧を開き、開く途中の画面をページと取り違えても、戻ったときにめくりを数えない。続けてのめくりは数える")
  func overviewAtEndOpening() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 23)
    f.clock += 5
    await f.steps(3)
    #expect(f.turns == 1)
    let last = f.r.screen.scenes.last!
    f.show("作りものの本A", page: 24) // 開く途中: 本と同じ向きの字に見える画面
    let opening = f.r.screen.scenes.last!.frame
    f.r.screen.showOverview("作りものの本A", page: 23)
    f.r.screen.scenes[f.r.screen.scenes.count - 1].frame = opening
    await f.steps(4)
    f.show("作りものの本A", page: 23, across: true) // 開いた一覧: 横書き
    let list = f.r.screen.scenes.last!.frame
    f.r.screen.showOverview("作りものの本A", page: 23)
    f.r.screen.scenes[f.r.screen.scenes.count - 1].frame = list
    await f.steps(6)
    await f.r.poll()
    f.r.screen.scenes.append(last)
    await f.steps(3)
    await f.r.poll()
    await f.steps(3)
    #expect(f.turns == 1)
    f.show("作りものの本A", page: 22)
    await f.steps(4)
    #expect(f.turns == 2)
  }

  @Test("一覧をページと取り違えた1枚を確かめている間に本へ戻っても、めくりを数えない。別のページへ戻ったら1回", arguments: [23, 20])
  func backWhileChecking(_ back: Int) async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 23)
    f.clock += 5
    await f.steps(3)
    #expect(f.turns == 1)
    let last = f.r.screen.scenes.last!
    f.show("作りものの本A", page: 24)
    let opening = f.r.screen.scenes.last!.frame
    f.r.screen.showOverview("作りものの本A", page: 23)
    f.r.screen.scenes[f.r.screen.scenes.count - 1].frame = opening
    var checking = false, go = false
    f.r.screen.duringRead = {
      checking = true
      while !go { try? await Task.sleep(for: .milliseconds(1)) }
    }
    await f.steps(3, settle: false)
    await f.until { checking }
    if back == 23 { f.r.screen.scenes.append(last) } else { f.show("作りものの本A", page: back) }
    await f.steps(4, settle: false) // 一覧の1枚は、まだ確かめ終わっていない
    go = true
    await f.idle()
    f.r.screen.duringRead = nil
    await f.r.poll()
    await f.steps(4)
    #expect(f.turns == (back == 23 ? 1 : 2))
    #expect(f.texts.last == (back == 23 ? "?" : "作りものの本A・\(back)")) // 足し直した同じ絵には名前が付かない。読み直してはいる
    f.show("作りものの本A", page: 22)
    await f.steps(4)
    #expect(f.turns == (back == 23 ? 2 : 3))
  }

  @Test("似た書名の別の本に替えたら: めくりも字も使わず待つ。元の本に戻れば続き", arguments: [("作りものの英文法 基礎編", "作りものの英文法 応用編"), ("The Synthetic Saga Volume One", "The Synthetic Saga Volume Two")])
  func lookalike(_ a: String, _ b: String) async throws {
    let f = try await FlowRig()
    try await f.start(a)
    for n in 9...11 {
      f.show(b, page: n)
      f.clock += 5
      await f.steps(3)
      await f.r.poll()
    }
    #expect(f.turns == 0 && f.texts == ["\(a)・1"])
    f.show(a, page: 2)
    await f.r.poll()
    await f.steps(3)
    #expect(f.texts == ["\(a)・1", "\(a)・2"] && f.turns == 1)
    await f.r.driver.end()
    #expect(try f.r.books() == [a: 0])
  }

  @Test("めくりを見つけてから字を撮るまでに次へめくったら、次のページの字を前のページに付けない", arguments: 2...3)
  func turnedBeforeShot(_ at: Int) async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    await f.steps(1)
    var n = 0 // 1: 見張りのコマ 2: 字を読む1枚 3: 同じページかを見るコマ
    f.r.screen.duringShot = { n += 1; if n == at { f.show("作りものの本A", page: 3) } }
    await f.steps(1)
    #expect(n == 3)
    #expect(f.turns == 1 && f.texts == ["作りものの本A・1"])
    await f.steps(4)
    #expect(f.turns == 2 && f.texts == ["作りものの本A・1", "作りものの本A・3"])
  }

  @Test("字を読む1枚を撮るときだけ次のページで、本を確かめている間に戻ったら、次のページの字を付けず、同じページを読み直す")
  func peekedNext() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    let two = f.r.screen.scenes.last!
    f.clock += 5
    var peeks = 0
    f.r.screen.beforeShot = { area in
      guard case .whole(pxPerPt: nil) = area, peeks == 0 else { return }
      peeks = 1
      f.show("作りものの本A", page: 3)
    }
    f.r.screen.duringRead = {
      guard peeks == 1 else { return }
      peeks = 2
      try? await Task.sleep(for: .milliseconds(50)) // 文字認識のほうが、小さなコマを撮るより長い
      f.r.screen.scenes.append(two)
    }
    await f.steps(6)
    #expect(peeks == 2)
    #expect(!f.texts.contains("作りものの本A・3"))
    #expect(f.turns == 1 && f.texts.count == 2)
  }

  @Test("字の少ない扉どうしのめくり(第一部 → 第二部)は、ページの表示が進んだら1回数えて読む。字を選んだだけ・番号の読み違いでは数えない")
  func fewLettersChanged() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    /// 3字のうち、真ん中の字だけが違う扉
    let door = { (kind: Int) in
      { (g: GrayFrame) in
        var px = [UInt8](repeating: 250, count: g.width * g.height)
        for c in 0..<3 {
          for y in 0..<10 { for x in 0..<10 where (x + (c == 1 ? kind : c)) % 3 == 0 { px[(55 + c * 14 + y) * g.width + 100 + x] = 30 } }
        }
        return GrayFrame(width: g.width, height: g.height, pixels: px, scale: 0.5)
      }
    }
    func go(_ page: Int, _ paint: (GrayFrame) -> GrayFrame) async {
      f.show("作りものの本A", page: page)
      f.repaint(paint)
      f.clock += 5
      await f.steps(4)
      await f.r.poll()
      await f.steps(3)
    }
    await go(4, door(0))
    #expect(f.turns == 1)
    await go(5, door(1))
    #expect(f.turns == 2 && f.texts.last == "作りものの本A・5")
    let n = f.reads
    await go(5) { g in // 1字を選んだ(地の色が替わる)
      let d = door(1)(g)
      var px = d.pixels
      for y in 83..<93 { for x in 100..<110 where px[y * d.width + x] == 250 { px[y * d.width + x] = 190 } }
      return GrayFrame(width: d.width, height: d.height, pixels: px, scale: 0.5)
    }
    await go(15) { g in // 同じ画面で、番号だけ読み違えた(選んだ色は消えた)
      door(1)(g)
    }
    #expect(f.turns == 2)
    for (i, mark) in [(0, 120), (1, 30), (2, 30)] { // 近い番号に読み違えたまま、濃い色で選んだ・線を引いた・棒が出た
      await go(7) { g in
        let d = door(1)(g)
        var px = d.pixels
        let ys = i == 1 ? 94..<95 : 83..<93, xs = i == 2 ? 112..<113 : 100..<110
        for y in ys { for x in xs where px[y * d.width + x] == 250 { px[y * d.width + x] = UInt8(mark) } }
        return GrayFrame(width: d.width, height: d.height, pixels: px, scale: 0.5)
      }
      #expect(f.turns == 2, "\(i)")
    }
    await go(5, door(1))
    #expect(f.turns == 2)
    #expect(f.reads <= n + 8)
    await go(6, door(2))
    #expect(f.turns == 3)
  }

  @Test("暗い表紙から始めても、次のページからのめくりを落とさず、字を読む")
  func darkCover() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A") { g in GrayFrame(width: g.width, height: g.height, pixels: g.pixels.map { $0 == 250 ? 40 : 230 }, scale: 0.5) }
    for n in 2...5 {
      f.show("作りものの本A", page: n)
      f.clock += 5
      await f.steps(3)
      #expect(f.turns == n - 1, "\(n) ページ目")
      #expect(f.texts.last == "作りものの本A・\(n)")
    }
  }

  /// 読み終えた画面(本物の Kindle と同じ形): 本のページを半分の暗さで覆い、真ん中に大きな札と横書きの字。窓の左右の端は覆った地のまま
  static func endSheet(_ page: GrayFrame, card: UInt8) -> GrayFrame {
    var px = page.pixels.map { $0 / 2 }
    for y in 48..<page.height { for x in 14..<(page.width - 14) { px[y * page.width + x] = card } }
    for l in 0..<5 { for y in (50 + l * 14)..<(56 + l * 14) { for x in 30..<160 where (x + l) % 4 < 2 { px[y * page.width + x] = card > 128 ? 20 : 240 } } }
    return GrayFrame(width: page.width, height: page.height, pixels: px, scale: 0.5)
  }

  @Test("最後のページで、一覧らしいがページの表示を読めない画面(地が明るい・暗い)を開いただけでは、読み終えたと伝えない。大きな札の重なる読み終えた画面なら伝える", arguments: [250, 20] as [UInt8], [245, 28] as [UInt8])
  func listAtEndUnread(_ list: UInt8, _ card: UInt8) async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 23)
    f.clock += 5
    await f.steps(3)
    let page = f.r.screen.scenes.last!
    f.show("作りものの本A", page: 23, across: true)
    f.repaint { g in GrayFrame(width: g.width, height: g.height, pixels: list > 128 ? g.pixels : g.pixels.map { $0 == 250 ? 20 : 240 }, scale: 0.5) }
    f.r.screen.scenes[f.r.screen.scenes.count - 1].bottom = []
    f.clock += 5
    await f.steps(4)
    #expect(!f.sent.contains { $0.type == "rs_book_end_screen" })
    f.r.screen.scenes.append(page)
    await f.r.poll()
    f.clock += 5
    await f.steps(3)
    f.show("作りものの本A", page: 23)
    f.repaint { _ in Self.endSheet(page.frame!, card: card) }
    f.clock += 5
    await f.steps(4)
    #expect(f.sent.contains { $0.type == "rs_book_end_screen" })
  }

  @Test("途中のページなら、左右の端が灰色で中が白くても、めくりに数える")
  func grayEdges() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 5)
    f.repaint { g in
      var px = g.pixels
      for y in 0..<g.height { for x in 0..<g.width where x < 12 || x >= g.width - 12 { px[y * g.width + x] = 125 } }
      return GrayFrame(width: g.width, height: g.height, pixels: px, scale: 0.5)
    }
    f.clock += 5
    await f.steps(4)
    #expect(f.turns == 1)
  }

  /// 一覧のあとの画面: 元のページに戻った・欄だけが先に出た途中の画面(本文と書名は欄の無い配置のままで、幅は 0 と読む)・別のページへ跳んだ
  enum AfterList: CaseIterable { case back, paneHalfway, jump }

  @Test("一覧をページと取り違え、確かめの1枚を撮る前に一覧が閉じたら、めくりに数えない。別のページへ跳んだなら数える",
        arguments: AfterList.allCases, [true, false])
  func listClosedBeforeCheck(_ after: AfterList, _ noticed: Bool) async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 23)
    f.clock += 5
    await f.steps(3)
    await f.r.poll()
    let page = f.r.screen.scenes.last!
    let before = f.turns
    f.show("作りものの本A", page: 23, columns: 5) // 一覧: 前後のページも縦書きで並ぶので、ページに見える。表示は読めず、上の帯は暗い
    f.repaint { g in GrayFrame(width: g.width, height: g.height, pixels: [UInt8](repeating: 45, count: g.width * 36) + g.pixels[(g.width * 36)...], scale: 0.5) }
    f.r.screen.scenes[f.r.screen.scenes.count - 1].bottom = []
    f.clock += 5
    if noticed { await f.r.poll() } // 見回りが先に「確かめられない」と気づく
    try #require(f.r.driver.isHere(f.r.driver.live!.pass) != noticed)
    var checks = 0
    f.r.screen.beforeShot = { area in
      guard case .whole(let s) = area, s == nil else { return }
      checks += 1
      guard checks == 1 else { return }
      switch after {
      case .back: f.r.screen.scenes.append(page)
      case .jump: f.show("作りものの本A", page: 15)
      case .paneHalfway:
        var half = page
        let g = page.frame!
        var px = g.pixels
        for y in 0..<g.height { for x in (g.width - 46)..<g.width { px[y * g.width + x] = 25 } }
        half.frame = GrayFrame(width: g.width, height: g.height, pixels: px, scale: 0.5)
        f.r.screen.scenes.append(half)
      }
    }
    await f.steps(2)
    if after == .paneHalfway { f.show("作りものの本A", page: 23, columns: 4, pane: 204) } // 組み直されて、幅も読める
    await f.steps(3)
    await f.r.poll()
    await f.steps(6)
    #expect(checks >= 1)
    if after == .jump { #expect(f.turns > before) } else { #expect(f.turns == before) } // 跳んだときは、一覧への分も数えることがある(前から)
    let n = f.turns
    f.show("作りものの本A", page: 22, columns: after == .paneHalfway ? 4 : 8, pane: after == .paneHalfway ? 204 : 0)
    f.clock += 5
    await f.steps(4)
    #expect(f.turns == n + 1)
  }

  @Test("題の下の帯の明るさがページごとに違い、番号の同じ画面が続く本: 窓の大きさ(奇数・偶数)と絵の縮め方によらず、1回数えて1回だけ撮る",
        arguments: [CGSize(width: 400, height: 300), CGSize(width: 401, height: 301), CGSize(width: 401, height: 300), CGSize(width: 400, height: 301)], [0, 0.25, 0.5, 1] as [CGFloat])
  func bandedPages(_ size: CGSize, _ shift: CGFloat) async throws {
    let f = try await FlowRig()
    f.r.screen.size = size
    f.r.screen.shift = shift
    try await f.start("作りものの本A")
    for i in 1...2 {
      f.show("作りものの本A", page: 1)
      if i == 1 { f.repaint { g in GrayFrame(width: g.width, height: g.height, pixels: [UInt8](repeating: 45, count: g.width * 36) + g.pixels[(g.width * 36)...], scale: 0.5) } }
      let before = f.r.screen.shots.count
      f.clock += 5
      await f.steps(8)
      #expect(f.turns == i && f.texts.count == i + 1)
      #expect(f.r.screen.shots[before...].count { if case .whole(let s) = $0 { s == nil } else { false } } == 1)
    }
  }

  @Test("めくってすぐ戻し、確かめの1枚を撮るときには元のページでも、2回数える")
  func turnAndBack() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    let page = f.r.screen.scenes.last!
    f.show("作りものの本A", page: 2)
    f.clock += 5
    var checks = 0
    f.r.screen.beforeShot = { area in
      guard case .whole(let s) = area, s == nil else { return }
      checks += 1
      if checks == 1 { f.r.screen.scenes.append(page) }
    }
    await f.steps(6)
    #expect(f.turns == 2)
  }

  @Test("両端が灰色の本: 最後のページから前へ戻っても読み終えたと伝えない。終わりの画面なら伝える", arguments: [95, 125, 160] as [UInt8])
  func grayBook(_ edge: UInt8) async throws {
    let f = try await FlowRig()
    let framed = { (g: GrayFrame) -> GrayFrame in
      var px = g.pixels
      for y in 0..<g.height { for x in 0..<g.width where x < 12 || x >= g.width - 12 { px[y * g.width + x] = edge } }
      return GrayFrame(width: g.width, height: g.height, pixels: px, scale: 0.5)
    }
    try await f.start("作りものの本A", paint: framed)
    for p in [23, 22, 23] {
      f.show("作りものの本A", page: p)
      f.repaint(framed)
      f.clock += 5
      await f.steps(3)
      await f.r.poll()
    }
    #expect(!f.sent.contains { $0.type == "rs_book_end_screen" })
    let page = f.r.screen.scenes.last!.frame!
    f.show("作りものの本A", page: 23)
    f.repaint { _ in Self.endSheet(page, card: 28) }
    f.clock += 5
    await f.steps(4)
    #expect(f.sent.contains { $0.type == "rs_book_end_screen" })
  }

  @Test("途中のページで、窓を暗く覆って明るい大きな札が出て消えても、めくりに数えない")
  func sheetMidway() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    let page = f.r.screen.scenes.last!
    f.show("作りものの本A", page: 1)
    f.repaint { _ in Self.endSheet(page.frame!, card: 245) }
    f.clock += 5
    await f.steps(4)
    f.r.screen.scenes.append(page)
    f.clock += 5
    await f.steps(4)
    #expect(f.turns == 0)
  }

  @Test("同じ番号の画面が続くときも、ふつうのめくりは1回ずつ数える")
  func samePlaceTurns() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    for i in 1...4 {
      f.show("作りものの本A", page: 2 + i / 2)
      f.clock += 5
      await f.steps(3)
      #expect(f.turns == i)
    }
  }

  @Test("離れて戻った直後(2 秒以内)に読み終えた画面へ進んでも・戻ったらもう読み終えた画面でも、読み終えたと伝える", arguments: [true, false])
  func endRightAfterReturn(_ pageFirst: Bool) async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 23)
    f.clock += 5
    await f.steps(3)
    let page = f.r.screen.scenes.last!
    await f.r.go(.none)
    await f.steps(1)
    f.clock += 5
    await f.r.go(Rig.kindle())
    if pageFirst { await f.steps(2) }
    f.show("作りものの本A", page: 23)
    f.repaint { _ in Self.endSheet(page.frame!, card: 28) }
    await f.steps(3)
    #expect(f.sent.contains { $0.type == "rs_book_end_screen" })
    #expect(f.turns == 1)
  }

  @Test("字を撮る間だけ表示が動いて戻ったら、同じページを読み直す(めくりは増えない)")
  func flicker() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.show("作りものの本A", page: 2)
    f.clock += 5
    await f.steps(1)
    let scene = f.r.screen.scenes.last!
    var n = 0
    f.r.screen.duringShot = { n += 1; if n == 3 { f.show("作りものの本A", page: 2, columns: 2) } }
    f.r.screen.afterShot = { if n == 3 { f.r.screen.scenes.append(scene) } }
    await f.steps(1)
    #expect(f.turns == 1 && f.texts.count == 1)
    f.r.screen.afterShot = nil
    await f.steps(3)
    #expect(f.turns == 1 && f.texts.count == 2 && f.reads == 2)
  }

  @Test("字を読むのが遅く、読み終える前に終えて始め直したら: 前の字は捨て、新しい計測には新しい本の字だけが渡る")
  func slowAcrossRestart() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    let old = f.session
    f.show("作りものの本A", page: 2)
    f.clock += 5
    var stuck = true
    f.duringRead = { while stuck { try? await Task.sleep(for: .milliseconds(1)) } }
    await f.steps(2, settle: false)
    await f.until { f.reads == 2 }
    await f.r.driver.end()
    f.show("まったく別の話", page: 1)
    #expect(await f.r.driver.read() == .started)
    f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    let fresh = f.session
    await f.steps(3, settle: false)
    #expect(f.texts == ["作りものの本A・1"])
    stuck = false
    await f.idle()
    #expect(f.sent.filter { $0.type == "rs_page" }.map { [$0.session, $0.text] } == [[old, "作りものの本A・1"], [fresh, "まったく別の話・1"]])
    #expect(f.turns == 1)
  }

  @Test("計測の途中で画面収録の許可が外れたら、めくりも字も増えない。戻れば続き")
  func permissionLost() async throws {
    let f = try await FlowRig()
    try await f.start("作りものの本A")
    f.r.screen.failure = .noPermission
    f.r.screen.fails = true
    f.show("作りものの本A", page: 2)
    f.clock += 5
    await f.steps(3)
    await f.r.poll(2)
    #expect(f.turns == 0 && f.texts.count == 1 && f.reads == 1)
    f.r.screen.fails = false
    await f.r.poll()
    await f.steps(3)
    #expect(f.texts == ["作りものの本A・1", "作りものの本A・2"])
  }

  @Test("窓の題で分かる本(Chrome): 撮っている間にタブの本が替わったら、その1枚を使わない")
  func titled() async throws {
    let f = try await FlowRig()
    f.show("本A", page: 1)
    await f.r.go(Rig.chrome("本A"))
    guard case .book(let a) = f.r.front else { return }
    #expect(await f.r.driver.answeredYes(a) == .started)
    f.flow.start(insets: BodyInsets(top: 90, bottom: 50), timer: false)
    await f.steps(2)
    #expect(f.texts == ["本A・1"])
    f.show("本A", page: 2)
    f.clock += 5
    await f.steps(1)
    var n = 0
    f.r.screen.duringShot = { n += 1; if n == 2 { f.r.front = Rig.chrome("本B") } }
    await f.steps(1)
    #expect(f.texts == ["本A・1"] && f.turns == 0)
    #expect(try await f.r.current() == nil)
  }
}
