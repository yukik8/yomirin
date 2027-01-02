import CoreGraphics
import Foundation
import Testing
@testable import YomirinKit

/// 作りものの画面。何を撮ったかを数え、いまの中身の番号を絵の色に入れる(撮った時点の中身を、あとで読む)。
@MainActor
final class FakeScreen: @preconcurrency ScreenSource {
  struct Scene { var top: [BookBands.Line] = [], bottom: [BookBands.Line] = [], frame: GrayFrame? }
  var scenes: [Scene] = []
  var shots: [ShotArea] = []
  var fails = false
  var failure = CaptureGate.Refused.noWindow
  /// 撮る途中(許可を確かめる前)・読む途中に挟む
  var duringShot: (() async -> Void)?
  /// 撮る直前に、何を撮るかを見て挟む
  var beforeShot: ((ShotArea) -> Void)?
  /// 撮ったあと、絵を渡す前に挟む
  var afterShot: (() -> Void)?
  var duringRead: (() async -> Void)?
  var size = CGSize(width: 400, height: 300)
  /// 本文を読む1枚を、見張りのコマとずらして描く(pt。画素の並びが、縮めてもぴったりとは合わないように)
  var shift: CGFloat?

  func show(_ title: String?, page: Int = 3, pane: CGFloat = 0, percent: String = "%") {
    let head = title.map { [BookBands.Line($0, CGRect(x: 150 - pane / 2, y: 61, width: 100, height: 11))] } ?? []
    scenes.append(Scene(
      top: head + (pane > 0 ? [BookBands.Line("注釈", CGRect(x: 400 - pane / 2 - 13, y: 48, width: 26, height: 15))] : []),
      bottom: [
        BookBands.Line("23ページ中の\(page)ページ目", CGRect(x: 20, y: 265, width: 108, height: 11)),
        BookBands.Line("\(page * 4)\(percent)", CGRect(x: 360 - pane + (pane > 0 ? 3 : 0), y: 265, width: 20, height: 11)),
      ]
    ))
  }
  /// 本の中のページの一覧: 下の帯には何も無く、その上の真ん中にページの表示、上の真ん中に書名
  func showOverview(_ title: String?, page: Int = 14, pane: CGFloat = 0) {
    show(title, page: page, pane: pane)
    scenes[scenes.count - 1].bottom = [BookBands.Line("23ページ中の\(page)ページ目・章を読み終えるまで 5分", CGRect(x: pane > 0 ? 8 : 90, y: 199, width: pane > 0 ? 180 : 220, height: 11))]
  }
  /// 本の中の検索: 右上に Cancel だけ
  func showSearch() { scenes.append(Scene(top: [BookBands.Line("Cancel", CGRect(x: 365, y: 59, width: 30, height: 9))])) }
  /// 画面が替わる途中: 字がほとんど無い
  func showBlank() { scenes.append(Scene(top: [BookBands.Line("Kindle", CGRect(x: 80, y: 4, width: 44, height: 13)), BookBands.Line("ET", CGRect(x: 350, y: 42, width: 13, height: 8))])) }
  func showLibrary() { scenes.append(Scene(bottom: [BookBands.Line("すべて", CGRect(x: 20, y: 265, width: 40, height: 11))])) }

  func shoot(windowID: Int, area: ShotArea, allowed: @MainActor () -> Bool) async throws -> Shot {
    if let f = duringShot { await f() }
    guard allowed() else { throw CaptureGate.Refused.closed }
    if fails { throw failure }
    shots.append(area)
    beforeShot?(area)
    defer { afterShot?() }
    let rect = area.rect(in: size)
    if let s = area.pxPerPt, let f = scenes.last?.frame { return Shot(image: Self.image(f), window: size, rect: rect, scale: s) }
    if case .whole = area, let f = scenes.last?.frame {
      return Shot(image: Self.image(scenes.count - 1, rect.size, f, shift), window: size, rect: rect, scale: 1)
    }
    return Shot(image: Self.image(scenes.count - 1, rect.size), window: size, rect: rect, scale: 1)
  }

