import AppKit
import Foundation
import Testing
@testable import YomirinKit

/// 本物の核 + よみりんの窓で開いた本。核と窓から絵へ送った合図を、順に1つの列で見る。
@MainActor
final class BookRig {
  let r: Rig
  let w: BookWindowController
  let flow: BookFlow
  var pages: [[String: Any]] = []
  var frames: [[String: Any]] = []
  private let t = BookWindowTests()

  /// このページの絵は、nil にするまでできない
  var held: Int?

  convenience init(_ draw: [BookWindowTests.Draw], held: Int? = nil) async throws { try await self.init(BookWindowTests().book(draw), held: held) }

  init(_ book: any WindowBook, held: Int? = nil) async throws {
    let r = try await Rig()
    self.r = r
    w = BookWindowController(book)
    self.held = held
    var me: BookRig?
    flow = BookFlow(driver: r.driver, core: { [weak r] fn, args in try await r?.core.invoke(fn, args) }, send: { _, msg in
      me?.r.sent.append(msg["type"] as! String)
      if let p = msg["page"] as? [String: Any] { me?.pages.append(p) }
      if let f = msg["rect"] as? [String: Any] { me?.frames.append(f) }
    })
    me = self
    (book as? PDFBook)?.pictures.hold = { [weak self] i in while self?.held == i, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
    r.driver.onStop = { [weak flow] in flow?.stop() }
    let w = w
    try await t.until { w.shown == 0 && w.book.key != nil && (w.book.rightToLeft != nil || !(w.book is PDFBook)) }
  }

  /// 前に出して、たずねられて「はい」
  func begin() async throws {
    await r.go(w.front)
    guard case .book(let b) = w.front else { throw CancellationError() }
    #expect(await r.driver.answeredYes(b) == .started)
    r.sent = []
    flow.start(w)
    try await settle()
  }

  func settle() async throws {
    try await t.until { self.w.shown != nil && self.w.shown == self.w.book.here && self.flow.idle }
  }

  /// 送った合図。機械が混むと、めくった先の絵が遅れて、白い紙にした合図(rs_visible)がはさまることがあるので、除いて見る
  var sent: [String] { r.sent.filter { $0 != "rs_visible" } }
  func text(_ i: Int) -> String { ((pages[i]["lines"] as? [[String: Any]]) ?? []).compactMap { $0["t"] as? String }.joined() }
  func turns() throws -> Int { try r.rows("events").count { $0["type"] as? String == "page_turn" } }
}

@MainActor
@Suite("よみりんの窓で開いた本の計測", .serialized)
struct BookFlowTests {
  static func words(_ s: String) -> BookWindowTests.Draw { { MadePDF.put($0, MadePDF.text(s + "。" + MadePDF.story.joined()), 40, 60, 320, 440) } }
  static let three = ["一枚目", "二枚目", "三枚目"].map { words($0) }

  @Test("たずねて始まり、めくるたびに、枠 → めくり → 字の順に渡す。1枚も撮らない。本棚にも出る")
  func normal() async throws {
    let b = try await BookRig(Self.three)
    try await b.begin()
    #expect(b.r.prompts == ["雨の駅"])
    #expect(b.r.sent == ["rs_text", "rs_page"] && b.text(0).hasPrefix("一枚目"))
    try await BookWindowTests().until { (b.w.book as? PDFBook)?.made[1] != nil } // 次のページの絵ができてからめくれば、白い紙ははさまらない
    b.w.turn(1)
    try await b.settle()
    #expect(b.r.sent == ["rs_text", "rs_page", "rs_text", "rs_page_turn", "rs_page"] && b.text(1).hasPrefix("二枚目"))
    b.w.turn(-1)
    try await b.settle()
    #expect(b.text(2).hasPrefix("一枚目") && b.r.sent.count { $0 == "rs_page_turn" } == 2)
    // 字の箱は、窓の中の紙の上にある
    let f = b.w.sheet, line = try #require((b.pages[0]["lines"] as? [[String: Any]])?.first)
    #expect(b.frames[0]["left"] as? Double == Double(f.minX) && b.frames[0]["bottom"] as? Double == Double(f.maxY))
    #expect(f.contains(CGPoint(x: line["l"] as! Double, y: line["top"] as! Double)) && f.contains(CGPoint(x: line["r"] as! Double, y: line["b"] as! Double)))
    #expect(f.minY >= b.w.window.frame.height - b.w.view.frame.height + 20) // 題の帯の分だけ下
    #expect(b.r.screen.shots.isEmpty)
    await #expect(throws: CaptureGate.Refused.closed) { try await b.r.driver.gate.shoot(try #require(b.r.driver.live?.pass), .whole(pxPerPt: nil)) }
    #expect(try b.r.rows("pages").map { $0["url"] as? String } == [b.w.book.key])
    await b.r.driver.end()
    b.r.sent = []
    b.w.turn(1)
    try await b.settle()
    #expect(b.r.sent.isEmpty && b.r.screen.shots.isEmpty) // 終えたあとは、何も渡さない
    b.w.window.close()
  }

