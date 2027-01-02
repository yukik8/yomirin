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

  func click(_ w: BookWindowController, _ x: CGFloat) {
    w.view.mouseUp(with: NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: w.view.bounds.width * x, y: 200), modifierFlags: [], timestamp: 0, windowNumber: w.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!)
  }

  @Test("めくる向き: 縦書きは右へ。扉では決めず、字の無いページ(スキャン)は絵の書き方で決める")
  func direction() async throws {
    for (pages, want) in [([Self.across], false), ([Self.cover, Self.down], true), ([Self.cover, Self.across], false), ([Self.cover], nil)] as [([Draw], Bool?)] {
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
    click(w, vertical ? 0.95 : 0.05)
    #expect(b.index == 1)
    for _ in 0..<9 { press(w, 0x20) }
    #expect(b.index == 3 && w.view.place == (4, 4))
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
    #expect(w.view.picture?.image.dataProvider?.data as Data? == want?.image.dataProvider?.data as Data?)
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
