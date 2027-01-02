// 計測中の本の窓を撮って、めくりと本文の枠を見つける(#75・アーキテクチャの ⑤⑥)。
// 撮るのは計測中で、本の窓が前にあるときだけ(不変条件 2)。本の窓1枚だけを、小さな灰色のコマ(1pt を 0.5px)にして
// 前のコマと比べ、捨てる(約束 11: 絵はメモリの中だけ。ファイルにもサーバにも出さない)。本文の字はここでは読まない。
//
// めくり: 本文の範囲で、はっきり変わった画素が多いコマのあと、落ち着いたコマが来たら1回(めくりの動きの途中は数えない)。
// 本文の枠: 地の色(いちばん多い明るさ)からはっきり違う画素の外枠。上下の帯(窓の題・柱・ページ表示)は外す。

import CoreGraphics
import Foundation

/// 灰色の小さなコマ。1px = 1/scale pt。
public struct GrayFrame: Equatable, Sendable {
  public let width: Int
  public let height: Int
  public let pixels: [UInt8]
  /// pt あたりの px
  public let scale: CGFloat

  public init(width: Int, height: Int, pixels: [UInt8], scale: CGFloat) {
    self.width = width
    self.height = height
    self.pixels = pixels
    self.scale = scale
  }

  /// 左から w px だけ(横に開いた欄を外す)。
  func cropped(_ w: Int) -> GrayFrame {
    guard w > 0, w < width else { return self }
    return GrayFrame(width: w, height: height, pixels: (0..<height).flatMap { pixels[($0 * width)..<($0 * width + w)] }, scale: scale)
  }

  @inline(__always) func at(_ x: Int, _ y: Int) -> UInt8 { pixels[y * width + x] }
}

/// 本文の枠(本の窓の中の pt・左上が原点)。重ねる窓の CSS の px と同じ。
public struct TextRect: Equatable, Sendable {
  public var left: CGFloat
  public var top: CGFloat
  public var right: CGFloat
  public var bottom: CGFloat
  public var vertical: Bool
  /// 書き方を字の並びから決められたか(1列・1行だけのページでは決められない)
  public var sure = true

  public var dict: [String: Any] {
    ["left": Double(left), "top": Double(top), "right": Double(right), "bottom": Double(bottom), "vertical": vertical]
  }

  /// 前の枠とほとんど同じか(4pt 以内)。
  func near(_ o: TextRect?) -> Bool {
    guard let o, o.vertical == vertical else { return false }
    return abs(left - o.left) <= 4 && abs(top - o.top) <= 4 && abs(right - o.right) <= 4 && abs(bottom - o.bottom) <= 4
  }
}

/// 本文を探す範囲から外す、窓の上と下の帯(pt)。
public struct BodyInsets: Equatable, Sendable {
  public var top: CGFloat
  public var bottom: CGFloat
  public init(top: CGFloat, bottom: CGFloat) {
    self.top = top
    self.bottom = bottom
  }
}

public enum PageFrames {
  /// 本のページとみなす地の明るさの違い(0〜255)。Kindle の読み終えた画面は白い地を 128 ほどに暗くする
  static let backgroundShift = 40

  /// 落ち着いたコマが、新しい本のページか。本の書き方(縦書きか)と違う向きの字の画面(Kindle のページの一覧)・
  /// 地の明るさが本と違う画面(読み終えた画面)と、前に読ませたページと同じコマ(そこから戻った)は、ページにしない。
  /// 字の見つからない画面(挿絵だけのページなど)はページにする。
  public static func isPage(_ frame: GrayFrame, insets: BodyInsets, vertical: Bool?, background: Int? = nil, last: GrayFrame?) -> Bool {
    if samePage(last, frame, insets: insets) { return false }
    // 地の明るさが本と違う(読み終えた画面は本を暗く覆う。後ろの字が透けて、向きでは分からない)
    if let bg = background, abs(PageReader.background(frame) - bg) > backgroundShift { return false }
    if let v = vertical, let r = textRect(frame, insets: insets), r.sure, r.vertical != v { return false }
    return true
  }

  /// 2つのコマが同じページか(大きさが同じで、本文の所がほとんど変わっていない)。
  public static func samePage(_ a: GrayFrame?, _ b: GrayFrame, insets: BodyInsets) -> Bool {
    guard let a, a.width == b.width, a.height == b.height else { return false }
    return change(a, b, insets: insets) < TurnDetector.settled && !replaced(a, b, insets: insets)
  }

  /// 字が替わったとみなす、前のコマの字の画素のうち明るさの替わった割合
  static let replacedShare = 0.4
  /// 字があるとみなす画素の数(1pt を 0.5px で撮って、本文の字1つの半分ほど)
  static let fewInk = 20