  static func image(_ f: GrayFrame) -> CGImage {
    CGImage(
      width: f.width, height: f.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: f.width, space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: CGDataProvider(data: Data(f.pixels) as CFData)!,
      decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
  }

  static func image(_ n: Int, _ size: CGSize, _ frame: GrayFrame? = nil, _ shift: CGFloat? = nil) -> CGImage {
    let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [CGFloat(n) / 255, 0, 0, 1])!)
    ctx.fill(CGRect(origin: .zero, size: size))
    if let frame { // 見張りのコマと同じ絵。何番目の画面かの色は、読む帯ごとの左上の角にだけ残す
      ctx.interpolationQuality = shift == nil ? .none : .high
      ctx.draw(image(frame), in: CGRect(origin: CGPoint(x: shift ?? 0, y: shift ?? 0), size: size))
      for top in [0, size.height - 130, size.height - 50] { ctx.fill(CGRect(x: 0, y: size.height - top - 4, width: 4, height: 4)) }
    }
    return ctx.makeImage()!
  }

  func recognize(_ image: CGImage, _ rect: CGRect) async throws -> [BookBands.Line] {
    let n = Int(BookBands.pixels(image, rows: 1)[0])
    if let f = duringRead { await f() }
    return rect.minY == 0 ? scenes[n].top : scenes[n].bottom.filter { rect.contains($0.box) }
  }
}

/// 作りものの画面 + 本物の核(JSContext・メモリの中の SQLite)。
@MainActor
final class Rig {
  let screen = FakeScreen()
  let db: SQLiteBridge
  let sql: SharedSQL
  var core: JSCoreHost!
  var driver: SessionDriver!
  var front: FrontState = .none
  var time = Date(timeIntervalSince1970: 1_000)
  var prompts: [String] = []
  var sent: [String] = []
  var fetched = 0
  /// 最後の操作からの秒
  var idle = 1.0
  /// 動き出した時計(間隔・鳴らす)と、止めた時計の番号
  var clocks: [(interval: TimeInterval, fire: @MainActor () -> Void)] = []
  var stopped: Set<Int> = []
  /// 記録の書き込みを、数えて何本目で失敗させるか(1 から。nil なら失敗しない)
  var failWrite: Int?
  /// 核の SQL を1本流すたびに呼ぶ(ダッシュボードの SQL を挟むテスト用)
  var onCoreSQL: (@MainActor (_ statement: String) -> Void)?
  var writes = 0

  init(onboarded: Bool = true) async throws {
    db = try SQLiteBridge(path: nil)
    sql = SharedSQL(db)
    let gate = CaptureGate(source: screen)
    let screen = screen
    driver = SessionDriver(
      gate: gate, reader: BookBands.Reader(gate: gate) { try await screen.recognize($0, $1) },
      core: { [weak self] fn, args in
        guard let self else { return nil }
        return try await self.core.invoke(fn, args)
      },
      liveFront: { [weak self] in self?.front ?? .none }, now: { [weak self] in self?.time ?? Date() },
      every: { [weak self] interval, fire in
        self?.clocks.append((interval, fire))
        let n = (self?.clocks.count ?? 1) - 1
        return { self?.stopped.insert(n) }
      }
    )
    driver.onPrompt = { [weak self] b in if let b { self?.prompts.append(b.title) } }
    let prelude = try String(contentsOf: JSCoreHostTests.repo.appending(path: "apps/shared/shell/jsc-prelude.js"), encoding: .utf8)
    core = try JSCoreHost(prelude: prelude, bundle: try JSCoreHostTests.bundle(), env: ["version": "0", "store": false, "userAgent": "t"]) { [weak self] method, args in
      guard let self else { return nil }
      switch method {
      case "sql":
        if !(args[0] as! String).hasPrefix("SELECT") {
          self.writes += 1
          if self.writes == self.failWrite { throw CaptureGate.Refused.noWindow }
        }
        defer { self.onCoreSQL?(args[0] as! String) }
        return try self.sql.core(args[0] as! String, params: args[1] as? [Any] ?? [], mode: SQLiteBridge.Mode(rawValue: args[2] as? String ?? "all") ?? .all)
      case "idleSeconds": return self.idle
      case "windowAlive": return true
      case "fetch": self.fetched += 1; throw ServerFetch.Refused(url: "test")
      case "overlay.attach": try self.driver.attach(windowID: (args[0] as! NSNumber).intValue, sessionID: args[1] as! String); return nil
      case "overlay.send": self.sent.append((args[1] as? [String: Any])?["type"] as? String ?? "?"); return nil
      case "indicator": self.driver.indicator(args[0] as? Bool ?? false); return nil
      default: return nil
      }
    }
    await core.whenReady()
    if onboarded {
      _ = try await core.invoke("fromPage", [["type": "complete_onboarding", "answers": [0, 0, 0, 0], "text": false, "trivia": false, "telemetry": false] as [String: Any]])
    }
  }

