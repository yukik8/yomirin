import AppKit
import Foundation
import Testing
@testable import YomirinKit

@MainActor
@Suite("EPUB を窓でめくって読む", .serialized)
struct EPUBPagerTests {
  static let fit = Fit(box: EPUBBookTests.room, scale: 1)
  let t = BookWindowTests()

  func pager(_ bodies: [String], _ css: String = "", direction: String = "") throws -> EPUBPager {
    EPUBPager(try EPUBBookTests().book(bodies, css, direction: direction), title: "ファイルの名前", data: Data(bodies.joined().utf8))
  }
  static let three = [EPUBBookTests.body(14), "<p>短い章。</p>", EPUBBookTests.body(9, "号")]

  func text(_ p: EPUBPager, _ l: Leaf) async throws -> String { try await p.read(l)?.lines.map(\.text).joined() ?? "" }

  /// 1枚ずつ終わりまで。[id と字]
  func all(_ p: EPUBPager) async throws -> [(id: Int, text: String)] {
    var out: [(id: Int, text: String)] = []
    repeat {
      let l = try #require(await p.make(Self.fit))
      out.append((l.id, try await text(p, l)))
      #expect(l.isLast == (p.position == .percent(100)))
      if out.count % 2 == 0 { await p.prepare(Self.fit) } // 作り置きがあっても無くても同じ
    } while p.turn(1) && out.count < 100
    return out
  }

  @Test("章を越えても、めくり1回で1枚進む。戻ると、同じ1枚(id)が同じ字で出る。端では止まる")
  func through() async throws {
    let p = try pager(Self.three)
    #expect(p.title == "雨の駅" && p.position == nil && p.here == nil && !p.turn(1))
    let s = try await all(p)
    #expect(s.count >= 5 && Set(s.map(\.id)).count == s.count)
    #expect(s.map(\.text).joined() == [14, 9].map { n in "雨の駅" + (0..<n).map { "\($0)\(n == 14 ? "番" : "号")。\(EPUBTextTests.story[0])" }.joined() }.joined(separator: "短い章。"))
    for k in s.indices.reversed().dropFirst() {
      #expect(p.turn(-1))
      let l = try #require(await p.make(Self.fit)), now = try await text(p, l)
      #expect(l.id == s[k].id && now == s[k].text)
    }
    #expect(p.isFirst && !p.turn(-1))
  }