  /// 前のコマにあった字が、別の字に替わったか(または消えたか)。字の少ないページのめくりは、本文の範囲に対する割合では
  /// 小さすぎて分からないので、あった字に対する割合で見る。字の上に色が付いた(選んだ)・字が足された、では替わらない。
  /// 前のコマに字が無ければ、字が現れたか。
  public static func replaced(_ a: GrayFrame, _ b: GrayFrame, insets: BodyInsets) -> Bool {
    guard a.width == b.width, a.height == b.height, a.pixels != b.pixels else { return false }
    let ys = rows(a, insets)
    guard !ys.isEmpty else { return false }
    let range = (ys.lowerBound * a.width)..<(ys.upperBound * a.width)
    let bgA = background(a, range), bgB = background(b, range)
    // 地の明るさが替わったら(暗い表紙 → 白いページ)、前の字と同じ明るさの地は、字が残ったのではない
    let flipped = abs(bgA - bgB) > backgroundShift
    var old = 0, altered = 0, new = 0
    a.pixels.withUnsafeBufferPointer { pa in
      b.pixels.withUnsafeBufferPointer { pb in
        for i in range {
          let x = Int(pa[i]), y = Int(pb[i])
          if abs(x - bgA) > inkLevel {
            old += 1
            if abs(x - y) > changeLevel || (flipped && abs(y - bgB) <= inkLevel) { altered += 1 }
          }
          if abs(y - bgB) > inkLevel { new += 1 }
        }
      }
    }
    if old < fewInk { return new >= fewInk }
    return Double(altered) >= Double(old) * replacedShare
  }

  /// 本文の範囲の字の画素の数(白いページなら fewInk より少ない)
  static func ink(_ f: GrayFrame, insets: BodyInsets) -> Int {
    let ys = rows(f, insets)
    guard !ys.isEmpty else { return 0 }
    let range = (ys.lowerBound * f.width)..<(ys.upperBound * f.width)
    let bg = background(f, range)
    return f.pixels[range].count { abs(Int($0) - bg) > inkLevel }
  }

  /// 字が少しでも入れ替わったか(消えた字と現れた字が、どちらも 4px 以上)。濃い色で選んだ・線を引いた・印や棒が付いただけなら、
  /// 現れるだけで消えないので、替わらない
  static func touched(_ a: GrayFrame, _ b: GrayFrame, insets: BodyInsets) -> Bool {
    guard a.width == b.width, a.height == b.height else { return false }
    let ys = rows(a, insets)
    guard !ys.isEmpty else { return false }
    let range = (ys.lowerBound * a.width)..<(ys.upperBound * a.width)
    let bgA = background(a, range), bgB = background(b, range)
    var gone = 0, came = 0
    for i in range {
      let x = Int(a.pixels[i]), y = Int(b.pixels[i])
      guard abs(x - y) > inkLevel else { continue }
      switch (abs(x - bgA) > inkLevel, abs(y - bgB) > inkLevel) {
      case (true, false): gone += 1
      case (false, true): came += 1
      default: break
      }
    }
    return gone >= 4 && came >= 4
  }

  /// 窓の端の、いちばん多い明るさと、その割合。左の端・右の端・上の帯(窓の題の下。本文の範囲より上)。
  static func edges(_ f: GrayFrame, insets: BodyInsets) -> (left: (level: Int, share: Double), right: (level: Int, share: Double), top: (level: Int, share: Double))? {
    let ys = rows(f, insets), edge = max(2, f.width / 50), band = (ys.lowerBound / 3)..<(ys.lowerBound * 3 / 4)
    guard !ys.isEmpty, !band.isEmpty, f.width > edge * 4 else { return nil }
    let most = { (xs: Range<Int>, ys: Range<Int>) -> (level: Int, share: Double) in
      var hist = [Int](repeating: 0, count: 256)
      for y in ys { for x in xs { hist[Int(f.at(x, y))] += 1 } }
      let level = hist.indices.max { hist[$0] < hist[$1] } ?? 255
      return (level, Double(hist[level]) / Double(xs.count * ys.count))
    }
    return (most(1..<(1 + edge), ys), most((f.width - 1 - edge)..<(f.width - 1), ys), most(1..<(f.width - 1), band))
  }

  /// 本のページを半分ほどの暗さにして覆った画面か(Kindle の読み終えた画面。白い地 255 が 128)。真ん中には大きな札が重なるので、
  /// 窓の端で見る。前に確かめたページの端と比べるので、もともと端が灰色のページとは取り違えない(大きさの違うページとは比べず、
  /// 本の地の明るさと比べる)。端が1色でなければ違う。前の端がもともと暗ければ、覆われたかは決められないので nil(覆えば必ず暗くなる
  /// ので、はっきり暗くなっていなければ違う)。
  /// top: 上の帯も暗くなっていることまで求める
  static func isDimmed(_ f: GrayFrame, page: GrayFrame?, book: Int, insets: BodyInsets, top: Bool) -> Bool? {
    guard let e = edges(f, insets: insets) else { return false }
    let was = page.flatMap { $0.width == f.width && $0.height == f.height ? edges($0, insets: insets) : nil }
    var out: Bool? = true
    for (now, before) in [(e.left, was?.left.level), (e.right, was?.right.level)] + (top ? [(e.top, was?.top.level)] : []) {
      let before = before ?? book
      if before < 90 {
        if Double(now.level) > Double(before) * 0.65 + 2 { out = false } else if out == true { out = nil }
      } else if now.share < 0.8 || !(0.35...0.65).contains(Double(now.level) / Double(before)) { out = false }
    }
    return out
  }

  /// 上の帯の明るさが違うか(Kindle の一覧では、書名の帯が暗い道具の帯に替わる)。
  static func topChanged(_ a: GrayFrame, _ b: GrayFrame, insets: BodyInsets) -> Bool {
    guard let a = edges(a, insets: insets), let b = edges(b, insets: insets) else { return false }
    return abs(a.top.level - b.top.level) > backgroundShift
  }

