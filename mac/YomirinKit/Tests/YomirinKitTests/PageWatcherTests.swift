import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import YomirinKit

// 作りもののコマ: 白い地(250)に、黒い字の塊(30)。1px = 2pt(撮るときと同じ 0.5px/pt)。
@Suite("撮ったコマから、めくりと本文の枠を見つける")
struct PageWatcherTests {
  static let w = 200, h = 160 // 400×320pt の窓

  /// 縦書き: 字の列(幅 6px)を 4px あけて並べる。列の中の字は 1px のすき間で積む
  static func vertical(columns: Range<Int> = 0..<10, shift: Int = 0) -> GrayFrame {
    var px = [UInt8](repeating: 250, count: w * h)
    for c in columns {
      let x0 = 150 - c * 10
      for y in stride(from: 50, to: 130, by: 5) {
        for yy in y..<(y + 4) { for x in x0..<(x0 + 6) { px[yy * w + x] = UInt8(30 + shift) } }
      }
    }
    // 柱(上から 30px = 60pt)とページ表示(下から 20px)の小さな字。上下の帯なので枠に入れない
    for x in 90..<110 { px[30 * w + x] = 30; px[31 * w + x] = 30; px[(h - 20) * w + x] = 30 }
    return GrayFrame(width: w, height: h, pixels: px, scale: 0.5)
  }

  /// 横書き: 字の行(高さ 6px)を 4px あけて並べる。行の中の字は 1px のすき間
  static func horizontal() -> GrayFrame {
    var px = [UInt8](repeating: 250, count: w * h)
    for r in 0..<7 {
      let y0 = 50 + r * 10
      for x in stride(from: 40, to: 160, by: 5) {
        for yy in y0..<(y0 + 6) { for xx in x..<(x + 4) { px[yy * w + xx] = 30 } }
      }
    }
    return GrayFrame(width: w, height: h, pixels: px, scale: 0.5)
  }

  let insets = BodyInsets(top: 90, bottom: 50) // Kindle と同じ

  @Test("本文の枠は字の外枠(pt)。上下の帯の柱とページ表示は入れない。縦書きと横書きを見分ける")
  func textRect() throws {
    let r = try #require(PageFrames.textRect(Self.vertical(), insets: insets))
    #expect(r.left == 120 && r.right == 312) // 列 9(x=60px)〜列 0(x=150+6px)
    #expect(r.top == 100 && r.bottom == 258)
    #expect(r.vertical)
    let hr = try #require(PageFrames.textRect(Self.horizontal(), insets: insets))
    #expect(!hr.vertical)
    // 字が無いコマ
    let blank = GrayFrame(width: Self.w, height: Self.h, pixels: [UInt8](repeating: 250, count: Self.w * Self.h), scale: 0.5)
    #expect(PageFrames.textRect(blank, insets: insets) == nil)
  }

  @Test("暗い地に明るい字(ダーク表示)でも、枠を測れる")
  func dark() throws {
    let f = Self.vertical()
    let inverted = GrayFrame(width: f.width, height: f.height, pixels: f.pixels.map { 255 - $0 }, scale: 0.5)
    #expect(PageFrames.textRect(inverted, insets: insets) == PageFrames.textRect(f, insets: insets))
  }

  @Test("変わり方: 同じコマは 0、本文が替われば大きい。上下の帯だけの変化(ページ表示)は数えない")
  func change() {
    let a = Self.vertical(columns: 0..<10)
    #expect(PageFrames.change(a, a, insets: insets) == 0)
    let b = Self.vertical(columns: 3..<8)
    #expect(PageFrames.change(a, b, insets: insets) > TurnDetector.moved)
    var footer = a.pixels
    for x in 0..<Self.w { footer[(Self.h - 10) * Self.w + x] = 0 }
    let c = GrayFrame(width: a.width, height: a.height, pixels: footer, scale: 0.5)
    #expect(PageFrames.change(a, c, insets: insets) == 0)
    // 少しの明るさの揺れ(描き直しの誤差)は数えない
    #expect(PageFrames.change(a, Self.vertical(shift: 10), insets: insets) == 0)
  }