  @Test("続けてめくっても、めくった数だけ進む(章をいくつまたいでも)。行き過ぎたら端で止まる")
  func quick() async throws {
    let p = try pager(Self.three), s = try await all(p), n = s.count
    for (from, steps) in [(0, 2), (0, n - 1), (n - 1, -2), (n - 1, 1 - n), (1, n - 2), (n - 2, 2 - n)] {
      let q = try pager(Self.three)
      _ = await q.make(Self.fit)
      for (go, count) in [(1, from), (steps.signum(), abs(steps))] {
        for _ in 0..<count { #expect(q.turn(go)) }
        #expect(count == 0 || q.here == nil)
        _ = await q.make(Self.fit)
      }
      let l = try #require(await q.make(Self.fit)), now = try await text(q, l)
      #expect(now == s[from + steps].text, "\(from) \(steps)")
    }
    for (go, want) in [(1, n - 1), (-1, 0)] {
      for _ in 0..<40 { _ = p.turn(go) }
      let l = try #require(await p.make(Self.fit)), now = try await text(p, l)
      #expect(now == s[want].text && p.here == l.id)
    }
    // 進んで戻れば、絵を待たずに元の1枚
    let here = p.here
    #expect(p.turn(1) && p.here == nil && p.turn(-1) && p.here == here && p.ready(Self.fit) != nil)
  }

  @Test("窓の大きさを替えたら、いた所の字が見える1枚に組み直す。id は同じで、組み方(form)が替わる。組み直しの間のめくりも数える")
  func resize() async throws {
    let p = try pager(Self.three)
    _ = await p.make(Self.fit)
    _ = p.turn(2)
    let a = try #require(await p.make(Self.fit)), first = try await text(p, a).prefix(8), small = Fit(box: CGSize(width: 420, height: 500), scale: 1)
    #expect(p.ready(small) == nil && p.here == a.id)
    let b = try #require(await p.make(small)), now = try await text(p, b)
    #expect(b.id == a.id && b.form != a.form && now.contains(first))
    await p.prepare(small)
    #expect(p.turn(1))
    let next = try #require(p.ready(small)), after = try await text(p, next)
    #expect(next.id != a.id && after != now)
    // 細かさだけが替わったら、見えている字は同じ
    let fine = try #require(await p.make(Fit(box: small.box, scale: 2)))
    #expect(fine.id == next.id && fine.form == next.form && fine.image?.width == 840)
    // 組み直しを待つ間にめくる
    _ = p.ready(Self.fit)
    #expect(p.turn(1))
    let c = try #require(await p.make(Self.fit)), moved = try await text(p, c)
    #expect(c.id != next.id && moved != after)
    // 終わりの1枚でも、窓を小さくすると続きができることがある。組み直すまでは、端と決めない
    let one = try pager([EPUBBookTests.body(4)]), whole = try #require(await one.make(Self.fit))
    #expect(whole.isLast && !one.turn(1))
    _ = one.ready(small)
    #expect(one.turn(1))
    let rest = try #require(await one.make(small)), tail = try await text(one, rest)
    #expect(rest.id != whole.id && !tail.isEmpty && !tail.contains("雨の駅"))
  }

  @Test("開けない章は白い紙で1枚。めくりはそこで止まらない")
  func broken() async throws {
    let p = try pager(["<p>前。</p>", "壊", "<p>後。</p>"]), s = try await all(p)
    #expect(s.map(\.text) == ["前。", "", "後。"])
  }

  @Test("めくる向き: 本の決まり → 縦書きの字の画面があったか。本人が選べばそれ")
  func direction() async throws {
    for (css, rule, want) in [(EPUBTextTests.down, "", true), ("", "", false), (EPUBTextTests.down, " page-progression-direction=\"ltr\"", false), ("", " page-progression-direction=\"rtl\"", true)] as [(String, String, Bool?)] {
      let p = try pager(["<p>字。</p>"], css, direction: rule)
      _ = await p.make(Self.fit)
      #expect(p.rightToLeft == want, "\(css) \(rule)")
      p.chosen = false
      #expect(p.rightToLeft == false)
    }
  }

  @Test("向きの書かれていない本: 横書きなら、最初の1枚から ← は戻る。扉だけ横書きの縦書きの本は、次の1枚を作ったところで分かる")
  func directionFound() async throws {
    let p = try pager(["<p>字。</p>", "<p>次。</p>"])
    #expect(p.rightToLeft == nil)
    _ = await p.make(Self.fit)
    #expect(p.step(left: true) == -1 && p.step(left: false) == 1)
    let q = try pager(["<p>扉。</p>", "<div style=\"writing-mode: vertical-rl\"><p>字。</p></div>"], "body:has(div) { writing-mode: vertical-rl }")
    _ = await q.make(Self.fit)
    #expect(q.rightToLeft == false)
    await q.prepare(Self.fit)
    #expect(q.step(left: true) == 1 && q.step(left: false) == -1)
  }

  @Test("開けない章の紙には、その一言を出す。計測の字には入れない。次の1枚では消える")
  func note() async throws {
    let p = try pager(["<p>前。</p>", "壊", "<p>後。</p>"]), b = try await BookRig(p)
    try await b.begin()
    #expect(b.w.view.note == nil)
    b.w.turn(1)
    try await t.until { b.w.view.note == "この章は開けませんでした" }
    #expect(b.w.view.spoken == "この章は開けませんでした")
    try await b.settle()
    b.w.turn(1)
    try await t.until { b.w.view.note == nil && b.w.view.spoken == nil }
    try await b.settle()
    #expect(!b.pages.indices.map { b.text($0) }.joined().contains("開けません") && b.text(b.pages.count - 1) == "後。")
  }

  @Test("ファイルから開く。鍵は中身から作る。鍵のかかった本・読めないファイルは断る")
  func opening() async throws {
    let d = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: d) }
    func file(_ name: String, _ parts: [MadeZip.Part]) throws -> URL { let u = d.appending(path: name); try MadeZip(parts: parts).data.write(to: u); return u }
    let a = try await EPUBPager.open(file("a.epub", MadeEPUB.parts())), b = try await EPUBPager.open(file("b.epub", MadeEPUB.parts()))
    for p in [a, b] { #expect(p.key == nil); await p.findKey() }
    #expect(a.key == b.key && a.key?.wholeMatch(of: /file:[0-9a-f]{64}/) != nil && a.title == "傘と鈴の はなし")
    await #expect(throws: EPUBFile.Refused.locked) { _ = try await EPUBPager.open(file("c.epub", MadeEPUB.parts([.init(name: "META-INF/rights.xml", data: Data([1]))]))) }
    await #expect(throws: EPUBFile.Refused.unreadable) { _ = try await EPUBPager.open(file("d.epub", [])) }
  }

  // MARK: 計測とつなぐ