  /// 本文の範囲の地の色(いちばん多い明るさ)。
  private static func background(_ f: GrayFrame, _ range: Range<Int>) -> Int {
    var hist = [Int](repeating: 0, count: 256)
    f.pixels.withUnsafeBufferPointer { p in for i in range { hist[Int(p[i])] += 1 } }
    return hist.indices.max { hist[$0] < hist[$1] } ?? 255
  }

  /// 画素が「はっきり変わった」とみなす明るさの差(0〜255)
  static let changeLevel = 24
  /// 字(地の色とはっきり違う)とみなす明るさの差
  static let inkLevel = 60

  /// 撮った絵を灰色のコマにする(絵の大きさのまま。小さく撮るのは撮るときに決める)。
  public static func gray(_ image: CGImage, scale: CGFloat) -> GrayFrame? {
    let w = image.width, h = image.height
    guard w > 0, h > 0 else { return nil }
    var pixels = [UInt8](repeating: 0, count: w * h)
    let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
      guard let ctx = CGContext(
        data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
      ) else { return false }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    return ok ? GrayFrame(width: w, height: h, pixels: pixels, scale: scale) : nil
  }

  /// 本文を探す行の範囲(px)。
  static func rows(_ f: GrayFrame, _ insets: BodyInsets) -> Range<Int> {
    let y0 = min(f.height, max(0, Int((insets.top * f.scale).rounded(.up))))
    let y1 = max(y0, min(f.height, f.height - Int((insets.bottom * f.scale).rounded(.up))))
    return y0..<y1
  }

  /// 2つのコマの、本文の範囲で、はっきり変わった画素の割合(0〜1)。大きさが違えば 1。
  public static func change(_ a: GrayFrame, _ b: GrayFrame, insets: BodyInsets) -> Double {
    guard a.width == b.width, a.height == b.height else { return 1 }
    let ys = rows(a, insets)
    guard !ys.isEmpty else { return 0 }
    var n = 0
    for y in ys {
      let row = y * a.width
      for x in 0..<a.width where abs(Int(a.pixels[row + x]) - Int(b.pixels[row + x])) > changeLevel { n += 1 }
    }
    return Double(n) / Double(ys.count * a.width)
  }

  /// 本文の枠(窓の pt)。字が見つからなければ nil。
  public static func textRect(_ f: GrayFrame, insets: BodyInsets) -> TextRect? {
    let ys = rows(f, insets)
    guard !ys.isEmpty else { return nil }
    // 地の色: いちばん多い明るさ
    var hist = [Int](repeating: 0, count: 256)
    for y in ys { for x in 0..<f.width { hist[Int(f.at(x, y))] += 1 } }
    let bg = hist.indices.max { hist[$0] < hist[$1] } ?? 255
    var rowInk = [Int](repeating: 0, count: f.height)
    for y in ys {
      for x in 0..<f.width where abs(Int(f.at(x, y)) - bg) > inkLevel { rowInk[y] += 1 }
    }
    // 窓の幅いっぱいの帯(Kindle のツールバーの下の帯が、下の帯の外まで出てくる)は字ではない
    let bar = f.width * 19 / 20
    for y in ys where rowInk[y] >= bar { rowInk[y] = 0 }
    var cols = [Int](repeating: 0, count: f.width)
    for y in ys where rowInk[y] > 0 {
      for x in 0..<f.width where abs(Int(f.at(x, y)) - bg) > inkLevel { cols[x] += 1 }
    }
    // 窓の縁の線や小さな印を拾わないよう、字の画素が 2 つ以上ある列・行だけを数える
    guard let x0 = cols.firstIndex(where: { $0 >= 2 }), let x1 = cols.lastIndex(where: { $0 >= 2 }),
          let y0 = ys.first(where: { rowInk[$0] >= 2 }), let y1 = ys.last(where: { rowInk[$0] >= 2 }),
          x1 > x0, y1 > y0 else { return nil }
    // 縦書きか: 列の間の広いすき間(3px 以上)が、行の間の広いすき間より多い
    let between = (gaps(Array(cols[x0...x1])), gaps(Array(rowInk[y0...y1])))
    // 列か行が少ないと、句読点や単語の間の空きのほうが多くなるので、数では言い切れない。そのときは、間隔のそろった並び
    // (行や列の間は、字の間より広い)がどちらか一方にだけあるかを見る。無ければ言い切らず、本の書き方に従う(PageTracker)。
    // 本の書き方がまだ分からなければ、並びらしいほう、少ないほう、形の順で仮に決める
    let few = (isFew(cols, axis: f.width), isFew(rowInk, axis: f.height))
    let more = between.0 > between.1
    var sure = between != (0, 0) && !(more ? few.1 : few.0)
    var vertical = more
    if !sure {
      let c = spacing(cols), r = spacing(rowInk)
      let inCols = lines(c, across: r), inRows = lines(r, across: c)
      sure = (inCols >= 4) != (inRows >= 4)
      if sure { vertical = inCols >= 4 }
      else if (inCols >= 2) != (inRows >= 2) { vertical = inCols >= 2 }
      else { vertical = few.0 != few.1 ? few.0 : y1 - y0 > x1 - x0 }
    }
    let s = f.scale
    return TextRect(left: CGFloat(x0) / s, top: CGFloat(y0) / s, right: CGFloat(x1 + 1) / s, bottom: CGFloat(y1 + 1) / s, vertical: vertical, sure: sure)
  }