  @Test("めくり: 動いて → 落ち着いたら1回。動いている間・続けてすぐは数えない")
  func turns() {
    var d = TurnDetector()
    let t0 = Date(timeIntervalSince1970: 1_000)
    // (変わり方, 時刻, めくりか)
    let steps: [(Double, TimeInterval, Bool)] = [
      (0, 0, false), // 止まっている
      (0.2, 0.4, false), // めくりの動き
      (0.1, 0.8, false), // まだ動いている
      (0.001, 1.2, true), // 落ち着いた → めくり
      (0.001, 1.6, false), // 1回だけ
      (0.2, 2.0, false),
      (0, 2.1, false), // 前のめくりから 1 秒たっていない
      (0.2, 3.0, false),
      (0, 3.4, true),
      (0.01, 5.0, false), // 小さな変化(選んだ字の色・小さな印)はめくりにしない
      (0, 5.4, false),
    ]
    for (i, (change, t, expected)) in steps.enumerated() {
      let got = d.feed(change, at: t0 + t)
      #expect(got == expected, "\(i) 番目")
    }
  }

  @Test("同じページか: 前から外れて戻っても、同じページなら読み直さない。めくった先・窓の大きさが違えば別")
  func samePage() {
    let a = Self.vertical()
    #expect(PageFrames.samePage(a, Self.vertical(), insets: insets))
    #expect(!PageFrames.samePage(a, Self.vertical(columns: 0..<6), insets: insets))
    #expect(!PageFrames.samePage(nil, a, insets: insets))
    #expect(!PageFrames.samePage(GrayFrame(width: 10, height: 10, pixels: [UInt8](repeating: 250, count: 100), scale: 0.5), a, insets: insets))
  }

  @Test("新しいページか: 縦書きの本で横書きの画面(一覧・読み終えた画面)はページにしない。同じページに戻ったのも")
  func isPage() {
    let page = Self.vertical()
    #expect(PageFrames.isPage(page, insets: insets, vertical: nil, last: nil))
    #expect(PageFrames.isPage(Self.vertical(columns: 0..<6), insets: insets, vertical: true, last: page))
    #expect(!PageFrames.isPage(Self.horizontal(), insets: insets, vertical: true, last: page))
    #expect(!PageFrames.isPage(Self.vertical(), insets: insets, vertical: true, last: page))
    // 横書きの本なら横書きの画面はページ
    #expect(PageFrames.isPage(Self.horizontal(), insets: insets, vertical: false, last: page))
    // 本を暗く覆う画面(地が 250 → 128)は、後ろの字が縦書きのままでもページにしない
    let dim = GrayFrame(width: page.width, height: page.height, pixels: Self.vertical(columns: 0..<6).pixels.map { $0 == 250 ? 128 : $0 }, scale: 0.5)
    #expect(!PageFrames.isPage(dim, insets: insets, vertical: true, background: 250, last: page))
    #expect(PageFrames.isPage(Self.vertical(columns: 0..<6), insets: insets, vertical: true, background: 250, last: page))
  }
  @Test("本文の枠: 窓の幅いっぱいの帯(Kindle のツールバーの下の帯)は字に入れない")
  func bar() throws {
    var px = Self.vertical().pixels
    for y in (Self.h - 28)..<(Self.h - 25) { for x in 0..<Self.w { px[y * Self.w + x] = 40 } } // 下の帯より 6pt 上まで出た暗い帯
    let withBar = GrayFrame(width: Self.w, height: Self.h, pixels: px, scale: 0.5)
    #expect(PageFrames.textRect(withBar, insets: insets) == PageFrames.textRect(Self.vertical(), insets: insets))
  }

  /// コマを順に入れて、出来事を返す((コマ, 秒) → 出来事)
  func run(_ steps: [(GrayFrame?, TimeInterval)], into t: inout PageTracker) -> [[PageTracker.Event]] {
    let t0 = Date(timeIntervalSince1970: 1_000)
    return steps.map { t.feed($0.0, at: t0 + $0.1) }
  }