  @Test("計測: めくるたびに、枠 → めくり → 字。章を越えても1回。最後の1枚の先は「読み終えた」")
  func flow() async throws {
    let p = try pager(Self.three, EPUBTextTests.down), b = try await BookRig(p)
    try await b.begin()
    #expect(b.r.prompts == ["雨の駅"] && b.sent == ["rs_text", "rs_page"] && b.text(0).hasPrefix("雨の駅0番。"))
    var turns = 0
    while b.w.leaf?.isLast != true, turns < 50 {
      b.r.sent = []
      b.w.turn(1)
      try await b.settle()
      turns += 1
      #expect(b.sent == (b.w.leaf?.isLast == true ? ["rs_text", "rs_page_turn", "rs_book_end", "rs_page"] : ["rs_text", "rs_page_turn", "rs_page"]))
    }
    #expect(try b.turns() == turns && turns > 3 && b.pages.count == turns + 1)
    #expect((0...turns).map { b.text($0) }.joined() == [14, 9].map { n in "雨の駅" + (0..<n).map { "\($0)\(n == 14 ? "番" : "号")。\(EPUBTextTests.story[0])" }.joined() }.joined(separator: "短い章。"))
    b.w.turn(1)
    try await t.until { b.r.sent.last == "rs_book_end_screen" }
    // 字の箱は、窓の中の紙の上にある
    let box = (b.pages.last?["lines"] as? [[String: Any]])?.first, sheet = b.w.sheet
    #expect(sheet.contains(CGPoint(x: box?["l"] as? Double ?? -1, y: box?["top"] as? Double ?? -1)))
    b.w.window.close()
  }

  @Test("計測: 読んでいる途中に窓の大きさを替えたら、字を取り直し、そのページは標本にしない。めくりに数えない。次のページからは、する")
  func flowResize() async throws {
    let b = try await BookRig(pager(Self.three))
    try await b.begin()
    b.w.turn(1)
    try await b.settle()
    let n = try b.turns()
    for away in [false, true] {
      if away { await b.r.go(.none) }
      b.r.sent = []
      let form = b.w.leaf?.form, had = b.pages.count
      b.w.window.setContentSize(away ? CGSize(width: 900, height: 900) : CGSize(width: 620, height: 640))
      try await t.until { b.w.leaf?.form != form }
      try await b.settle()
      if away {
        #expect(b.r.sent == [])
        await b.r.go(b.w.front)
        b.flow.returned()
        try await b.settle()
      }
      #expect(b.r.sent == ["rs_text", "rs_visible", "rs_page"] && b.pages.count == had + 1)
      b.r.sent = []
      b.flow.resend()
      #expect(b.r.sent.first == "rs_visible")
    }
    // 前に無い間に替えて、元に戻した。枠は同じでも、組み直したことは伝える
    await b.r.go(.none)
    b.r.sent = []
    for size in [CGSize(width: 620, height: 640), CGSize(width: 900, height: 900)] {
      let form = b.w.leaf?.form
      b.w.window.setContentSize(size)
      try await t.until { b.w.leaf?.form != form }
    }
    try await b.settle()
    await b.r.go(b.w.front)
    b.flow.returned()
    try await b.settle()
    #expect(b.r.sent == ["rs_text", "rs_visible", "rs_page"] && b.w.leaf?.form == 4)
    #expect(try b.turns() == n)
    b.w.turn(1)
    try await b.settle()
    #expect(try b.turns() == n + 1)
    b.r.sent = []
    b.flow.resend()
    #expect(b.r.sent == ["rs_page"])
    b.w.window.close()
  }

  @Test("読み上げ(VoiceOver)には、いまの1枚の字を渡す。PDF も同じ。使っていなければ渡さない", arguments: [true, false])
  func spoken(_ epub: Bool) async throws {
    let book: any WindowBook = if epub { try pager(Self.three) } else { try await t.book(BookFlowTests.three) }
    let w = BookWindowController(book)
    w.speaks = { true }
    try await t.until { w.view.spoken != nil }
    #expect(w.view.spoken?.hasPrefix(epub ? "雨の駅0番。" : "一枚目。") == true && w.view.accessibilityRole() == .staticText && w.view.accessibilityValue() as? String == w.view.spoken)
    let before = w.view.spoken
    w.turn(1)
    try await t.until { w.view.spoken != nil && w.view.spoken != before }
    #expect(epub || w.view.spoken?.hasPrefix("二枚目。") == true)
    w.speaks = { false }
    w.turn(1)
    try await t.until { w.shown != nil && w.view.spoken == nil }
    try await Task.sleep(for: .milliseconds(100))
    #expect(w.view.spoken == nil && w.view.accessibilityRole() == .image)
    w.window.close()
  }
}
