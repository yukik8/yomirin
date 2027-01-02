import Foundation
import Testing
@testable import YomirinKit

// めくり・本文の枠・列の見つけ方は、Android(android/shell の PageFrames・PageTracker・PageColumns)に同じ式を移してある(#79)。
// 両方が同じ絵に同じ答えを返すことを、1つの表(tests/fixtures/pages/)で照らす。絵は作りもので、本物の本の絵も字も入っていない。
//
// Mac の式や値をわざと変えたら、ここが落ちる。答えを作り直し(下の1行)、差分を見て、Android も同じに直す:
//   YOMIRIN_GOLDEN=write swift test --filter PageGolden
// draw を変えるときは、PageGoldenTest.kt の draw も同じに変える(絵が同じかは、答えの hash で見る)。
@Suite("Android と同じ答え(tests/fixtures/pages)")
struct PageGoldenTests {
  struct Cases: Decodable, Sendable {
    struct Image: Decodable, Sendable {
      var w: Int, h: Int, scale: Double, bg: Int, ops: [[Value]]
    }
    struct Run: Decodable, Sendable { var insets: [Double], steps: [Value] }
    var insets: [[Double]]
    var images: [String: Image]
    var pairs: [[String]]
    var covers: [[String]]
    var runs: [Run]
    var bands: [[[Int]]]
  }

  enum Value: Decodable, Sendable {
    case int(Int), text(String), list([Value]), none
    init(from d: Decoder) throws {
      let c = try d.singleValueContainer()
      if c.decodeNil() { self = .none } else if let i = try? c.decode(Int.self) { self = .int(i) } else if let s = try? c.decode(String.self) { self = .text(s) } else { self = .list(try c.decode([Value].self)) }
    }
    var int: Int { if case .int(let i) = self { i } else { 0 } }
    var text: String? { if case .text(let s) = self { s } else { nil } }
  }

  struct Answers: Codable, Equatable {
    var images: [String: [String]]
    var pairs: [String]
    var covers: [String]
    var runs: [[String]]
    var bands: [String]
  }

  static let dir = URL(filePath: #filePath).appending(path: "../../../../../tests/fixtures/pages").standardized

  /// でたらめな数(どちらの言葉でも同じ並びになるよう、自分で作る)
  struct Dice {
    var s: UInt32
    mutating func roll(_ n: Int) -> Int {
      s = s &* 1_664_525 &+ 1_013_904_223
      return Int(s >> 16) % n
    }
  }

  static func draw(_ c: Cases.Image) -> GrayFrame {
    var px = [UInt8](repeating: UInt8(c.bg), count: c.w * c.h)
    func fill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ v: Int) {
      for yy in max(0, y)..<max(0, y, min(c.h, y + h)) { for xx in max(0, x)..<max(0, x, min(c.w, x + w)) { px[yy * c.w + xx] = UInt8(v) } }
    }
    /// 字の形をした線の集まり(1割は空き、1割は句読点の大きさ)
    func glyph(_ x: Int, _ y: Int, _ size: Int, _ ink: Int, _ vertical: Bool, _ d: inout Dice) {
      let kind = d.roll(10), box = size - max(1, size / 10), thick = max(1, size / 9)
      if kind == 0 { return }
      if kind == 1 { return fill(vertical ? x + box * 2 / 3 : x, vertical ? y : y + box * 2 / 3, max(1, box / 4), max(1, box / 4), ink) }
      for i in 0..<(3 + d.roll(4)) {
        let at = d.roll(max(1, box - thick + 1)), from = d.roll(max(1, box / 3)), shade = ink + d.roll(30)
        if (i + kind) % 2 == 0 { fill(x + from, y + at, box - from, thick, shade) } else { fill(x + at, y + from, thick, box - from, shade) }
      }
    }
    for op in c.ops {
      let a = op.dropFirst().map(\.int)
      switch op[0].text ?? "" {
      case "rect": fill(a[0], a[1], a[2], a[3], a[4])
      case "grid": // [x, y, 幅, 高さ, 横の間隔, 縦の間隔, 列, 行, 明るさ]
        for j in 0..<a[7] { for i in 0..<a[6] { fill(a[0] + i * a[4], a[1] + j * a[5], a[2], a[3], a[8]) } }
      case "v", "h": // [向き, x, y, 字の大きさ, 間隔, 本数, 字数, 最後の1本の字数, 種, 明るさ, ふりがなの割合(%)]
        let vertical = op[0].text == "v"
        var d = Dice(s: UInt32(a[7]))
        for i in 0..<a[4] {
          for j in 0..<(i == a[4] - 1 ? a[6] : a[5]) {
            let x = vertical ? a[0] - i * a[3] : a[0] + j * a[2], y = vertical ? a[1] + j * a[2] : a[1] + i * a[3]
            glyph(x, y, a[2], a[8], vertical, &d)
            if a[9] > 0, d.roll(100) < a[9] { for k in 0..<2 { glyph(x + a[2] + 1, y + k * a[2] / 2, a[2] / 3, a[8], vertical, &d) } }
          }
        }
      case "mark": // 地の色の所だけ塗る(字を選んだ)
        for y in a[1]..<min(c.h, a[1] + a[3]) { for x in a[0]..<min(c.w, a[0] + a[2]) where px[y * c.w + x] == UInt8(c.bg) { px[y * c.w + x] = UInt8(a[4]) } }
      case "map": for i in px.indices where px[i] == UInt8(a[0]) { px[i] = UInt8(a[1]) }
      case "noise":
        var d = Dice(s: UInt32(a[1]))
        for i in px.indices { px[i] = UInt8(min(255, max(0, Int(px[i]) + d.roll(a[0] * 2 + 1) - a[0]))) }
      default: Issue.record("知らない描き方")
      }
    }
    return GrayFrame(width: c.w, height: c.h, pixels: px, scale: c.scale)
  }

