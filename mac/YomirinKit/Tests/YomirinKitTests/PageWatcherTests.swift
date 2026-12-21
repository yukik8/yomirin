import CoreGraphics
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
    let a = Self.vertical(), b = Self.vertical(columns: 3..<8)
    var got = run([(a, 0), (a, 0.4)], into: &t).map(kinds)
    #expect(got == [[], ["text", "page"]])
    t.lost()
    got = run([(a, 10), (a, 10.4), (b, 11.0), (b, 11.4), (a, 14.0), (a, 14.4)], into: &t).map(kinds)
    #expect(got == [[], [], [], ["text", "page"], [], ["text", "turn", "page"]])
  }

  @Test("縦書きの本で、落ち着いた先が横書きの画面(一覧・読み終えた画面)なら other。撮れなかったコマのあとは比べ直す")
  func trackerOther() {
    var t = PageTracker(insets: insets)
    let a = Self.vertical(), h = Self.horizontal()
    let got = run([(a, 0), (a, 0.4), (h, 3.0), (h, 3.4), (nil, 4.0), (a, 4.4), (a, 4.8)], into: &t).map(kinds)
    #expect(got == [[], ["text", "page"], [], ["other"], [], [], []])
  }
}