  /// 列(行)が数えるほどしか無いか: 字のまとまりが 5 つ以下で、どれも字の幅ほど(窓の 1/8 まで)しかない。
  /// 本文が並ぶ向きのまとまりは窓いっぱいに伸びるので、これには入らない。
  static func isFew(_ profile: [Int], axis: Int) -> Bool {
    var widths: [Int] = [], start: Int?, last = 0
    for (i, v) in profile.enumerated() where v > 0 {
      if let s = start, i - last > 3 {
        widths.append(last - s + 1)
        start = i
      }
      if start == nil { start = i }
      last = i
    }
    if let s = start { widths.append(last - s + 1) }
    return widths.count <= 5 && widths.allSatisfy { $0 * 8 <= axis }
  }

  /// まとまりの並び: 数・太さ・間・間隔(どれも真ん中の値)と、間隔がそろっているか。1つだけなら、間隔は太さ。
  static func spacing(_ profile: [Int]) -> (count: Int, thick: Int, space: Int, pitch: Int, even: Bool) {
    var starts: [Int] = [], ends: [Int] = []
    for (i, v) in profile.enumerated() where v > 0 {
      if let e = ends.last, i == e + 1 { ends[ends.count - 1] = i } else {
        starts.append(i)
        ends.append(i)
      }
    }
    guard !starts.isEmpty else { return (0, 0, 0, 0, false) }
    let thick = zip(starts, ends).map { $1 - $0 + 1 }.sorted()[starts.count / 2]
    guard starts.count >= 2 else { return (1, thick, 0, thick, false) }
    let space = zip(starts.dropFirst(), ends).map { $0 - $1 - 1 }.sorted()[(starts.count - 1) / 2]
    let pitches = zip(starts.dropFirst(), starts).map { $0 - $1 }
    let usual = pitches.sorted()[pitches.count / 2]
    let even = pitches.filter { abs($0 - usual) * 5 <= usual }.count * 3 >= pitches.count * 2
    return (starts.count, thick, space, usual, even)
  }

  /// 行(列)らしく並んだまとまりの数。間隔がそろい、間が太さの 1/3 より広く、字の送りとは言えないとき。行でなければ 0。
  /// 字の送りと見るのは、反対側が1行だけで、間隔がその太さ(字の大きさ)とほとんど同じか、
  /// 反対側も行らしく並んでいて、間隔がそれよりはっきり広くはないとき。
  static func lines(_ a: (count: Int, thick: Int, space: Int, pitch: Int, even: Bool),
                    across b: (count: Int, thick: Int, space: Int, pitch: Int, even: Bool)) -> Int {
    guard a.count >= 2, a.even, a.space * 3 > a.thick else { return 0 }
    let wider = a.pitch * 20 >= b.pitch * 27
    if b.count == 1 { return wider || b.thick > a.pitch * 2 ? a.count : 0 } // 太い1つは、字の位置がそろわない行の重なり
    return wider || !b.even || b.space * 3 <= b.thick ? a.count : 0
  }

  /// 字の無い所が 3 つ以上続く所の数。
  static func gaps(_ profile: [Int]) -> Int {
    var n = 0, run = 0
    for v in profile {
      if v == 0 {
        run += 1
      } else {
        if run >= 3 { n += 1 }
        run = 0
      }
    }
    return n
  }
}

/// めくりの見分け: はっきり変わったコマのあと、落ち着いたコマが来たら1回。
public struct TurnDetector: Sendable {
  /// 本文の範囲で、これより多く変われば「動いている」(字の少ないページは PageFrames.replaced でも見る)
  static let moved = 0.03
  /// これより少なければ「落ち着いた」
  static let settled = 0.004
  /// 前のめくりからこれより短ければ、続けてめくったのか描き直しなのかを、字が替わったかで見分ける(PageTracker)
  static let minGap: TimeInterval = 1.0

  public enum Settled: Equatable, Sendable { case none, turn, soon }

  var moving = false
  var lastTurn = Date.distantPast

  public init() {}

  /// コマの変わり方を入れる。動いて落ち着いたら turn(前のめくりから 1 秒以内なら soon)。
  public mutating func settle(_ change: Double, replaced: Bool = false, at now: Date) -> Settled {
    if change >= Self.moved || replaced {
      moving = true
      return .none
    }
    guard moving, change < Self.settled else { return .none }
    moving = false
    let soon = now.timeIntervalSince(lastTurn) < Self.minGap
    lastTurn = now
    return soon ? .soon : .turn
  }

  /// めくりが終わったら true(1 秒以内の続きは入れない)。
  public mutating func feed(_ change: Double, at now: Date) -> Bool { settle(change, at: now) == .turn }

  public mutating func reset() { moving = false }
}