  func kinds(_ e: [PageTracker.Event]) -> [String] {
    e.map {
      switch $0 {
      case .text: "text"
      case .turn: "turn"
      case .page: "page"
      case .other: "other"
      }
    }
  }

  @Test("始め: 2枚続けて同じコマになってから枠とページを知らせる(めくりではない)。動いている途中は読まない")
  func trackerStart() {
    var t = PageTracker(insets: insets)
    let a = Self.vertical(), b = Self.vertical(columns: 2..<9)
    let got = run([(a, 0), (b, 0.4), (b, 0.8), (b, 1.2)], into: &t).map(kinds)
    #expect(got == [[], [], ["text", "page"], []])
  }

  @Test("比べ直して 2 秒の間に落ち着いた大きな変化は、描き直しとして読み直す(めくりに数えない)。そのあとはめくり")
  func trackerGrace() {
    var t = PageTracker(insets: insets)
    let a = Self.vertical(), b = Self.vertical(columns: 3..<8), c = Self.vertical(columns: 0..<6)
    let got = run([
      (a, 0), (a, 0.4), // 始め
      (b, 1.0), (b, 1.4), // 1.4 秒: 描き直し
      (c, 3.0), (c, 3.4), // 3.4 秒: めくり
    ], into: &t).map(kinds)
    #expect(got == [[], ["text", "page"], [], ["text", "page"], [], ["text", "turn", "page"]])
  }

  @Test("前から外れて同じページに戻ったら、読み直さない。戻ってすぐの描き直しもめくりにしない")
  func trackerReturn() {
    var t = PageTracker(insets: insets)
    let a = Self.vertical(), b = Self.vertical(columns: 3..<8), c = Self.vertical(columns: 0..<4)
    var got = run([(a, 0), (a, 0.4)], into: &t).map(kinds)
    #expect(got == [[], ["text", "page"]])
    t.lost()
    got = run([(a, 10), (a, 10.4), (b, 11.0), (b, 11.4), (c, 14.0), (c, 14.4)], into: &t).map(kinds)
    #expect(got == [[], [], [], ["text", "page"], [], ["text", "turn", "page"]])
  }

  /// 1111×875pt の窓を 0.5px/pt で撮った大きさの、縦書き n 列のページ。seed で字を替える
  static func large(_ n: Int, seed: Int = 0) -> GrayFrame {
    let w = 555, h = 437
    var px = [UInt8](repeating: 250, count: w * h)
    for c in 0..<n {
      let x0 = 510 - c * 17
      for (i, y) in stride(from: 52, to: 400, by: 11).enumerated() {
        for yy in y..<(y + 9) { for x in x0..<(x0 + 9) where (x * 7 + yy * 5 + i * 3 + c + seed * 11) % 3 == 0 { px[yy * w + x] = 30 } }
      }
    }
    return GrayFrame(width: w, height: h, pixels: px, scale: 0.5)
  }

