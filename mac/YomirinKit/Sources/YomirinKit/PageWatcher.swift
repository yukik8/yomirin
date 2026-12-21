// 計測中の本の窓を撮って、めくりと本文の枠を見つける(#75・アーキテクチャの ⑤⑥)。
// 撮るのは計測中で、本の窓が前にあるときだけ(不変条件 2)。本の窓1枚だけを、小さな灰色のコマ(1pt を 0.5px)にして
// 前のコマと比べ、捨てる(約束 11: 絵はメモリの中だけ。ファイルにもサーバにも出さない)。本文の字はここでは読まない。
//
// めくり: 本文の範囲で、はっきり変わった画素が多いコマのあと、落ち着いたコマが来たら1回(めくりの動きの途中は数えない)。
// 本文の枠: 地の色(いちばん多い明るさ)からはっきり違う画素の外枠。上下の帯(窓の題・柱・ページ表示)は外す。

import CoreGraphics
import Foundation
import ScreenCaptureKit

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

  @inline(__always) func at(_ x: Int, _ y: Int) -> UInt8 { pixels[y * width + x] }
}

/// 本文の枠(本の窓の中の pt・左上が原点)。重ねる窓の CSS の px と同じ。
public struct TextRect: Equatable, Sendable {
  public var left: CGFloat
  public var top: CGFloat
  public var right: CGFloat
  public var bottom: CGFloat
  public var vertical: Bool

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
    if let v = vertical, let r = textRect(frame, insets: insets), r.vertical != v { return false }
    return true
  }

  /// 2つのコマが同じページか(大きさが同じで、本文の所がほとんど変わっていない)。
  public static func samePage(_ a: GrayFrame?, _ b: GrayFrame, insets: BodyInsets) -> Bool {
    guard let a, a.width == b.width, a.height == b.height else { return false }
    return change(a, b, insets: insets) < TurnDetector.settled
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
    let vertical = gaps(Array(cols[x0...x1])) > gaps(Array(rowInk[y0...y1]))
    let s = f.scale
    return TextRect(left: CGFloat(x0) / s, top: CGFloat(y0) / s, right: CGFloat(x1 + 1) / s, bottom: CGFloat(y1 + 1) / s, vertical: vertical)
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

/// めくりの見分け: はっきり変わったコマのあと、落ち着いたコマが来たら1回。続けて来ても 1 秒は空ける。
public struct TurnDetector: Sendable {
  /// 本文の範囲で、これより多く変われば「動いている」
  static let moved = 0.03
  /// これより少なければ「落ち着いた」
  static let settled = 0.004
  static let minGap: TimeInterval = 1.0

  var moving = false
  var lastTurn = Date.distantPast

  public init() {}

  /// コマの変わり方を入れる。めくりが終わったら true。
  public mutating func feed(_ change: Double, at now: Date) -> Bool {
    if change >= Self.moved {
      moving = true
      return false
    }
    guard moving, change < Self.settled else { return false }
    moving = false
    guard now.timeIntervalSince(lastTurn) >= Self.minGap else { return false }
    lastTurn = now
    return true
  }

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
    /// 本のページでない画面に替わった(読み終えた画面・ページの一覧など)
    case other
  }

  static let grace: TimeInterval = 2.0

  let insets: BodyInsets
  private var prev: GrayFrame?
  /// 最後に読ませたページのコマ(前から外れて戻ったときに、同じページを読み直さない)
  private var pageFrame: GrayFrame?
  /// この本の書き方(縦書きか)と地の明るさ。最初のページで決める
  private var vertical: Bool?
  private var background: Int?
  /// 地の明るさの違う画面が続いた回数と、その明るさ(続けば、本人が地の色を替えたとみなす)
  private var odd: (background: Int, count: Int)?
  private var detector = TurnDetector()
  /// いまの本文の枠(まだ測っていなければ nil)
  public private(set) var rect: TextRect?
  /// 比べ直した時刻と、まだ2枚続けて同じコマが来ていないか
  private var since: Date?
  private var unsettled = false

  public init(insets: BodyInsets) {
    self.insets = insets
  }

  /// 本の窓が前に無くなった。戻ったら、そのときのコマから比べ直す
  public mutating func lost() {
    prev = nil
    detector.reset()
  }

  public mutating func feed(_ frame: GrayFrame?, at now: Date) -> [Event] {
    guard let frame else {
      lost()
      return []
    }
    defer { prev = frame }
    guard let p = prev, p.width == frame.width, p.height == frame.height else {
      detector.reset()
      since = now
      unsettled = true
      return []
    }
    let moved = PageFrames.change(p, frame, insets: insets)
    if unsettled {
      guard moved < TurnDetector.settled else { return [] }
      unsettled = false
      return accept(frame, turn: false)
    }
    guard detector.feed(moved, at: now) else { return [] }
    if let s = since, now.timeIntervalSince(s) < Self.grace { return accept(frame, turn: false) }
    return accept(frame, turn: true)
  }

  /// 落ち着いたコマを受ける。新しいページなら枠と(めくりなら)めくりとページを、ページでない画面に替わったなら other を返す
  private mutating func accept(_ frame: GrayFrame, turn: Bool) -> [Event] {
    guard isPage(frame) else {
      // 読書アプリの一覧や読み終えた画面に替わった(そこから同じページに戻ったのは数えない)
      return turn && !PageFrames.samePage(pageFrame, frame, insets: insets) ? [.other] : []
    }
    var out: [Event] = []
    if let r = PageFrames.textRect(frame, insets: insets) {
      // 枠はめくるたびに少し替わる(字の少ないページ)。知らせるのは大きく替わったときだけ
      if !r.near(rect) { out.append(.text(r)) }
      rect = r
    }
    if turn { out.append(.turn) }
    if vertical == nil, let r = rect { vertical = r.vertical }
    if background == nil { background = PageReader.background(frame) }
    pageFrame = frame
    if let r = rect { out.append(.page(r)) }
    return out
  }

  /// 落ち着いたコマが新しいページか(PageFrames.isPage)。地の明るさの違う画面が3回続いたら、地の色を替えたとみなして受ける。
  private mutating func isPage(_ frame: GrayFrame) -> Bool {
    let bg = PageReader.background(frame)
    if let usual = background, abs(bg - usual) > PageFrames.backgroundShift {
      if let o = odd, abs(o.background - bg) <= 10 { odd = (bg, o.count + 1) } else { odd = (bg, 1) }
      if let o = odd, o.count >= 3 {
        background = bg
        odd = nil
      }
    } else {
      odd = nil
    }
    return PageFrames.isPage(frame, insets: insets, vertical: vertical, background: background, last: pageFrame)
  }
}