/// 撮ったコマを順に受けて、本文の枠・めくり・新しいページを決める(撮り方と時計から切り離して試せるように)。
///
/// 比べ直し(初めのコマ・本の窓が前に戻った・窓の大きさが変わった)のあとは:
/// - 2枚続けて同じコマになるまで読まない(窓が動いている途中・描きかけのコマを読まない)
/// - 2 秒の間に落ち着いた大きな変化は、描き直しとして読み直し、めくりに数えない
///   (本の上の絵・拡張の「開いた直後はめくりではない」と同じ。Kindle は前に出た直後にページを描き直すことがある)
public struct PageTracker: Sendable {
  public enum Event: Equatable, Sendable {
    /// 本文の枠が変わった
    case text(TextRect)
    /// めくった(text のあと、page の前に来る)
    case turn
    /// 新しいページが落ち着いた。本文を読むのはここから
    case page(TextRect)
    /// 本のページでない画面に替わった(読み終えた画面・ページの一覧など)。sideways: 本の書き方と違う向きの字の画面
    case other(sideways: Bool)

    var isOther: Bool { if case .other = self { true } else { false } }
  }

  static let grace: TimeInterval = 2.0

  let insets: BodyInsets
  private var prev: GrayFrame?
  /// 最後に読ませたページのコマ(前から外れて戻ったときに、同じページを読み直さない)
  private(set) var pageFrame: GrayFrame?
  /// 始めた本だと確かめられた、いちばん新しいページのコマ。本を確かめられない間にめくったかは、これと比べて決める
  private var base: GrayFrame?
  /// 本の窓は前にあるまま、見るのを止めていた(本を確かめられない・撮れない・渡したページを使えなかった)
  private var held = false
  /// この本の書き方(縦書きか)と地の明るさ。最初のページで決める
  private(set) var vertical: Bool?
  private var background: Int?
  /// 始めた本だと確かめられたページで決めた書き方と地の明るさ(確かめで弾いた画面で決めたものは、ここに戻す)
  private var sure: (vertical: Bool?, background: Int?, backed: Bool) = (nil, nil, false)
  /// 地の明るさを、2ページ続けて見て決めたか(1ページだけなら、暗い表紙かもしれない)
  private var backed = false
  /// めくったら白い画面になった時刻(白いページか、次のページが出るまでの間か、まだ分からない)
  private var whiteSince: Date?
  static let whiteWait: TimeInterval = 1.0
  /// 最後のページに着いている(次に来るのは、読み終えた画面かもしれない)
  var atEnd = false
  /// 下の帯のページの表示が進んでいた(めくりを見落としたかもしれない)
  private var advanced = false
  /// 地の明るさの違う画面が続いた回数と、その明るさ(続けば、本人が地の色を替えたとみなす)
  private var odd: (background: Int, count: Int)?
  private var detector = TurnDetector()
  /// いまの本文の枠(まだ測っていなければ nil)
  public private(set) var rect: TextRect?
  /// 比べ直した時刻と、まだ2枚続けて同じコマが来ていないか
  private var since: Date?
  private var unsettled = false
  /// 最後に知らせたページを、もう一度知らせるか
  private var again = false
  /// いまのページを読み直した回数(読み取りの失敗)
  private var retries = 0
  static let maxRetries = 2

  public init(insets: BodyInsets) {
    self.insets = insets
  }

  /// 本の窓が前に無くなった。戻ったら、そのときのコマから比べ直す(離れている間に替わったページは、めくりに数えない)
  public mutating func lost() {
    hold()
    held = false
    base = nil
  }

  /// 本の窓は前にあるが、見られない。また見られるようになって、ページが替わっていたら、めくり1回とする(何回めくったかは
  /// 分からない。下の帯のページ表示は1回のめくりで 2〜3 進むことがあるので、回数には使えない)
  mutating func hold() {
    prev = nil
    whiteSince = nil
    advanced = false
    detector.reset()
    held = true
  }

  /// 比べ直しのあとで、大きな変化を描き直しとみている間か
  func isFresh(at now: Date) -> Bool { since.map { now.timeIntervalSince($0) < Self.grace } ?? false }

  /// 最後に見たコマが、本の地を半分ほど暗く覆った画面か(地の暗い本では nil)
  var dimmed: Bool? {
    guard let prev, let background, background >= 128 else { return nil }
    return PageFrames.isDimmed(prev, page: base, book: background, insets: insets, top: false)
  }

  /// めくりの動きの途中か(落ち着くのを待っている)
  var moving: Bool { detector.moving || (unsettled && prev != nil) }
  /// 下の帯のページの表示が、最後に確かめたページから少し進んだ(戻った)。画面の字も替わっていれば、めくりとして出す
  mutating func placeAdvanced() { advanced = true }

  /// 渡したページを使えなかった(始めた本だと確かめられなかった)。次に落ち着いたコマを、もう一度ページとして出す
  public mutating func forget() {
    hold()
    pageFrame = nil
    (vertical, background, backed) = sure
    odd = nil
  }

  /// 渡したページは、始めた本のものだった。ここで決めた書き方と地の明るさを、この本のものとする。
  /// 返すのは、前に確かめたページからめくったと言えるか。めくりは見つけたときに直前の1枚と比べて決めるが、その1枚が
  /// あとで捨てられていることがある(一覧をページと取り違え、確かめている間に元のページへ戻った)
  @discardableResult
  mutating func confirm(_ frame: GrayFrame?) -> Bool {
    sure = (vertical, background, backed)
    defer { base = frame }
    guard let base, let frame else { return true }
    return isTurn(base, frame)
  }

  /// 書き方を決め直す(違う向きの画面が、始めた本のページだと確かめられた)。次に落ち着いたコマで決め、ページとして出す
  mutating func redecide() {
    sure = (nil, nil, false)
    forget()
  }

