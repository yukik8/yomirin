import AppKit
import Foundation
import Testing
@testable import YomirinKit

@MainActor
@Suite("本を読む窓(PDF)")
struct BookWindowTests {
  typealias Draw = (CGContext) -> Void
  static let across: Draw = { MadePDF.put($0, MadePDF.text(MadePDF.story.joined(separator: "\n")), 40, 60, 320, 440) }
  static let down: Draw = { MadePDF.put($0, MadePDF.text(MadePDF.story.joined(separator: "\n"), vertical: true), 40, 60, 320, 440, vertical: true) }
  static let cover: Draw = { MadePDF.put($0, MadePDF.text("雨の駅", size: 30), 40, 200, 320, 80) }

  func file(_ data: Data) throws -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "yomirin-\(UUID().uuidString)/雨の駅.pdf")
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: u)
    return u
  }

  func book(_ pages: [Draw]) async throws -> PDFBook {
    let u = try file(MadePDF.make(pages))
    defer { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
    return try await PDFBook.open(u)
  }

  func until(_ what: () -> Bool) async throws {
    for _ in 0..<3000 where !what() { try await Task.sleep(for: .milliseconds(10)) }
    #expect(what())
  }

  func press(_ w: BookWindowController, _ key: Int, _ flags: NSEvent.ModifierFlags = []) {
    let c = key == 0x20 ? " " : String(UnicodeScalar(key)!)
    w.view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: 0)!)
  }

  func click(_ w: BookWindowController, _ x: CGFloat, drag: CGFloat = 0) {
    func event(_ t: NSEvent.EventType, _ dx: CGFloat) -> NSEvent {
      NSEvent.mouseEvent(with: t, location: CGPoint(x: w.view.bounds.width * x + dx, y: 200), modifierFlags: [], timestamp: 0, windowNumber: w.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    }
    w.view.mouseDown(with: event(.leftMouseDown, -drag))
    w.view.mouseUp(with: event(.leftMouseUp, 0))
  }

  @Test("めくる向き: 縦書きは右へ。扉では決めず、字の無いページ(スキャン)は絵の書き方で決める")
  func direction() async throws {
    for (pages, want) in [([Self.across], false), ([Self.cover, Self.down], true), ([Self.cover, Self.across], false), ([Self.cover], nil),
                          (Array(repeating: Self.across, count: 4) + Array(repeating: Self.down, count: 12) + [Self.across], true), // 前付けと奥付が横書きの、縦の本
                          (Array(repeating: Self.across, count: 3) + [{ _ in }] + Array(repeating: Self.across, count: 3), false)] as [([Draw], Bool?)] {
      #expect(try await PDFText(data: MadePDF.make(pages)).rightToLeft() == want)
    }
    #expect(try await PDFText(data: PDFTextTests.scan(Self.down)).rightToLeft() == true)
    #expect(try await PDFText(data: PDFTextTests.scan(Self.across)).rightToLeft() == false)
    let b = try await book([Self.cover, Self.cover])
    #expect(b.rightToLeft == nil && b.step(left: true) == 1 && b.step(left: false) == 1) // 最初のページには、戻る先が無い
    b.turn(1)
    #expect(b.step(left: true) == -1 && b.step(left: false) == 1)
    await b.findDirection()
    #expect(b.rightToLeft == false && b.title == "雨の駅")
    b.chosen = true
    #expect(b.rightToLeft == true && b.step(left: true) == 1)
  }

  @Test("向きを見るページは、本の全体から 20 枚まで。真ん中に近い順")
  func samples() {
    #expect(PDFText.samples(1) == [0] && PDFText.samples(0) == [])
    #expect(Set(PDFText.samples(20)) == Set(0..<20) && PDFText.samples(20).prefix(3).allSatisfy { (8...11).contains($0) })
    let long = PDFText.samples(300)
    #expect(long.count == 20 && Set(long).count == 20 && long.allSatisfy { (0..<300).contains($0) } && abs(long[0] - 150) <= 15)
  }

  /// 線を n 本引いた、描くのに時間のかかるページ
  static func heavy(_ n: Int) -> Draw {
    { c in
      for k in 0..<n {
        c.move(to: CGPoint(x: k % 400, y: 0))
        c.addLine(to: CGPoint(x: (k * 7) % 400, y: 560))
        c.strokePath()
      }
    }
  }

  @Test("重いページへめくったら、少し待って前の絵を外す。通り過ぎるときは、次のページを待たせない")
  func patience() async throws {
    let b = try await book([Self.down, Self.down, Self.heavy(150_000), Self.down, Self.down]), w = BookWindowController(b)
    try await until { w.shown == 0 }
    w.turn(1)
    w.turn(1)
    #expect(w.shown == nil && w.view.image != nil) // すぐには白くしない
    try await until { w.view.image == nil || w.shown == 2 }
    #expect(w.shown == nil && w.view.position == .page(3, of: 5))
    w.turn(1)
    try await until { w.shown == 3 }
    w.window.close()
  }

  @Test("鍵は、向きを調べ終えるのを待たずにできる。調べている間も、いまのページの字を待たせない")
  func keyFirst() async throws {
    let b = try await book([Self.down] + (0..<19).map { _ in Self.heavy(20_000) }), w = BookWindowController(b)
    try await until { b.key != nil }
    #expect(b.rightToLeft == nil)
    _ = try await b.text.page(0)
    #expect(b.rightToLeft == nil)
    w.window.close()
  }

  @Test("⌘W で閉じる窓(本の窓・ダッシュボード)")
  func closable() {
    let w = ClosableWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    final class Closed: NSObject, NSWindowDelegate { var n = 0; func windowWillClose(_ notification: Notification) { n += 1 } }
    let c = Closed()
    w.delegate = c
    func key(_ s: String, _ m: NSEvent.ModifierFlags) -> Bool { w.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 13)!) }
    #expect(!key("w", []) && !key("w", [.command, .shift]) && c.n == 0)
    #expect(key("w", .command) && c.n == 1)
  }

  @Test("本の鍵は中身から作る。名前が違っても同じ本で、中身が違えば別の本")
  func key() async throws {
    let d = MadePDF.make([Self.down]), a = try file(d), c = try file(MadePDF.make([Self.across]))
    let e = a.deletingLastPathComponent().appending(path: "別の名前.pdf")
    try d.write(to: e)
    defer { for u in [a, c] { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) } }
    var keys: [String] = []
    for u in [a, e, c] {
      let b = try await PDFBook.open(u), w = BookWindowController(b)
      #expect(w.front == .none) // 鍵ができるまでは、計測を始められない
      await b.findKey()
      keys.append(try #require(b.key))
      guard case .book(let f) = w.front else { return #expect(Bool(false)) }
      #expect(f.site == "file" && f.key == b.key && f.title == b.title && f.windowID == w.window.windowNumber)
      w.window.close()
    }
    #expect(keys[0] == keys[1] && keys[0] != keys[2] && keys[0].wholeMatch(of: /file:[0-9a-f]{64}/) != nil)
  }

  @Test("キーと左右の端のクリックでめくる。端を越えず、真ん中のクリックと ⌘ 付きのキーではめくらない", arguments: [true, false])
  func turns(_ vertical: Bool) async throws {
    let b = try await book(Array(repeating: vertical ? Self.down : Self.across, count: 4)), w = BookWindowController(b)
    try await until { w.shown == 0 && b.rightToLeft != nil }
    let on = vertical ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey, back = vertical ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey
    press(w, back)
    #expect(b.index == 0)
    press(w, on)
    press(w, 0x20)
    #expect(b.index == 2)
    press(w, 0x20, .shift)
    press(w, on, .command)
    #expect(b.index == 1)
    click(w, vertical ? 0.05 : 0.95)
    #expect(b.index == 2)
    click(w, 0.5)
    click(w, vertical ? 0.05 : 0.95, drag: 40) // 引きずったあとは、めくらない
    click(w, vertical ? 0.95 : 0.05)
    #expect(b.index == 1)
    for _ in 0..<9 { press(w, 0x20) }
    #expect(b.index == 3 && w.view.position == .page(4, of: 4))
    try await until { w.shown == 3 }
    w.window.close()
  }

  @Test("紙は余白を残して窓に収まる。絵の大きさは窓に合い、途方もない大きさのページは白紙にして先へ進める")
  func sheet() async throws {
    for page in [CGSize(width: 400, height: 560), CGSize(width: 1200, height: 300), CGSize(width: 30, height: 9000)] {
      for size in [CGSize(width: 820, height: 1000), CGSize(width: 360, height: 420), CGSize(width: 1600, height: 500)] {
        let r = BookPageView.room(in: size), s = BookPageView.sheet(page, in: size)
        #expect(r.insetBy(dx: -0.5, dy: -0.5).contains(s) && r.minX >= 28 && size.height - r.maxY >= 40)
        #expect(abs(s.width / s.height - page.width / page.height) < 0.01 * page.width / page.height)
      }
    }
    let p = try PDFPictures(data: MadePDF.make([Self.across]))
    let image = try #require(await p.picture(0, in: CGSize(width: 800, height: 700), scale: 2)).image
    #expect(image.width == 1000 && image.height == 1400)
    let big = try PDFPictures(data: MadePDF.sized(CGSize(width: 2_000_000, height: 2_000_000)))
    #expect(await big.picture(0, in: CGSize(width: 800, height: 700), scale: 2) == nil)
    #expect(await p.picture(9, in: CGSize(width: 800, height: 700), scale: 2) == nil)
  }

  @Test("続けて速くめくっても、最後にいるページの絵になる。閉じたら知らせる")
  func fast() async throws {
    let pages: [Draw] = (0..<30).map { k in { MadePDF.put($0, MadePDF.text("\(k) 枚目", size: 40), 40, 60, 320, 200) } }
    let b = try await book(pages), w = BookWindowController(b)
    var closed = false
    w.onClose = { closed = true }
    for _ in 0..<29 { press(w, 0x20) }
    try await until { w.shown == 29 }
    let want = await b.pictures.picture(29, in: BookPageView.room(in: w.view.bounds.size).size, scale: w.window.backingScaleFactor)
    #expect(w.view.image?.dataProvider?.data as Data? == want?.image.dataProvider?.data as Data?)
    w.window.close()
    #expect(closed)
  }

  @Test("字を取るのも絵を作るのも、画面の列を使わない(塞いだままでも終わる)")
  func background() async throws {
    let d = MadePDF.make([Self.down]), t = try PDFText(data: d), p = try PDFPictures(data: d)
    #expect(Self.finishes { _ = try await t.page(0) })
    #expect(Self.finishes { _ = await t.rightToLeft() })
    #expect(Self.finishes { _ = await p.picture(0, in: CGSize(width: 800, height: 700), scale: 2) })
    #expect(!Self.finishes(within: 0.2) { await MainActor.run {} }) // 画面の列が要るものは終わらない
  }

  /// 自分の列を持つ実行役。ほかのテストが並んで走り、みんなで使う列が混んでいても、番を待たない
  final class Own: TaskExecutor {
    private let queue = DispatchQueue(label: "own", qos: .userInitiated)
    func enqueue(_ job: consuming ExecutorJob) {
      let job = UnownedJob(job)
      queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
  }

  /// 画面の列を塞いだまま待って、終わるか(actor の中の仕事も、この実行役の列で動く)
  static func finishes(within limit: Double = 60, _ work: @escaping @Sendable () async throws -> Void) -> Bool {
    let done = DispatchSemaphore(value: 0)
    Task.detached(executorPreference: Own()) {
      try? await work()
      done.signal()
    }
    return done.wait(timeout: .now() + limit) == .success
  }
}