/// 計測中の本の窓を撮り続けて、めくりと本文の枠を知らせる。
@MainActor
public final class PageWatcher {
  /// めくった(本の窓 id)。本文の枠が変われば先に onText が来る
  public var onTurn: ((Int) -> Void)?
  /// 本文の枠が変わった(初めのコマ・窓の大きさが変わった・めくった)
  public var onText: ((Int, TextRect) -> Void)?
  /// 新しいページが落ち着いた(初めのコマ・めくった後)。本文を読むのはここから(PageReader)
  public var onPage: ((Int, TextRect) -> Void)?
  /// 本のページでない画面に替わった(読み終えた画面・ページの一覧など)。読了フィナーレの合図に使う
  public var onOther: ((Int) -> Void)?

  /// 撮る間隔(秒)。めくりの動きを挟んで「変わった → 落ち着いた」を見るので、めくりから 1 秒以内に知らせる
  static let interval: TimeInterval = 0.4
  /// 1pt を何 px で撮るか(字の外枠とめくりが分かれば足りる)
  static let pxPerPt: CGFloat = 0.5

  private var timer: Timer?
  private var windowID: Int?
  private var isFront: (() -> Bool)?
  private var tracker: PageTracker?
  private var busy = false

  public init() {}

  public var watching: Int? { windowID }
  /// いまの本文の枠(まだ測っていなければ nil)
  public var text: TextRect? { tracker?.rect }

  public func start(windowID: Int, insets: BodyInsets, isFront: @escaping () -> Bool) {
    stop()
    self.windowID = windowID
    self.isFront = isFront
    tracker = PageTracker(insets: insets)
    timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.step() }
    }
  }

  public func stop() {
    timer?.invalidate()
    timer = nil
    windowID = nil
    isFront = nil
    tracker = nil
  }

  private func step() {
    guard !busy, let id = windowID else { return }
    // 本の窓が前に無い間は撮らない。戻ったら、そのときのコマから比べ直す
    guard isFront?() == true else {
      tracker?.lost()
      return
    }
    busy = true
    Task { [weak self] in
      let frame = try? await Self.grab(windowID: id)
      guard let self else { return }
      self.busy = false
      guard self.windowID == id else { return } // 撮っている間に止めた
      self.take(frame, id: id)
    }
  }

  private func take(_ frame: GrayFrame?, id: Int) {
    let events = tracker?.feed(frame, at: Date()) ?? []
    if !events.isEmpty, !events.contains(.turn), !events.contains(.other) { AppModel.debug("コマ: ページを受けた(めくりではない)") }
    for e in events {
      switch e {
      case .text(let r): onText?(id, r)
      case .turn: onTurn?(id)
      case .page(let r): onPage?(id, r)
      case .other: onOther?(id)
      }
    }
  }

  /// 本の窓1枚だけを、小さく撮る(カーソルなし・ほかの窓は写らない)。
  static func grab(windowID: Int) async throws -> GrayFrame? {
    let window = try await BookBands.shareable(windowID: windowID)
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    config.width = max(1, Int(window.frame.width * pxPerPt))
    config.height = max(1, Int(window.frame.height * pxPerPt))
    config.showsCursor = false
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    return PageFrames.gray(image, scale: pxPerPt)
  }
}