  @Test("めくりと字は、絵が出てから渡す。重いページを通り過ぎたら、そのページは数えない")
  func heavy() async throws {
    let b = try await BookRig([Self.three[0], Self.three[1], Self.three[1], Self.three[2]], held: 2)
    try await b.begin()
    b.w.turn(1)
    try await b.settle()
    b.r.sent = []
    b.w.turn(1)
    #expect(b.w.shown == nil && b.w.view.image != nil && b.r.sent.isEmpty)
    // 白い紙にしたら、待つ時間を前のページの標本に入れないよう、絵に知らせる。めくりはまだ
    try await BookWindowTests().until { !b.r.sent.isEmpty || b.w.shown != nil }
    #expect(b.w.shown == nil && b.w.view.image == nil && b.r.sent == ["rs_visible"])
    b.r.sent = []
    b.w.turn(1)
    try await b.settle()
    #expect(b.sent == ["rs_text", "rs_page_turn", "rs_book_end", "rs_page"] && b.text(2).hasPrefix("三枚目"))
    b.w.window.close()
  }

  @Test("最後のページからさらに進んだら「読み終えた」。その前には送らない")
  func past() async throws {
    let b = try await BookRig(Self.three)
    try await b.begin()
    b.w.turn(1)
    try await b.settle()
    #expect(!b.r.sent.contains("rs_book_end"))
    b.w.turn(1)
    try await b.settle()
    #expect(b.r.sent.contains("rs_book_end") && !b.r.sent.contains("rs_book_end_screen"))
    b.w.turn(1)
    try await BookWindowTests().until { b.r.sent.last == "rs_book_end_screen" }
    b.w.window.close()
  }

  @Test("前に無い間のめくりは数えない。戻ったら、いま見えているページを渡す")
  func away() async throws {
    let b = try await BookRig(Self.three)
    try await b.begin()
    b.r.sent = []
    await b.r.go(.none)
    b.w.turn(1)
    try await b.settle()
    #expect(!b.r.sent.contains("rs_page_turn") && !b.r.sent.contains("rs_page") && b.r.sent.contains("rs_page_gone"))
    b.r.sent = []
    await b.r.go(b.w.front)
    b.flow.returned()
    try await b.settle()
    #expect(b.r.sent.filter { $0 != "rs_page_turn" } == b.r.sent && b.r.sent.suffix(2) == ["rs_text", "rs_page"] && b.text(1).hasPrefix("二枚目"))
    b.w.turn(1)
    try await b.settle()
    #expect(b.r.sent.contains("rs_page_turn"))
    b.w.window.close()
  }

  @Test("重ねた絵が動き始めたら、いまのページの字と「最後のページ」を渡し直す。めくりは渡さない")
  func resend() async throws {
    let b = try await BookRig([Self.three[0]])
    try await b.begin()
    #expect(b.r.sent == ["rs_text", "rs_book_end", "rs_page"])
    b.r.sent = []
    b.flow.resend()
    #expect(b.r.sent == ["rs_book_end", "rs_page"] && b.text(1) == b.text(0))
    await b.r.driver.end()
    b.r.sent = []
    b.flow.resend()
    #expect(b.r.sent.isEmpty)
    b.w.window.close()
  }

  @Test("前に無い間に窓の大きさが替わったら、戻ったときに枠と字の場所を渡し直す。替わっていなければ何も渡さない")
  func awayResize() async throws {
    let b = try await BookRig(Self.three)
    try await b.begin()
    for size in [CGSize(width: 600, height: 700), nil] {
      await b.r.go(.none)
      b.r.sent = []
      if let size { b.w.window.setContentSize(size) }
      try await b.settle()
      try await Task.sleep(for: .milliseconds(300))
      #expect(b.r.sent.isEmpty)
      await b.r.go(b.w.front)
      b.flow.returned()
      b.w.onEvent?(.moved) // 窓の大きさの知らせが遅れて届いて、重なることがある
      try await b.settle()
      #expect(b.r.sent == (size == nil ? [] : ["rs_text", "rs_page"]))
    }
    #expect(b.frames.last?["right"] as? Double == Double(b.w.sheet.maxX))
    b.w.window.close()
  }