  /// めくりと見つけたコマは一覧で、確かめる1枚を撮ったときにはもう閉じていたか: ページの番号が前のまま(samePlace)・コマの上の帯の
  /// 明るさが前に確かめたページと違う・撮った直後にはもうそのコマでない(!still)、の3つがそろったとき。
  /// そうなら forget し、次に落ち着いたコマを、前に確かめたページと比べて決める
  func wasList(_ frame: GrayFrame?, samePlace: Bool, still: Bool) -> Bool {
    guard samePlace, !still, let base, let frame else { return false }
    return PageFrames.topChanged(base, frame, insets: insets)
  }

  /// 最後に知らせたページのままか
  func shows(_ frame: GrayFrame) -> Bool { same(pageFrame, frame) }
  func same(_ a: GrayFrame?, _ b: GrayFrame) -> Bool { PageFrames.samePage(a, b, insets: insets) }

  /// 知らせたページを読めなかった(撮る間に表示が動いた)。同じページが落ち着いていたら、もう一度出す(めくりではない)
  mutating func readAgain() { again = true }

  /// 知らせたページの字を読み取れなかった。もう一度出す(1ページに2回まで。読めないページを休みなく読み直さない)
  mutating func retry() -> Bool {
    guard retries < Self.maxRetries else { return false }
    retries += 1
    again = true
    return true
  }

  public mutating func feed(_ frame: GrayFrame?, at now: Date) -> [Event] {
    guard let frame else {
      hold()
      return []
    }
    defer { prev = frame }
    guard let p = prev, p.width == frame.width, p.height == frame.height else {
      detector.reset()
      // 前にあるまま見られなかっただけなら、窓の描き直しは無い。続けてのめくりをすぐ数える
      if !(held && base?.width == frame.width && base?.height == frame.height) { since = now }
      unsettled = true
      return []
    }
    let moved = PageFrames.change(p, frame, insets: insets)
    let replaced = PageFrames.replaced(p, frame, insets: insets)
    if unsettled {
      guard moved < TurnDetector.settled, !replaced else { return [] }
      unsettled = false
      if shows(frame) { base = pageFrame }
      let turned = held && base.map { isTurn($0, frame) } ?? false
      held = false
      // 戻ったら(見られるようになったら)もう読み終えた画面だった、もある。ページでない画面なら知らせる
      return accept(frame, turn: turned, changed: true)
    }
    if again, moved < TurnDetector.settled, !replaced, shows(frame), let r = rect {
      again = false
      detector.reset()
      return [.page(r)]
    }
    let settled = detector.settle(moved, replaced: replaced, at: now)
    if settled == .none {
      guard !detector.moving, moved < TurnDetector.settled else {
        whiteSince = nil
        return []
      }
      if let w = whiteSince, now.timeIntervalSince(w) >= Self.whiteWait { // 白いままなので、白いページ
        whiteSince = nil
        return accept(frame, turn: (pageFrame ?? base).map { isTurn($0, frame) } ?? true, changed: true)
      }
      return advanced ? missed(frame) : []
    }
    if let s = since, now.timeIntervalSince(s) < Self.grace { return accept(frame, turn: false, changed: true) }
    // 字のあるページから、地の明るさはそのままで白い画面に替わった。次のページが出るまでの間かもしれないので、少し待つ
    if let p = pageFrame, PageFrames.ink(frame, insets: insets) < PageFrames.fewInk, PageFrames.ink(p, insets: insets) >= PageFrames.fewInk,
       background.map({ abs(PageReader.background(frame) - $0) <= PageFrames.backgroundShift }) ?? true {
      whiteSince = now
      return []
    }
    // めくったのは、前のページの字が別の字に替わったときだけ。字が残っていれば、字を選んだ・色を付けた・消した・描き足した。
    // どちらでも新しい中身は渡す(前のページの字のまま次のめくりまで過ごさない)。
    // 渡したページを使えなかったあと(一覧が開く途中をページと取り違えた)は、最後に確かめたページと比べる
    let turned = (pageFrame ?? base).map { isTurn($0, frame) } ?? true
    return accept(frame, turn: turned, changed: turned || settled == .turn)
  }

  /// ページの表示は進んだのに、めくりに気づいていない。字の少ないページどうしで、同じ位置に同じ字が残った(「第一部」→「第二部」)。
  /// 大きく違う画面は、ふつうの見分けに任せる(一覧など)。
  private mutating func missed(_ frame: GrayFrame) -> [Event] {
    advanced = false
    guard let p = pageFrame, PageFrames.change(p, frame, insets: insets) < TurnDetector.moved, PageFrames.touched(p, frame, insets: insets) else { return [] }
    pageFrame = nil
    let out = accept(frame, turn: true)
    if out.isEmpty { pageFrame = p }
    return out
  }

  /// 前のページの字が消え、いまのページの字が新しく現れたか。濃い色で選ぶと選んだ所も字に見えるので、両側から見る
  func isTurn(_ a: GrayFrame, _ b: GrayFrame) -> Bool {
    PageFrames.replaced(a, b, insets: insets) && PageFrames.replaced(b, a, insets: insets)
  }