  @Test("字の少ないページ: 本文の範囲の 3% も変わらないめくり・字が消える・現れるめくりも1回", arguments: [(28, 28), (28, 2), (28, 1), (3, 3), (2, 2), (1, 1), (2, 1), (4, 0), (2, 0), (0, 2)])
  func fewLetters(_ from: Int, _ to: Int) {
    var t = PageTracker(insets: insets)
    let a = Self.large(from), b = Self.large(to, seed: 1)
    let got = run([(a, 0), (a, 0.4), (a, 5), (b, 5.4), (b, 5.8), (b, 6.2), (b, 9)], into: &t).map(kinds)
    #expect(got[2] == [] && got[3] == [])
    let at = to == 0 ? 6 : 4 // 白い画面は、次のページが出るまでの間かもしれないので、少し待ってから数える
    for i in 4...6 { #expect(got[i].filter { $0 == "turn" } == (i == at ? ["turn"] : []), "\(from) 列 → \(to) 列") }
  }

  @Test("0.8 秒おきに続けてめくっても、2回とも数え、最後のページを読ませる")
  func fastTurns() {
    var t = PageTracker(insets: insets)
    let p = (0..<4).map { Self.large($0 == 2 ? 2 : 28, seed: $0) }
    let got = run([(p[0], 0), (p[0], 0.4), (p[1], 5), (p[1], 5.4), (p[2], 5.8), (p[2], 6.2), (p[3], 6.6), (p[3], 7), (p[3], 7.4)], into: &t).map(kinds)
    #expect(got.map { $0.filter { $0 != "text" } } == [[], ["page"], [], ["turn", "page"], [], ["turn", "page"], [], ["turn", "page"], []])
  }

  @Test("めくりの間に白い画面が挟まっても1回。白いままなら、白いページへのめくりとして数える", arguments: [1, 2, 3, 5, 8])
  func whiteBetween(_ n: Int) {
    var t = PageTracker(insets: insets)
    let a = Self.large(28), b = Self.large(28, seed: 1), white = Self.large(0)
    let frames = [a, a] + Array(repeating: white, count: n) + [b, b, b]
    let got = run(frames.enumerated().map { ($1, $0 < 1 ? 0 : 5 + Double($0) * 0.4) }, into: &t).flatMap { kinds($0) }
    #expect(got.filter { $0 == "turn" }.count == (n <= 3 ? 1 : 2), "\(got)")
  }

  @Test("めくりの動きが 0.15〜0.3 秒あっても、0.8 秒おきの続けためくりを落とさない(撮り始める時刻をずらして)", arguments: [0.05, 0.15, 0.25, 0.3])
  func fastTurnsWithMotion(_ motion: Double) {
    let pages = (0..<7).map { Self.large(28, seed: $0) }
    for phase in stride(from: 0.0, to: 0.4, by: 0.05) {
      var t = PageTracker(insets: insets), turns = 0
      let t0 = Date(timeIntervalSince1970: 1_000)
      var at = phase
      while at < 12 {
        // 5 秒から 0.8 秒おきにめくる。動きの間は、前後のページが混ざって横へずれていく
        let n = at < 5 ? 0 : min(6, Int((at - 5) / 0.8) + 1), into = at - 5 - Double(n - 1) * 0.8
        var f = pages[n]
        if n > 0, into < motion {
          let cut = Int(Double(f.width) * into / motion)
          var px = pages[n - 1].pixels
          for y in 0..<f.height { for x in 0..<cut { px[y * f.width + x] = pages[n].pixels[y * f.width + x] } }
          f = GrayFrame(width: f.width, height: f.height, pixels: px, scale: 0.5)
        }
        turns += t.feed(f, at: t0 + at).filter { $0 == .turn }.count
        at += PageWatcher.wait(turning: t.turning)
      }
      #expect(turns == 6, "ずれ \(phase)")
    }
  }

  @Test("ゆっくり溶けるように替わるめくりも、途中で落ち着いたとみなさず1回", arguments: [0.3, 0.6, 1.0, 1.5])
  func fade(_ motion: Double) {
    let pages = (0..<4).map { Self.large(28, seed: $0) }
    for phase in stride(from: 0.0, to: 0.4, by: 0.05) {
      var t = PageTracker(insets: insets), turns = 0
      let t0 = Date(timeIntervalSince1970: 1_000)
      var at = phase
      while at < 18 {
        let n = at < 5 ? 0 : min(3, Int((at - 5) / 3) + 1), into = at - 5 - Double(n - 1) * 3
        var f = pages[n]
        if n > 0, into < motion {
          let k = into / motion
          f = GrayFrame(width: f.width, height: f.height, pixels: zip(pages[n - 1].pixels, f.pixels).map { UInt8(Double($0) * (1 - k) + Double($1) * k) }, scale: 0.5)
        }
        turns += t.feed(f, at: t0 + at).filter { $0 == .turn }.count
        at += PageWatcher.wait(turning: t.turning)
      }
      #expect(turns == 3, "ずれ \(phase)")
    }
  }

  @Test("めくりでないもの: 字に色が付いた(選んだ)・めくった直後に字が描き足された、は数えない。描き足された分は読み直す")
  func notTurns() {
    let a = Self.large(28), b = Self.large(3, seed: 1)
    var marked = a.pixels
    for y in 52..<400 { for x in 490..<520 where marked[y * a.width + x] == 250 { marked[y * a.width + x] = 190 } }
    let m = GrayFrame(width: a.width, height: a.height, pixels: marked, scale: 0.5)
    #expect(!PageFrames.replaced(a, m, insets: insets))
    var more = b.pixels
    let full = Self.large(28, seed: 1)
    for i in more.indices where full.pixels[i] == 30 { more[i] = 30 }
    let drawn = GrayFrame(width: b.width, height: b.height, pixels: more, scale: 0.5)
    var t = PageTracker(insets: insets)
    let got = run([(a, 0), (a, 0.4), (b, 5), (b, 5.4), (drawn, 5.8), (drawn, 6.2)], into: &t).map(kinds)
    #expect(got[3].contains("turn"))
    #expect(!got[5].contains("turn") && got[5].contains("page"))
  }

  /// 字を選んだ・色を付けた: n 列ぶんの地の色を替える(字はそのまま)
  static func marked(_ f: GrayFrame, columns n: Int, color: UInt8 = 190) -> GrayFrame {
    var px = f.pixels
    for y in 52..<400 { for x in max(0, 520 - n * 17)..<520 where px[y * f.width + x] == 250 { px[y * f.width + x] = color } }
    return GrayFrame(width: f.width, height: f.height, pixels: px, scale: 0.5)
  }

  @Test("字を広く選んでも・色を付けても・消しても、めくりに数えない。そのあとのめくりは数える", arguments: [2, 3, 5, 14, 28], [190, 120] as [UInt8])
  func wideMark(_ n: Int, _ color: UInt8) {
    var t = PageTracker(insets: insets)
    let a = Self.large(28), m = Self.marked(a, columns: n, color: color), b = Self.large(28, seed: 1)
    let got = run([(a, 0), (a, 0.4), (m, 5), (m, 5.4), (a, 9), (a, 9.4), (m, 13), (m, 13.4), (b, 17), (b, 17.4)], into: &t).map(kinds)
    #expect(got.prefix(8).joined().filter { $0 == "turn" } == [])
    if n < 28 { #expect(!got.joined().contains("other")) } // 窓じゅうを選ぶと、地の色が替わった画面と見分けられない
    #expect(got[9].filter { $0 == "turn" } == ["turn"])
  }

  @Test("1列だけのページ: 縦書きの本ではめくりに数え、縦書きのまま渡す。始めが1列でも、本の書き方をそこで決めてしまわない")
  func oneColumn() {
    for first in [28, 1] {
      var t = PageTracker(insets: insets)
      let a = Self.large(first), b = Self.large(first == 1 ? 28 : 1, seed: 1), c = Self.large(28, seed: 2)
      let got = run([(a, 0), (a, 0.4), (b, 5), (b, 5.4), (c, 9), (c, 9.4)], into: &t)
      #expect(got.map(kinds).map { $0.filter { $0 != "text" } } == [[], ["page"], [], ["turn", "page"], [], ["turn", "page"]])
      #expect(t.rect?.vertical == true)
    }
  }

  @Test("渡したページを使えなかったら、同じページをもう一度渡す(めくりには数えない)")
  func trackerForget() {
    var t = PageTracker(insets: insets)
    let a = Self.vertical()
    _ = run([(a, 0), (a, 0.4)], into: &t)
    t.forget()
    #expect(run([(a, 3), (a, 3.4), (a, 3.8)], into: &t).map(kinds) == [[], ["page"], []])
  }

  @Test("縦書きの本で、落ち着いた先が横書きの画面(一覧・読み終えた画面)なら other。撮れなかったコマのあとは比べ直す")
  func trackerOther() {
    var t = PageTracker(insets: insets)
    let a = Self.vertical(), h = Self.horizontal()
    let got = run([(a, 0), (a, 0.4), (h, 3.0), (h, 3.4), (nil, 4.0), (a, 4.4), (a, 4.8)], into: &t).map(kinds)
    #expect(got == [[], ["text", "page"], [], ["other"], [], [], []])
  }

  /// 本物の字(架空の文)を、縦書きなら n 列、横書きなら n 行だけ描いたページ。1111×875pt の窓を 0.5px/pt で撮った大きさ
  static func drawn(_ n: Int, vertical: Bool, latin: Bool = false, seed: Int = 0, size: CGFloat = 20, items: Int? = nil) -> GrayFrame {
    let window = CGSize(width: 1111, height: 875), W = 555, H = 437
    let texts = latin
      ? ["The rain had stopped by noon. We walked home slowly, saying nothing. ", "He opened the door, looked around, and smiled. \"It is late,\" he said. "]
      : ["朝になると、庭の木に小さな鳥が来た。しばらく鳴いて、また飛んでいった。", "「もう帰ろうか。」と彼は言った。わたしは、だまってうなずいた。", "一つ、二つ、三つ。数えるうちに、雨はやんでいた。ゆっくりと歩く。"]
    let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(gray: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: W, height: H))
    c.scaleBy(x: 0.5, y: 0.5)
    let font = CTFontCreateWithName((latin ? "Times New Roman" : "HiraMinProN-W3") as CFString, size, nil)
    let room = (vertical ? window.height - 190 : window.width - 130) / (size * (latin ? 0.46 : 1))
    for i in 0..<n {
      let text = String((0..<12).map { texts[($0 + seed + i) % texts.count] }.joined().dropFirst(seed * 5).prefix(Int(i == n - 1 ? room * 0.6 : room)))
      let words = ["春の朝の庭の小鳥たち", "雨の日の長い午後に", "遠い町へ行く船の上", "白い花と川のほとり", "夜の汽車の窓の明り"]
      let item = items.map { String(words[(i + seed) % words.count].prefix(max(1, $0 - i % 3))) } // 短い項目(長さは少しずつ違う)
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: item ?? text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1),
        NSAttributedString.Key(kCTVerticalFormsAttributeName as String): vertical,
      ]))
      c.saveGState()
      if vertical {
        c.translateBy(x: window.width - 90 - CGFloat(i) * size * 1.7, y: window.height - 105)
        c.rotate(by: -.pi / 2)
        c.textPosition = .zero
      } else {
        c.textPosition = CGPoint(x: 60, y: window.height - 120 - CGFloat(i) * size * 1.7)
      }
      CTLineDraw(line, c)
      c.restoreGState()
    }
    return PageFrames.gray(c.makeImage()!, scale: 0.5)!
  }

  @Test("1〜4列(行)だけのページは、字の間の空きで向きを言い切らない。列(行)が多ければ言い切る", arguments: [1, 2, 3, 4, 8, 15], [16, 20, 36] as [CGFloat])
  func fewLines(_ n: Int, _ size: CGFloat) throws {
    for (vertical, latin) in [(true, false), (false, false), (false, true)] {
      for seed in 0..<3 {
        let r = try #require(PageFrames.textRect(Self.drawn(n, vertical: vertical, latin: latin, seed: seed, size: size), insets: insets))
        #expect(!r.sure || r.vertical == vertical, "縦書き \(vertical)・英語 \(latin)・\(seed)")
        if n >= 8 { #expect(r.sure) }
      }
    }
  }

  /// 一覧の向きを見分けられる字の大きさと、項目の字数(レビューで、ページと取り違えた範囲)
  static let lists: [(size: CGFloat, letters: Int)] = [(14, 2), (14, 5), (14, 8), (18, 2), (18, 5), (18, 7), (24, 2), (24, 5)]

  @Test("短い項目の一覧(目次など)は、行が並んでいれば、字の間の空きが多くても横書きと言い切る。短い列の並ぶ縦書き(句集など)も同じ", arguments: lists, [5, 10, 15])
  func shortItems(_ k: (size: CGFloat, letters: Int), _ n: Int) throws {
    for vertical in [true, false] where !vertical || k.letters > 2 || k.size > 14 { // 小さい1〜2字の列の並びは、横1行の字と変わらない
      for seed in 0..<3 {
        let r = try #require(PageFrames.textRect(Self.drawn(n, vertical: vertical, seed: seed, size: k.size, items: k.letters), insets: insets))
        #expect(r.sure && r.vertical == vertical, "縦書き \(vertical)・\(seed)")
      }
    }
  }

  @Test("縦書きの本で短い項目の横書きの一覧を開いても(横書きの本で短い縦の列の画面でも)、ページと数えず読まない。戻ったあとのめくりは1回", arguments: lists)
  func shortList(_ k: (size: CGFloat, letters: Int)) {
    for vertical in [true, false] where vertical || k.letters > 2 || k.size > 14 {
      var t = PageTracker(insets: insets)
      let a = Self.drawn(15, vertical: vertical), c = Self.drawn(15, vertical: vertical, seed: 4)
      let list = Self.drawn(10, vertical: !vertical, size: k.size, items: k.letters)
      let got = run([(a, 0), (a, 0.4), (list, 5), (list, 5.4), (c, 9), (c, 9.4)], into: &t)
      #expect(got.map(kinds).map { $0.filter { $0 != "text" } } == [[], ["page"], [], ["other"], [], ["turn", "page"]])
    }
  }

  @Test("章の終わりの1〜4列(行)だけのページも、本の書き方のページとして数えて読む。一覧とは取り違えない", arguments: [1, 2, 3, 4], [true, false])
  func chapterEnd(_ n: Int, _ vertical: Bool) {
    for seed in 1...3 {
      var t = PageTracker(insets: insets)
      let a = Self.drawn(15, vertical: vertical), b = Self.drawn(n, vertical: vertical, seed: seed), c = Self.drawn(15, vertical: vertical, seed: 4)
      let list = Self.drawn(15, vertical: !vertical)
      let got = run([(a, 0), (a, 0.4), (b, 5), (b, 5.4), (c, 9), (c, 9.4), (list, 13), (list, 13.4)], into: &t)
      #expect(got.map(kinds).map { $0.filter { $0 != "text" } } == [[], ["page"], [], ["turn", "page"], [], ["turn", "page"], [], ["other"]])
      for case .page(let r) in got.joined() { #expect(r.vertical == vertical) }
    }
  }

  /// 横書き1行だけのページ。cover なら、その行に小さな白い札がかぶる(辞書の吹き出しなど)
  static func oneLine(cover: Bool = false) -> GrayFrame {
    let w = 555, h = 437
    var px = [UInt8](repeating: 250, count: w * h)
    for i in 0..<12 { for y in 150..<156 { for x in (100 + i * 10)..<(106 + i * 10) { px[y * w + x] = 30 } } }
    if cover { for y in 146..<160 { for x in 95..<225 { px[y * w + x] = (148..<150).contains(y) && x < 120 ? 90 : 250 } } }
    return GrayFrame(width: w, height: h, pixels: px, scale: 0.5)
  }

  @Test("分かっている限界: 1行だけのページに小さな札がかぶって消えると、めくりと見分けられない")
  func popupOnShortPage() {
    var t = PageTracker(insets: insets)
    let a = Self.oneLine(), c = Self.oneLine(cover: true)
    let got = run([(a, 0), (a, 0.4), (c, 5), (c, 5.4), (a, 9), (a, 9.4)], into: &t).map(kinds)
    withKnownIssue("字の少ないページでは、字の4割が隠れると替わったとみなす(#75)") {
      #expect(!got.joined().contains("turn"))
    }
  }
}