  static func kindle(_ id: Int = 7) -> FrontState { .unnamed(UnnamedWindow(site: "kindle", windowID: id, bounds: .zero)) }
  static func chrome(_ title: String, _ id: Int = 9) -> FrontState { .book(BookWindow(site: "play_books", title: title, windowID: id, bounds: .zero)) }

  func go(_ s: FrontState) async {
    front = s
    await driver.frontChanged(s)
  }
  /// 2 秒たって、見回りが来た
  func poll(_ n: Int = 1) async {
    for _ in 0..<n {
      time += 2
      await driver.poll()
    }
  }
  func rows(_ table: String) throws -> [[String: Any]] {
    (try db.execute("SELECT v FROM \"\(table)\" ORDER BY rowid", params: [], mode: .all) as! [[String: Any]]).map {
      try! JSONSerialization.jsonObject(with: Data(($0["v"] as! String).utf8)) as! [String: Any]
    }
  }
  func current() async throws -> [String: Any]? { try await core.invoke("getCurrent") as? [String: Any] }
  func books() throws -> [String: Int] {
    Dictionary(uniqueKeysWithValues: try rows("pages").map { ($0["title"] as! String, ($0["total_read_ms"] as! NSNumber).intValue) })
  }
}

@MainActor
@Suite("計測の境: 撮るのは始めてから終えるまで・本が替わったら前の本に付けない", .serialized)
struct SessionDriverTests {
  @Test("計測の前: Kindle が前にあっても、何度見回っても1枚も撮らず、たずねない")
  func beforeStart() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    await r.poll(5)
    await r.driver.tick()
    await r.go(.none)
    await r.go(Rig.kindle())
    #expect(r.screen.shots.isEmpty)
    #expect(r.prompts.isEmpty)
    #expect(try await r.current() == nil)
  }

  @Test("最初の設定の前の「読む」は、撮りも測りもしない")
  func onboardingFirst() async throws {
    let r = try await Rig(onboarded: false)
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .needsOnboarding)
    #expect(r.screen.shots.isEmpty)
    #expect(try await r.current() == nil)
  }

  @Test("ふつうの流れ: 「読む」で書名を読んで始まり、離れて戻り、終えたら1枚も撮らない。読んだものも捨てる")
  func normal() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .started)
    #expect(r.driver.measuring)
    await r.poll()
    await r.driver.tick()
    await r.go(.none)
    let away = r.screen.shots.count
    await r.poll(3)
    await r.driver.tick()
    #expect(r.screen.shots.count == away, "離れている間に撮った")
    await r.go(Rig.kindle())
    r.screen.show("作りものの本A", page: 4)
    await r.driver.tick()
    await r.driver.end()
    let n = r.screen.shots.count
    await r.poll(5)
    await r.driver.tick()
    await r.go(.none)
    await r.go(Rig.kindle())
    #expect(r.screen.shots.count == n, "終えたあとに撮った")
    #expect(!r.driver.measuring && r.driver.live == nil && r.driver.gate.current == nil)
    let s = try #require(try r.rows("sessions").first)
    #expect((s["read_ms"] as? NSNumber)?.intValue == 40_000)
    #expect((s["escapes"] as? NSNumber)?.intValue == 1)
    #expect(try r.books() == ["作りものの本A": 40_000])
  }

  @Test("本を開いていない・書名が読めない・撮れないときは始めず、入口も閉じる", arguments: 0..<3)
  func unreadable(_ kind: Int) async throws {
    let r = try await Rig()
    switch kind {
    case 0: r.screen.showLibrary()
    case 1: r.screen.show(nil)
    default: r.screen.show("作りものの本A"); r.screen.fails = true
    }
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .unreadable)
    #expect(r.driver.gate.current == nil)
    let n = r.screen.shots.count
    await r.poll(3)
    #expect(r.screen.shots.count == n)
    #expect(try await r.current() == nil)
  }

  @Test("同じ窓で別の本に替えたら前の本を終える。続けて数えず、もう一度「読む」までは撮らない", arguments: [("作りものの本A", "まったく別の話"), ("作りものの物語 上", "作りものの物語 下")])
  func switched(_ a: String, _ b: String) async throws {
    let r = try await Rig()
    r.screen.show(a)
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .started)
    await r.driver.tick()
    r.screen.show(b) // 窓の番号も題も同じまま、中身だけが替わる
    await r.driver.tick() // 替わった直後の鼓動は数えない
    await r.poll()
    #expect(try await r.current() == nil)
    #expect(r.sent.contains("rs_stop"))
    let n = r.screen.shots.count
    await r.poll(4)
    await r.driver.tick()
    #expect(r.screen.shots.count == n)
    #expect(try r.books() == [a: 20_000])
    #expect(await r.driver.read() == .started)
    await r.driver.tick()
    await r.driver.end()
    #expect(try r.books() == [a: 20_000, b: 20_000])
  }

  @Test("一覧に戻る: すぐに数えるのをやめ、続けば離脱。同じ本に戻れば続き")
  func library() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    _ = await r.driver.read()
    r.screen.showLibrary()
    await r.driver.tick()
    #expect(try await r.current()?["state"] as? String == "active")
    await r.poll(2)
    #expect(try await r.current()?["state"] as? String == "escaped")
    #expect(r.driver.hasLeft, "重ねた絵を隠す合図")
    r.screen.show("作りものの本A")
    await r.poll()
    #expect(!r.driver.hasLeft)
    #expect(try await r.current()?["state"] as? String == "active")
    await r.driver.tick()
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 20_000)
  }

  @Test("本の中でページの一覧を開いても、離脱にしない。見ている間は数えず、本に戻れば続き。一覧から本棚へ戻れば離脱")
  func overview() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    r.screen.showOverview("作りものの本A")
    await r.poll(10)
    await r.driver.tick()
    #expect(!r.driver.hasLeft)
    #expect(r.driver.isAside, "重ねた絵を隠す合図")
    #expect(try await r.current()?["state"] as? String == "active")
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 0)
    r.screen.show("作りものの本A", page: 14)
    await r.poll()
    #expect(!r.driver.isAside)
    await r.driver.tick()
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 20_000)
    #expect((try await r.current()?["escapes"] as? NSNumber)?.intValue == 0)
    r.screen.showOverview("作りものの本A")
    await r.poll(2)
    r.screen.showLibrary()
    await r.poll(3)
    #expect((try await r.current()?["escapes"] as? NSNumber)?.intValue == 1)
  }

  @Test("本の中の検索を開いても、離脱にしない。本棚に戻ったあとの検索は、離脱のまま")
  func search() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    r.screen.showOverview("作りものの本A")
    await r.poll(2)
    r.screen.showSearch()
    await r.poll(5)
    await r.driver.tick()
    #expect(r.driver.isAside && !r.driver.hasLeft)
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 0)
    r.screen.showLibrary()
    await r.poll(2) // 1回読んだだけでは、画面が替わる途中と見分けない
    r.screen.showSearch()
    await r.poll(3)
    #expect(!r.driver.isAside && r.driver.hasLeft)
    #expect((try await r.current()?["escapes"] as? NSNumber)?.intValue == 1)
    r.screen.show("作りものの本A")
    await r.poll()
    await r.driver.tick()
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 20_000)
  }

  @Test("一覧から検索を開く途中に何も読めない1枚が入っても、離脱にしない。何も読めないままなら離脱")
  func searchOpening() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    r.screen.showOverview("作りものの本A")
    await r.poll(2)
    r.screen.showBlank()
    await r.poll(2)
    r.screen.showSearch()
    await r.poll(5)
    #expect(r.driver.isAside && !r.driver.hasLeft)
    r.screen.show("作りものの本A")
    await r.poll()
    #expect((try await r.current()?["escapes"] as? NSNumber)?.intValue == 0)
    r.screen.showBlank()
    await r.poll(3)
    r.screen.showSearch()
    await r.poll(2)
    #expect(r.driver.hasLeft)
  }

  @Test("注釈の欄を開いたまま一覧を開いても、離脱にしない")
  func overviewWithPane() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A", pane: 204)
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    r.screen.showOverview("作りものの本A", pane: 204)
    await r.poll(5)
    #expect(r.driver.isAside && !r.driver.hasLeft)
  }

  @Test("一覧の上の書名を見落としても、行の終わりの書名で始めた本の一覧だと分かる。ほかの本なら離脱", arguments: [("作りものの本A", false), ("まったく別の話", true)])
  func overviewWithoutHead(_ tail: String, _ leaves: Bool) async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    r.screen.showOverview(nil)
    r.screen.scenes[r.screen.scenes.count - 1].bottom = [BookBands.Line("23ページ中の14ページ目・章を読み終えるまで：1分・60％・\(tail)", CGRect(x: 60, y: 199, width: 280, height: 11))]
    await r.poll(5)
    #expect(r.driver.hasLeft == leaves && r.driver.isAside == !leaves)
  }

  @Test("始めた本の一覧だと確かめられないとき(書名が無い・違う)は、今までどおり離脱。一覧から始めない", arguments: [nil, "まったく別の話"])
  func overviewOfOther(_ title: String?) async throws {
    let r = try await Rig()
    r.screen.showOverview("作りものの本A")
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .unreadable)
    r.screen.show("作りものの本A")
    try #require(await r.driver.read() == .started)
    r.screen.showOverview(title)
    await r.poll(3)
    #expect(try await r.current()?["state"] as? String == "escaped")
  }

  @Test("書名の無いページ・撮れない間は、数えずに待つ。離脱にも前の本の時間にもしない")
  func unsure() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    _ = await r.driver.read()
    r.screen.show(nil)
    await r.poll(4)
    await r.driver.tick()
    r.screen.fails = true
    await r.poll(4)
    await r.driver.tick()
    var s = try #require(try await r.current())
    #expect((s["read_ms"] as? NSNumber)?.intValue == 0 && (s["escapes"] as? NSNumber)?.intValue == 0)
    r.screen.fails = false
    r.screen.show("作りものの本A")
    await r.driver.tick()
    s = try #require(try await r.current())
    #expect((s["read_ms"] as? NSNumber)?.intValue == 20_000)
  }

  @Test("書名を1回読み損ねても(無い・1字違う)、絵が同じままでも次の見回りで読み直して戻る。その間の離脱にもしない", arguments: [nil, "作りものの図書舘"])
  func misreadOnce(_ wrong: String?) async throws {
    let r = try await Rig()
    r.screen.show("作りものの図書館")
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .started)
    r.screen.show("作りものの図書館", page: 4)
    let right = r.screen.scenes[1].top
    r.screen.scenes[1].top = wrong.map { [BookBands.Line($0, right[0].box)] } ?? []
    await r.poll()
    await r.driver.tick()
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 0)
    r.screen.scenes[1].top = right // 絵はそのまま、読み取りだけが正しくなる
    await r.poll()
    await r.driver.tick() // 違う書名が見えていたなら、この回は数えない
    await r.driver.tick()
    let s = try #require(try await r.current())
    #expect((s["read_ms"] as? NSNumber)?.intValue == (wrong == nil ? 40_000 : 20_000))
    #expect(s["state"] as? String == "active" && (s["escapes"] as? NSNumber)?.intValue == 0)
  }

  @Test("鼓動の時計は、計測を始めたときに動き出し、終えたら止まる(始めて数秒の計測に 20 秒を付けない)。始め直したら新しい時計")
  func clockPerSession() async throws {
    let r = try await Rig()
    r.driver.tickInterval = 20
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    #expect(r.clocks.isEmpty, "始める前から動いている")
    for n in 0..<2 {
      #expect(await r.driver.read() == .started)
      #expect(r.clocks.count == n + 1 && r.clocks[n].interval == 20)
      #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 0)
      r.clocks[n].fire()
      for _ in 0..<500 where (try await r.current()?["read_ms"] as? NSNumber)?.intValue == 0 { try await Task.sleep(for: .milliseconds(2)) }
      #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 20_000)
      await r.driver.end()
      #expect(r.stopped == Set(0...n))
    }
    #expect(try r.books() == ["作りものの本A": 40_000])
  }

  @Test("始める途中で記録の書き込みに失敗しても、次から始められる。失敗した分は計測に残さない", arguments: 1...8)
  func startWriteFails(_ n: Int) async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    (r.writes, r.failWrite) = (0, n)
    let first = await r.driver.read()
    if r.writes < n { return } // そこまで書かない
    #expect(first != .started)
    #expect(try await r.current() == nil && r.driver.live == nil && !r.driver.measuring)
    #expect(await r.driver.read() == .started)
    await r.driver.end()
    #expect(try r.rows("sessions").count == 1)
  }

  @Test("終わりのまとめ書きの途中に来たダッシュボードの書き込みは、まとめ書きが失敗しても成功しても残る", arguments: [true, false])
  func pageWritesDuringCommit(_ fails: Bool) async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    await r.driver.tick()
    var page: Task<Void, any Error>?
    r.onCoreSQL = { [unowned r] statement in
      guard page == nil, statement.hasPrefix("INSERT INTO \"sessions\"") else { return }
      #expect(r.db.inTransaction)
      page = Task { _ = try await r.sql.page("INSERT INTO kv (k, v) VALUES ('dashboardNotice', 'true')", params: [], mode: .run) }
      if fails { r.failWrite = r.writes + 2 } // 画面の書き込みが来たあとの1本を失敗させる
    }
    await r.driver.end()
    try await #require(page).value
    r.onCoreSQL = nil
    let notice = { try r.db.execute("SELECT v FROM kv WHERE k = 'dashboardNotice'", params: [], mode: .all) as! [[String: Any]] }
    #expect(try notice().count == 1)
    #expect(try r.rows("sessions").count == (fails ? 0 : 1))
    #expect(await r.driver.read() == .started) // 失敗した分は、次に始めるときに続きから記録する
    #expect(try r.rows("sessions").count == 1)
    #expect(try notice().count == 1)
  }

  @Test("一覧から目次を閉じる途中の、何とも読めない1枚のあとに検索を開いても、本を離れたとみなさない。確かめが続けざまに走っても同じ")
  func searchAfterGlitch() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    r.screen.showOverview("作りものの本A")
    await r.poll(2)
    r.screen.showLibrary() // 閉じる途中の画面(本とも一覧とも読めない)
    await r.driver.check()
    r.time += 0.1
    await r.driver.check() // めくりの確かめと見回りが続けて走る
    r.screen.showSearch()
    await r.poll(6)
    #expect((try await r.current()?["escapes"] as? NSNumber)?.intValue == 0)
    r.screen.show("作りものの本A")
    await r.poll(2)
    #expect(try await r.current()?["state"] as? String == "active")
    // 本棚に戻ったら(そこで検索しても)、離れたとみなす
    r.screen.showLibrary()
    await r.poll(2)
    r.screen.showSearch()
    await r.poll(3)
    #expect((try await r.current()?["escapes"] as? NSNumber)?.intValue == 1)
  }

  @Test("離脱・戻りの記録の書き込みが1回失敗しても、次の見回りで伝え直し、鼓動も続く", arguments: [1, 2], [true, false])
  func tellWriteFails(_ n: Int, leaving: Bool) async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    if leaving { (r.writes, r.failWrite) = (0, n) }
    await r.go(.none)
    await r.poll()
    #expect(try await r.current()?["state"] as? String == "escaped")
    #expect((try await r.current()?["escapes"] as? NSNumber)?.intValue == 1)
    if !leaving { (r.writes, r.failWrite) = (0, n) }
    await r.go(Rig.kindle())
    await r.poll()
    #expect(try await r.current()?["state"] as? String == "active")
    await r.driver.tick()
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 20_000)
  }

  @Test("鼓動の書き込みが1回失敗しても、次の鼓動から数える。終えるときに失敗しても、次から始められ、読んだ時間は残る")
  func tickAndEndWriteFail() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    try #require(await r.driver.read() == .started)
    (r.writes, r.failWrite) = (0, 1)
    await r.driver.tick()
    await r.driver.tick()
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 20_000)
    (r.writes, r.failWrite) = (0, 1)
    await r.driver.end()
    #expect(await r.driver.read() == .started)
    await r.driver.end()
    #expect(try r.rows("sessions").count == 2)
    #expect(try r.books() == ["作りものの本A": 20_000])
  }

  @Test("本を確かめられない間にほかのアプリへ移ったら離脱に数える。戻っても、確かめられるまでは離れたまま")
  func leaveWhileUnsure() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .started)
    r.screen.show(nil)
    await r.poll(2)
    #expect(try await r.current()?["state"] as? String == "active")
    await r.go(.none)
    #expect(try await r.current()?["state"] as? String == "escaped")
    await r.go(Rig.kindle())
    await r.poll()
    #expect(try await r.current()?["state"] as? String == "escaped")
    r.screen.show("作りものの本A", page: 4)
    await r.poll()
    let s = try #require(try await r.current())
    #expect(s["state"] as? String == "active" && (s["escapes"] as? NSNumber)?.intValue == 1)
    #expect(try r.rows("events").filter { ["tab_escape", "tab_return"].contains($0["type"] as? String) }.count == 2)
  }

  @Test("「読む」で書名を読んでいる間に終えたら、セッションを作らない")
  func endWhileIdentifying() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    r.screen.duringRead = { r.screen.duringRead = nil; await r.driver.end() }
    #expect(await r.driver.read() != .started)
    #expect(try await r.current() == nil)
    #expect(r.driver.live == nil)
    #expect(try r.rows("sessions").isEmpty)
  }

  @Test("確かめている間に終えた・ほかのアプリへ行ったら、その結果を使わない")
  func lateVerdict() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    _ = await r.driver.read()
    r.screen.show("作りものの本A", page: 5)
    r.screen.duringRead = { r.screen.duringRead = nil; await r.go(.none) }
    await r.driver.tick()
    #expect(try await r.current()?["state"] as? String == "escaped")
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 0)
    await r.go(Rig.kindle())
    r.screen.show("作りものの本A", page: 6)
    r.screen.duringShot = { r.screen.duringShot = nil; await r.driver.end() }
    let n = r.screen.shots.count
    await r.driver.tick()
    #expect(r.screen.shots.count == n, "撮る準備の間に終わったのに撮った")
    #expect((try r.rows("sessions").first?["read_ms"] as? NSNumber)?.intValue == 0)
  }

  @Test("似た書名の別の本に替えたら: 前の本に時間を付けず、記録を止めて待つ。元の本に戻れば続き", arguments: [
    ("作りものの英文法 基礎編", "作りものの英文法 応用編"), ("The Synthetic Saga Volume One", "The Synthetic Saga Volume Two"), ("作りものの本A", "作りものの本B"),
  ])
  func lookalike(_ a: String, _ b: String) async throws {
    let r = try await Rig()
    r.screen.show(a)
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .started)
    await r.driver.tick()
    r.screen.show(b)
    await r.driver.tick()
    await r.poll(3)
    await r.driver.tick()
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 20_000)
    r.screen.show(a)
    await r.poll()
    await r.driver.tick() // この 20 秒には、b を見ていた時間が混じっている
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 20_000)
    await r.driver.tick()
    await r.driver.end()
    #expect(try r.books() == [a: 40_000])
    #expect((try r.rows("sessions").first?["escapes"] as? NSNumber)?.intValue == 0)
  }

  @Test("「終える」のすぐあとの「読む」: どの間合いでも始まり、前の計測は1回だけ閉じる", arguments: 0..<24)
  func restart(_ i: Int) async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(i % 2 == 0 ? Rig.kindle() : Rig.chrome("作りものの本A"))
    #expect(await r.driver.read() == .started)
    let old = r.driver.sessionID
    let ending = Task { await r.driver.end() }
    for _ in 0..<(i / 2) { await Task.yield() }
    while r.driver.live != nil { await Task.yield() }
    #expect(await r.driver.read() == .started)
    await ending.value
    let s = try #require(try await r.current())
    #expect(r.driver.measuring && r.driver.live?.sessionID == s["session_id"] as? String && r.driver.sessionID != old)
    #expect(try r.rows("sessions").map { $0["session_id"] as? String } == [old])
    await r.driver.tick()
    await r.driver.end()
    #expect(try r.rows("sessions").map { ($0["read_ms"] as? NSNumber)?.intValue } == [0, 20_000])
    #expect(r.driver.gate.current == nil && !r.driver.measuring)
  }

  @Test("始めている途中の「終える」は、前の計測の片付けと取り違えずに、いつでも止まる", arguments: 0..<12)
  func endWhileStarting(_ i: Int) async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    let starting = Task { await r.driver.read() }
    while r.driver.live == nil { await Task.yield() }
    for _ in 0..<i { await Task.yield() }
    await r.driver.end()
    _ = await starting.value
    await r.driver.end()
    #expect(try await r.current() == nil)
    #expect(r.driver.gate.current == nil && r.driver.live == nil && !r.driver.measuring)
    let n = r.screen.shots.count
    await r.poll(3)
    #expect(r.screen.shots.count == n)
  }

  @Test("始まったばかりの計測を画面(ダッシュボード)から終えても、入口は閉じる")
  func endFromPageWhileStarting() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    await r.go(Rig.kindle())
    let starting = Task { await r.driver.read() }
    while r.driver.sessionID == nil { await Task.yield() } // 核がつなぎ、「読む」の返事はまだ
    _ = try await r.core.invoke("fromPage", [["type": "end_session"]])
    _ = await starting.value
    #expect(try await r.current() == nil)
    #expect(r.driver.gate.current == nil && r.driver.live == nil && !r.driver.measuring)
  }

  @Test("画面収録の許可が無い: 始めずに理由を返し、入口を閉じる。計測の途中で外れたら、数えずに待つ")
  func noPermission() async throws {
    let r = try await Rig()
    r.screen.show("作りものの本A")
    r.screen.failure = .noPermission
    r.screen.fails = true
    await r.go(Rig.kindle())
    #expect(await r.driver.read() == .noPermission)
    #expect(r.driver.gate.current == nil && r.driver.live == nil)
    #expect(try await r.current() == nil)
    #expect(try r.rows("sessions").isEmpty && r.screen.shots.isEmpty)
    r.screen.fails = false
    #expect(await r.driver.read() == .started)
    r.screen.fails = true
    await r.driver.tick()
    await r.poll(4)
    #expect((try await r.current()?["read_ms"] as? NSNumber)?.intValue == 0)
    #expect(try await r.current()?["state"] as? String == "active")
  }

  @Test("窓の題で分かる本(Chrome): 撮らない・たずねる・タブで本が替われば前の本を終えてたずね直す")
  func titled() async throws {
    let r = try await Rig()
    await r.go(Rig.chrome("本A"))
    #expect(r.prompts == ["本A"])
    guard case .book(let a) = r.front else { return }
    #expect(await r.driver.answeredYes(a) == .started)
    await r.driver.tick()
    r.front = Rig.chrome("本B") // 見回りの知らせより先に鼓動が来ても、前の本に数えない
    await r.driver.tick()
    #expect(try await r.current() == nil)
    await r.go(Rig.chrome("本B"))
    #expect(r.prompts.last == "本B")
    #expect(try r.books() == ["本A": 20_000])
    #expect(r.screen.shots.isEmpty)
  }

  @Test("たずねたあと本を離れた・本が替わったなら「はい」でも始めない")
  func lateYes() async throws {
    let r = try await Rig()
    await r.go(Rig.chrome("本A"))
    guard case .book(let a) = r.front else { return }
    r.front = .none
    #expect(await r.driver.answeredYes(a) == .noBook)
    r.front = Rig.chrome("本B")
    #expect(await r.driver.answeredYes(a) == .noBook)
    #expect(try await r.current() == nil && r.driver.gate.current == nil)
  }

  @Test("撮る入口: 閉じたあと・撮っている間に閉じた・同じ窓で開き直した前の印は、どれも絵を渡さない")
  func gate() async throws {
    let screen = FakeScreen()
    screen.show("作りものの本A")
    let gate = CaptureGate(source: screen)
    let old = gate.open(windowID: 7)
    gate.close()
    await #expect(throws: CaptureGate.Refused.closed) { _ = try await gate.shoot(old, .top(10)) }
    let new = gate.open(windowID: 7)
    await #expect(throws: CaptureGate.Refused.closed) { _ = try await gate.shoot(old, .top(10)) }
    #expect(screen.shots.isEmpty)
    _ = try await gate.shoot(new, .top(10))
    screen.duringShot = { gate.close() }
    await #expect(throws: CaptureGate.Refused.closed) { _ = try await gate.shoot(new, .top(10)) }
    #expect(screen.shots.count == 1)
    // 撮り終えたところで閉じた: 絵は捨てる
    screen.duringShot = nil
    let last = gate.open(windowID: 7)
    screen.afterShot = { gate.close() }
    await #expect(throws: CaptureGate.Refused.closed) { _ = try await gate.shoot(last, .top(10)) }
    #expect(screen.shots.count == 2)
  }

  @Test("前の窓の見分け: Kindle は書名の分からない窓、ほかのアプリは none")
  func states() {
    let f = { (b: String, t: String) in
      FrontWindowWatcher.state(of: ReadingApps.app(bundleID: b).map { .init(app: $0, bundleID: b, title: t, id: 3, bounds: .zero) })
    }
    #expect(f("com.amazon.Lassen", "Kindle") == Rig.kindle(3))
    #expect(f("com.google.Chrome", "こころ - Google Play ブックス").windowID == 3)
    #expect(f("com.google.Chrome", "新しいタブ") == .none)
    #expect(f("com.apple.mail", "受信") == .none)
  }
}