  /// 落ち着いたコマを受ける。新しいページなら枠と(めくりなら)めくりとページを、ページでない画面に替わったなら other を返す。
  /// changed: 画面が大きく替わって落ち着いた(字を選んだだけなどではない)
  private mutating func accept(_ frame: GrayFrame, turn: Bool, changed: Bool = false) -> [Event] {
    guard isPage(frame) else {
      // 読書アプリの一覧や読み終えた画面に替わった(そこから同じページに戻ったのは数えない)
      guard changed, !PageFrames.samePage(pageFrame, frame, insets: insets) else { return [] }
      return [.other(sideways: !isCovered(frame) && PageFrames.isPage(frame, insets: insets, vertical: nil, background: background, last: pageFrame))]
    }
    var out: [Event] = []
    if var r = PageFrames.textRect(frame, insets: insets) {
      if r.sure { vertical = vertical ?? r.vertical } else { r.vertical = vertical ?? r.vertical }
      // 枠はめくるたびに少し替わる(字の少ないページ)。知らせるのは大きく替わったときだけ
      if !r.near(rect) { out.append(.text(r)) }
      rect = r
    }
    if turn { out.append(.turn) }
    if background == nil { background = PageReader.background(frame) } else if let base, !PageFrames.samePage(base, frame, insets: insets) { backed = true }
    pageFrame = frame
    advanced = false
    again = false
    retries = 0
    if let r = rect { out.append(.page(r)) }
    return out
  }

  /// 落ち着いたコマが新しいページか(PageFrames.isPage)。地の明るさの違う画面が3回続いたら、地の色を替えたとみなして受ける。
  private mutating func isPage(_ frame: GrayFrame) -> Bool {
    let bg = PageReader.background(frame)
    if let usual = background, !backed, bg - usual > PageFrames.backgroundShift {
      // 最初の1ページだけが暗かった(表紙)。書き方も、このページから決め直す(読み終えた画面は暗くなるほうなので、これには入らない)
      (background, vertical, odd) = (bg, nil, nil)
    } else if let usual = background, abs(bg - usual) > PageFrames.backgroundShift {
      if let o = odd, abs(o.background - bg) <= 10 { odd = (bg, o.count + 1) } else { odd = (bg, 1) }
      if let o = odd, o.count >= 3 {
        background = bg
        odd = nil
      }
    } else {
      odd = nil
    }
    // 読み終えた画面に明るい札が大きく重なると、いちばん多い明るさは本と同じになる
    return !isCovered(frame) && PageFrames.isPage(frame, insets: insets, vertical: vertical, background: background, last: pageFrame)
  }

  /// 本のページを暗く覆った画面か。途中のページでは、上の帯まで暗いときだけ(両端が灰色のページを落とさない)
  private func isCovered(_ frame: GrayFrame) -> Bool {
    guard let background, background >= 128 else { return false }
    return PageFrames.isDimmed(frame, page: base, book: background, insets: insets, top: !atEnd) == true
  }
}

/// 計測中の本の窓を撮り続けて、めくりと本文の枠を知らせる。
@MainActor
public final class PageWatcher {
  /// 1枚のコマから分かったこと(起きた順)
  public var onEvents: ((CaptureGate.Pass, [PageTracker.Event]) -> Void)?

  /// 撮る間隔(秒)。「変わった → 落ち着いた」を見るので、1ページが 0.8 秒より短く見えただけなら、めくりを1回落とすことがある
  static let interval: TimeInterval = 0.4
  /// 1pt を何 px で撮るか(字の外枠とめくりが分かれば足りる)
  static let pxPerPt: CGFloat = 0.5

  /// 欄の幅は字の位置から出すので数 pt ずれる。欄の縁を字と数えないよう、余白の分だけ内側で切る
  static let paneEdge: CGFloat = 12

  private let gate: CaptureGate
  private var timer: Timer?
  private var pass: CaptureGate.Pass?
  private var isHere: (() -> Bool)?
  private var isInFront: (() -> Bool)?
  private var tracker: PageTracker?
  private var busy = false
  /// 窓の右に開いている欄の幅(pt)
  private var pane: CGFloat = 0
  /// 欄の幅が替わったための比べ直しの間か。この間のめくりは描き直しと見分けられないので、PageFlow がページの番号で決める。
  /// 窓の大きさが替わった・本を離れたための比べ直しは入れない
  private(set) var recast = false
  private var windowSize: CGSize?
  /// stillShowing が撮ったコマ(欄を切る前)と、窓の幅
  private var look: (frame: GrayFrame, width: CGFloat)?
  /// start・stop のたびに増やす(前の計測で待ったままの1枚が、次の計測の見張りを止めない)
  private var generation = 0

  public init(gate: CaptureGate) { self.gate = gate }

  /// いまの本文の枠(まだ測っていなければ nil)
  public var text: TextRect? { tracker?.rect }