  static func hash(_ f: GrayFrame) -> String {
    var h: UInt32 = 2_166_136_261
    for p in f.pixels { h = (h ^ UInt32(p)) &* 16_777_619 }
    return String(h)
  }

  /// 小数は 1/1000 までの整数にして比べる
  static func n(_ v: Double) -> String { String(Int((v * 1000).rounded())) }
  static func show(_ r: TextRect?) -> String {
    guard let r else { return "-" }
    return [n(r.left), n(r.top), n(r.right), n(r.bottom), r.vertical ? "v" : "h", r.sure ? "!" : "?"].joined(separator: " ")
  }
  static func show(_ b: [Range<Int>]) -> String { b.map { "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: " ") }
  static func show(_ c: PageReader.Columns) -> String { "列 \(show(c.cols)) ふ \(show(c.ruby)) 幅 \(n(c.median)) 間 \(n(c.pitch))" }
  static func show(_ e: PageTracker.Event) -> String {
    switch e {
    case .text(let r): "枠 \(show(r))"
    case .turn: "めくり"
    case .page(let r): "ページ \(show(r))"
    case .other(let sideways): sideways ? "ほか 横" : "ほか"
    }
  }

  static func answer(_ f: GrayFrame, _ insets: [BodyInsets]) -> [String] {
    let bg = PageReader.background(f), bands = PageReader.bands(f, background: bg)
    return ["hash \(hash(f))", "地 \(bg)"] + insets.map { show(PageFrames.textRect(f, insets: $0)) } + ["山 \(show(bands))", show(PageReader.columns(bands))]
  }

  static func answer(_ a: GrayFrame, _ b: GrayFrame, _ i: BodyInsets) -> String {
    let pages = [nil, true, false].map { PageFrames.isPage(b, insets: i, vertical: $0, background: PageReader.background(a), last: a) ? "1" : "0" }.joined()
    return "\(n(PageFrames.change(a, b, insets: i) * 1000)) \(PageFrames.replaced(a, b, insets: i) ? "替" : "-") \(PageFrames.samePage(a, b, insets: i) ? "同" : "-") \(pages)\(PageFrames.touched(a, b, insets: i) ? " 触" : "")\(PageFrames.isDimmed(b, page: nil, book: PageReader.background(a), insets: i, top: false) == true ? " 暗" : "")"
  }

  /// 前のページ a の端と比べて、b が暗く覆われているか(左右の端だけ・上の帯も)と、上の帯の明るさが違うか
  static func covers(_ a: GrayFrame, _ b: GrayFrame, _ i: BodyInsets) -> String {
    let d = [false, true].map { PageFrames.isDimmed(b, page: a, book: PageReader.background(a), insets: i, top: $0).map { $0 ? "暗" : "明" } ?? "-" }
    return "左右 \(d[0]) 上も \(d[1]) 帯 \(PageFrames.topChanged(a, b, insets: i) ? "違" : "同")"
  }

  static func answer(_ r: Cases.Run, _ frames: [String: GrayFrame]) -> [String] {
    var t = PageTracker(insets: BodyInsets(top: r.insets[0], bottom: r.insets[1]))
    return r.steps.map { s in
      var got = ""
      if case .list(let l) = s {
        let at = Date(timeIntervalSinceReferenceDate: Double(l[0].int) / 1000)
        got = t.feed(l[1].text.map { frames[$0]! }, at: at).map(show).joined(separator: ", ")
      } else {
        switch s.text {
        case "lost": t.lost()
        case "hold": t.hold()
        case "forget": t.forget()
        case "confirm": got = t.confirm(t.pageFrame) ? "替" : "同"
        case "redecide": t.redecide()
        case "placeAdvanced": t.placeAdvanced()
        case "dimmed": got = t.dimmed.map { $0 ? "暗" : "明" } ?? "-"
        case "atEnd": t.atEnd = true
        case "notAtEnd": t.atEnd = false
        case let w? where w.hasPrefix("wasList "): // 「wasList 番号(same・moved) 撮った直後(still・gone)」
          got = t.wasList(t.pageFrame, samePlace: w.contains(" same"), still: w.hasSuffix(" still")) ? "一覧" : "めくり"
        case "readAgain": t.readAgain()
        case "retry": got = t.retry() ? "もう一度" : "やめる"
        default: Issue.record("知らない手")
        }
      }
      return got + (t.moving ? " ~" : "") + (t.vertical.map { $0 ? " v" : " h" } ?? "")
    }
  }

  /// 並べて動かし、順番どおりに返す(1つずつだと 100 秒ほどかかる)
  static func each<T: Sendable, R: Sendable>(_ xs: [T], _ body: @escaping @Sendable (T) -> R) async -> [R] {
    await withTaskGroup(of: (Int, R).self) { g in
      for (i, x) in xs.enumerated() { g.addTask { (i, body(x)) } }
      var out = [R?](repeating: nil, count: xs.count)
      for await (i, r) in g { out[i] = r }
      return out.map { $0! }
    }
  }

  static func solve(_ c: Cases) async -> Answers {
    let names = c.images.keys.sorted(), insets = c.insets.map { BodyInsets(top: $0[0], bottom: $0[1]) }
    let drawn = await each(names.map { c.images[$0]! }) { i in
      let f = draw(i)
      return (f, answer(f, insets))
    }
    let frames = Dictionary(uniqueKeysWithValues: zip(names, drawn.map(\.0)))
    return Answers(
      images: Dictionary(uniqueKeysWithValues: zip(names, drawn.map(\.1))),
      pairs: await each(c.pairs) { "\($0[0]) → \($0[1]): " + answer(frames[$0[0]]!, frames[$0[1]]!, insets[0]) },
      covers: await each(c.covers) { "\($0[0]) → \($0[1]): " + covers(frames[$0[0]]!, frames[$0[1]]!, insets[0]) },
      runs: await each(c.runs) { answer($0, frames) },
      bands: c.bands.map { show(PageReader.columns($0.map { $0[0]..<$0[1] })) }
    )
  }

  @Test("同じ絵・同じ順に、表のとおりの答えを返す")
  func golden() async throws {
    let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: Self.dir.appending(path: "cases.json")))
    let got = await Self.solve(cases), file = Self.dir.appending(path: "answers.json")
    if ProcessInfo.processInfo.environment["YOMIRIN_GOLDEN"] == "write" {
      let e = JSONEncoder()
      e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      try (e.encode(got) + Data("\n".utf8)).write(to: file)
    }
    let want = try JSONDecoder().decode(Answers.self, from: Data(contentsOf: file))
    for k in Set(got.images.keys).union(want.images.keys).sorted() { #expect(got.images[k] == want.images[k], "絵 \(k)") }
    #expect(got.pairs == want.pairs)
    #expect(got.covers == want.covers)
    #expect(got.bands == want.bands)
    #expect(got.runs.count == want.runs.count)
    for (i, (a, b)) in zip(got.runs, want.runs).enumerated() { #expect(a == b, "流れ \(i)") }
  }
}