  @Test("窓の大きさを替えてすぐ、めくって戻っても、枠は新しい場所になる。めくりに数えない")
  func resizeAndBack() async throws {
    let b = try await BookRig(Self.three)
    try await b.begin()
    b.r.sent = []
    b.w.window.setContentSize(CGSize(width: 600, height: 700))
    b.w.turn(1)
    b.w.turn(-1)
    try await BookWindowTests().until { !b.r.sent.isEmpty && b.w.shown == 0 && b.flow.idle }
    #expect(b.sent == ["rs_text", "rs_page"] && b.frames.last?["right"] as? Double == Double(b.w.sheet.maxX))
    b.w.window.close()
  }

  @Test("絵を待つ間に始めたら、そのページは標本にしない(絵が動き始めたときも伝え直す)。次のページからは、する")
  func startWaiting() async throws {
    let b = try await BookRig(Self.three, held: 1)
    b.w.turn(1)
    try await BookWindowTests().until { b.w.view.image == nil } // 白い紙になってから始める
    #expect(b.w.shown == nil)
    await b.r.go(b.w.front)
    guard case .book(let f) = b.w.front else { return #expect(Bool(false)) }
    #expect(await b.r.driver.answeredYes(f) == .started)
    b.r.sent = []
    b.flow.start(b.w)
    #expect(b.w.shown == nil && b.r.sent == [])
    b.held = nil
    try await b.settle()
    #expect(b.r.sent == ["rs_text", "rs_visible", "rs_page"])
    b.r.sent = []
    b.flow.resend()
    #expect(b.r.sent.first == "rs_visible")
    b.w.turn(1)
    try await BookWindowTests().until { b.r.sent.contains("rs_page_turn") }
    b.r.sent = []
    b.flow.resend()
    #expect(!b.r.sent.contains("rs_visible"))
    b.w.window.close()
  }

  @Test("窓の大きさを替えたら、枠と字の場所だけ渡し直す。めくりに数えない")
  func resize() async throws {
    let b = try await BookRig(Self.three)
    try await b.begin()
    b.r.sent = []
    b.w.window.setContentSize(CGSize(width: 600, height: 700))
    try await BookWindowTests().until { b.r.sent.count >= 2 && b.flow.idle }
    #expect(b.r.sent == ["rs_text", "rs_page"] && b.text(1) == b.text(0))
    #expect(b.frames.last?["right"] as? Double == Double(b.w.sheet.maxX) && b.frames.last?["right"] as? Double != b.frames[0]["right"] as? Double)
    b.w.window.close()
  }

  @Test("鍵ができる前に選んだ向きも覚える。次に開いたら、その向きになる")
  func settle() async throws {
    let r = try await Rig(), n = BookNotes(r.sql), d = MadePDF.make(Self.three)
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
    try d.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let a = try await PDFBook.open(url), b = try await PDFBook.open(url)
    a.chosen = true
    await n.settle(a) // 鍵がまだ
    await a.findKey()
    await n.settle(a)
    await b.findKey()
    await n.settle(b)
    #expect(b.chosen == true)
  }

  @Test("選んだめくる向きを本ごとに覚え、全消去で消える")
  func notes() async throws {
    let r = try await Rig(), n = BookNotes(r.sql)
    #expect(await n.rightToLeft("file:a") == nil)
    await n.set("file:a", rightToLeft: true)
    await n.set("file:b", rightToLeft: false)
    await n.set("file:a", rightToLeft: false)
    #expect(await n.rightToLeft("file:a") == false)
    #expect(await BookNotes(r.sql).rightToLeft("file:b") == false)
    for k in 0..<(BookNotes.most + 5) { await n.set("file:\(k)", rightToLeft: true) }
    #expect(await n.rightToLeft("file:a") == nil)
    #expect(await n.rightToLeft("file:\(BookNotes.most + 4)") == true)
    _ = try await r.core.invoke("fromPage", [["type": "wipe_all"] as [String: Any]])
    #expect(await n.rightToLeft("file:\(BookNotes.most + 4)") == nil)
  }
}