  /// isHere: 始めた本だと確かめられていて、見てよいか。isInFront: 見られないのが、窓は前のまま確かめられないだけか
  public func start(
    _ pass: CaptureGate.Pass, insets: BodyInsets, timer on: Bool = true,
    isInFront: @escaping () -> Bool = { false }, isHere: @escaping () -> Bool
  ) {
    stop()
    self.pass = pass
    self.isHere = isHere
    self.isInFront = isInFront
    tracker = PageTracker(insets: insets)
    guard on else { return }
    timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { _ = Task { await self?.step(at: Date()) } }
    }
  }

  public func stop() {
    timer?.invalidate()
    timer = nil
    pass = nil
    isHere = nil
    isInFront = nil
    tracker = nil
    pane = 0
    (recast, windowSize, look) = (false, nil, nil)
    generation += 1
    busy = false
  }

  /// 撮った1枚の、本文側だけのコマ。
  private func frame(_ shot: Shot) -> GrayFrame? {
    guard let f = PageFrames.gray(shot.image, scale: shot.scale) else { return nil }
    return bodySide(f, shot.window.width, pane)
  }

  private func bodySide(_ f: GrayFrame, _ width: CGFloat, _ pane: CGFloat) -> GrayFrame {
    pane > 0 ? f.cropped(Int((width - pane - Self.paneEdge) * f.scale)) : f
  }

  /// 横の欄(注釈)の幅が替わった。本文が組み直されるので、次に落ち着いたコマを、めくりでない新しいページとして出す。
  func setPane(_ width: CGFloat) {
    pane = width
    recast = true
    tracker?.forget()
  }

  /// いま見えているのが、見つけたコマのままか(同じ大きさのコマを1枚撮って比べる)。
  func stillShowing(_ pass: CaptureGate.Pass, _ seen: GrayFrame?) async -> Bool {
    let pane = pane // 撮っている間に欄の幅が替わったと分かっても、見つけたコマと同じ所を比べる
    guard let shot = try? await gate.shoot(pass, .whole(pxPerPt: Self.pxPerPt)), self.pass == pass,
          let f = PageFrames.gray(shot.image, scale: shot.scale) else { return false }
    look = (f, shot.window.width)
    return tracker?.same(seen, bodySide(f, shot.window.width, pane)) ?? false
  }

  /// stillShowing で最後に見たコマを、いまの欄の幅で切ったもの
  var looked: GrayFrame? { look.map { bodySide($0.frame, $0.width, pane) } }

  /// a から b で、本文の字が替わったか(どちらかが無ければ、替わっていないとみる)
  func replaced(_ a: GrayFrame?, _ b: GrayFrame?) -> Bool {
    guard let a, let b, let tracker else { return false }
    return tracker.isTurn(a, b)
  }

  /// 知らせたページの字を読めなかった。まだそのページなら、落ち着いたときにもう一度知らせる。
  func readAgain(_ pass: CaptureGate.Pass) { if self.pass == pass { tracker?.readAgain() } }

  /// 渡したページを使えなかった。
  func forget() { tracker?.forget() }

  /// 知らせたページの字を読み取れなかった。もう一度知らせるなら true(回数に上限がある)。
  func retry(_ pass: CaptureGate.Pass) -> Bool { self.pass == pass && tracker?.retry() == true }

  /// 見つけたコマは、もう閉じた一覧だったか(PageTracker.wasList)。
  func wasList(_ pass: CaptureGate.Pass, _ frame: GrayFrame?, samePlace: Bool, still: Bool) -> Bool {
    self.pass == pass && tracker?.wasList(frame, samePlace: samePlace, still: still) == true
  }

  /// 渡したページは始めた本のものだった。
  @discardableResult
  func confirm(_ pass: CaptureGate.Pass, _ frame: GrayFrame?) -> Bool { self.pass == pass && tracker?.confirm(frame) == true }

  /// 最後に知らせたページのコマ
  var shown: GrayFrame? { tracker?.pageFrame }

  /// 本を離れた(次の見回りの前に戻っても、離れている間に替わったページをめくりに数えない)。
  func lost() {
    recast = false
    tracker?.lost()
  }

  /// めくりの動きの途中か。
  var moving: Bool { tracker?.moving ?? false }

  /// 下の帯のページの表示が、最後のページになった(最後でなくなった)。
  func atEnd(_ on: Bool) { tracker?.atEnd = on }

  /// 下の帯のページの表示が進んでいた。
  func placeAdvanced() { tracker?.placeAdvanced() }

  /// いまの画面が、読み終えた画面らしいか(本の地を半分ほど暗く覆っている)。地の暗い本では見分けられないので nil
  var dimmed: Bool? { tracker?.dimmed }

  /// 本の書き方(縦書きか)。まだ決まっていなければ nil。
  var vertical: Bool? { tracker?.vertical }
  /// 本の書き方を決め直す。
  func redecide(_ pass: CaptureGate.Pass) { if self.pass == pass { tracker?.redecide() } }

  func step(at now: Date) async {
    guard !busy, let pass else { return }
    // 始めた本の窓が前に無い・本を確かめられない間は撮らない。戻ったら、そのときのコマから比べ直す
    guard isHere?() == true else {
      if isInFront?() == true { tracker?.hold() } else { lost() }
      return
    }
    busy = true
    let g = generation
    defer { if generation == g { busy = false } }
    let shot = try? await gate.shoot(pass, .whole(pxPerPt: Self.pxPerPt))
    guard self.pass == pass else { return } // 撮っている間に止めた・始め直した
    // 撮っている間に本が替わった・前から外れたコマは使わない
    let frame = isHere?() == true ? shot.flatMap(frame) : nil
    if let size = shot?.window, size != windowSize {
      if windowSize != nil { recast = false }
      windowSize = size
    }
    let events = tracker?.feed(frame, at: now) ?? []
    if frame != nil, tracker?.isFresh(at: now) != true { recast = false }
    if !events.isEmpty { onEvents?(pass, events) }
  }
}
