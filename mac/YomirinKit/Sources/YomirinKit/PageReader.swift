// めくったあとのページの本文を読む(#75・アーキテクチャの ⑦⑧⑨)。読み方は #68 で決めたもの(tools/ocr-bench の bench.py のやり方を移した。違う所は tools/ocr-bench/README.md):
//   1. 本の窓を撮った1枚から、本文の枠だけを切り出す(撮るのは CaptureGate・渡すのは PageFlow)
//   2. 縦書きなら列を見つける: 縦の筋ごとに字の画素を数え、山を列にする。細い山は、字の少ない短い列か、ふりがな
//      (ふりがなは列の右脇、短い列は太い列から列の間隔の整数倍の所)。ふりがなは地の色で塗りつぶす
//   3. Vision の文書読み取り(RecognizeDocumentsRequest)で読み、縦長の行を中心の入る列に振り分ける。
//      行の無い列(読み落とし)は、隣り合うまとまりごとに切り出して読み直す
//   4. 列を読む順(右から左)に並べて返す。横書きは文書読み取りの段落と行の順のまま
// 撮るのは計測中だけ(不変条件 2)。絵はメモリの中だけで、読んだ字は本の上の絵へ渡すだけ(約束 11・不変条件 7)。

import CoreGraphics
import Foundation
import Vision

/// 読んだ1列(縦書き)か1行(横書き)。箱は本の窓の中の pt(左上が原点)。
public struct ReadLine: Equatable, Sendable {
  public var text: String
  public var box: CGRect
  /// 段落の番号(横書きは文書読み取りの段落、EPUB は組まれた段落)。撮った縦書きと PDF の縦書きは nil(段落は字下げで分ける・本の上の絵で)
  public var paragraph: Int?

  public init(text: String, box: CGRect, paragraph: Int? = nil) {
    self.text = text
    self.box = box
    self.paragraph = paragraph
  }
}

public struct ReadPage: Sendable {
  public var vertical: Bool
  /// 読む順
  public var lines: [ReadLine]
  /// 列の数・ふりがなの山の数・どの列にも入らなかった行・読み直しで戻った列(確かめ用。字は入れない)
  public var columns = 0
  public var ruby = 0
  public var missed = 0
  public var reread = 0
  public var ms = 0

  /// 本の上の絵へ渡す形。
  public var dict: [String: Any] {
    [
      "vertical": vertical,
      "lines": lines.map { l -> [String: Any] in
        var d: [String: Any] = ["t": l.text, "l": Double(l.box.minX), "top": Double(l.box.minY), "r": Double(l.box.maxX), "b": Double(l.box.maxY)]
        if let p = l.paragraph { d["p"] = p }
        return d
      },
      "ms": ms,
    ]
  }
}

public enum PageReader {
  // 下の値は bench.py・Android の PageColumns.kt と同じ。割合は、stuckGap だけが列どうしの隙間に、ほかは列の幅の中央値に対するもの
  static let minPixels = 3 // 縦の筋に字の画素がこれより多ければ、字のある筋
  static let sureMin = 0.7 // これより太い山は列
  static let colMax = 1.8 // これ以上の幅の山は挿絵など(列にしない)
  static let shortMin = 0.4 // 細い山のうち、これ以上の幅にまとまるものは短い列
  static let rubySide = 0.8 // ふりがなが収まる、列の右脇の幅
  static let stuckGap = 0.7 // 列との隙間がこれ未満なら、右脇に貼りついている
  static let cell = 0.6 // 升の幅(中心から左右)
  static let join = 0.3 // 升に入らない細い山どうしを、1つの短い列の破片とみなす間
  /// 字とみなす明るさの差(地の色から)。bench.py とは決め方が違う(あちらは地の色との差でなく、明るさそのもので見る)
  static let inkLevel = 60

  public struct Columns: Equatable, Sendable {
    public var cols: [Range<Int>]
    public var ruby: [Range<Int>]
    public var median: Double
    public var pitch: Double
  }

  /// 字のある縦の筋のまとまり(px)。
  static func bands(_ f: GrayFrame, background bg: Int) -> [Range<Int>] {
    var on = [Bool](repeating: false, count: f.width)
    for x in 0..<f.width {
      var n = 0
      for y in 0..<f.height where abs(Int(f.at(x, y)) - bg) > inkLevel {
        n += 1
        if n > minPixels { break }
      }
      on[x] = n > minPixels
    }
    var out: [Range<Int>] = []
    var x = 0
    while x < f.width {
      if on[x] {
        let s = x
        while x < f.width && on[x] { x += 1 }
        out.append(s..<x)
      }
      x += 1
    }
    return out
  }

  /// 山を、列とふりがなに分ける(bench.py の columns・Android の PageColumns.kt と同じ決まり)。細い山は、字の少ない短い列か、ふりがなか、
  /// 短い列の字が割れた破片(「い」の左右の線など)で、幅だけでは分けられないので、位置で分ける。ふりがなは、いつも自分の列の右脇にある。
  /// 短い列は、太い列から列の間隔の整数倍の所(升)にある:
  ///   - 太い列の升の中は、その列の字の一部。何もしない
  ///   - 太い列の右脇に貼りついた山と、その続きは、ふりがな(行間が狭いと、ふりがなが隣の升に入るので、升より先に見る)
  ///   - 隣から先の升の中は、短い列の字か破片。升ごとにまとめ、ある程度の幅があれば短い列
  ///   - 升の外で、太い列か見つけた短い列の右脇に収まるものは、ふりがな
  ///   - 残りは、近いものどうしをまとめ、幅で短い列か、捨てる(塗らない)かを決める
  public static func columns(_ bands: [Range<Int>]) -> Columns {
    let widths = bands.map(\.count).filter { $0 > 10 }
    guard !widths.isEmpty else { return Columns(cols: [], ruby: [], median: 0, pitch: 0) }
    let med = median(widths.map(Double.init))
    let sure = bands.filter { Double($0.count) > med * sureMin && Double($0.count) < med * colMax }
    func center(_ b: Range<Int>) -> Double { Double(b.lowerBound + b.upperBound) / 2 }
    let centers = sure.map(center).sorted()
    let pitch = centers.count > 1 ? median(zip(centers.dropFirst(), centers).map { $0 - $1 }) : med
    func beside(_ col: Range<Int>, _ b: Range<Int>) -> Bool {
      b.lowerBound >= col.upperBound && Double(b.upperBound) <= Double(col.upperBound) + med * rubySide
    }
    var stuck: Set<Range<Int>> = [] // 太い列の右脇に貼りついた山と、その続き
    for s in sure {
      let side = bands.filter { beside(s, $0) }
      if let first = side.map(\.lowerBound).min(), Double(first - s.upperBound) < (pitch - med) * stuckGap { stuck.formUnion(side) }
    }
    var ruby: [Range<Int>] = [], rest: [Range<Int>] = []
    var cells: [(slot: Double, band: Range<Int>)] = [] // 升の中心と、その中の山
    for b in bands where Double(b.count) <= med * sureMin {
      let c = center(b), near = centers.min { abs(c - $0) < abs(c - $1) }
      // ちょうど半分は偶数へ(bench.py の round と同じ)
      let k = near.map { centers.count > 1 ? ((c - $0) / pitch).rounded(.toNearestOrEven) : 0 } ?? 0
      // 左の列に貼りついた続きは、右の列の升に入っていてもふりがな
      if let near, k != 0 || c < near, stuck.contains(b) {
        ruby.append(b)
      } else if let near, abs(c - near - k * pitch) < med * cell {
        if k != 0 { cells.append((near + k * pitch, b)) }
      } else if sure.contains(where: { beside($0, b) }) {
        ruby.append(b)
      } else {
        rest.append(b)
      }
    }
    func order(_ a: Range<Int>, _ b: Range<Int>) -> Bool { (a.lowerBound, a.upperBound) < (b.lowerBound, b.upperBound) }
    func isShort(_ b: Range<Int>) -> Bool { Double(b.count) >= med * shortMin && Double(b.count) < med * colMax }

    var groups: [(slot: Double, parts: [Range<Int>])] = []
    for (slot, b) in cells.sorted(by: { ($0.slot, $0.band.lowerBound, $0.band.upperBound) < ($1.slot, $1.band.lowerBound, $1.band.upperBound) }) {
      if let last = groups.last, slot - last.slot < pitch / 2 { groups[groups.count - 1].parts.append(b) } else { groups.append((slot, [b])) }
    }
    var short: [Range<Int>] = [], loose: [Range<Int>] = [] // 升で見つけた短い列 / 升だけでは短い列にならなかった山
    for (_, parts) in groups {
      let whole = parts.map(\.lowerBound).min()!..<parts.map(\.upperBound).max()!
      if isShort(whole) { short.append(whole) } else { loose += parts }
    }
    for b in rest {
      if short.contains(where: { beside($0, b) }) { ruby.append(b) } else { loose.append(b) }
    }
    var merged: [Range<Int>] = []
    for b in loose.sorted(by: order) {
      if let last = merged.last, Double(b.lowerBound - last.upperBound) < med * join {
        merged[merged.count - 1] = last.lowerBound..<b.upperBound
      } else {
        merged.append(b)
      }
    }
    let cols = (sure + short + merged.filter(isShort)).sorted(by: order)
    return Columns(cols: cols, ruby: ruby.sorted(by: order), median: med, pitch: pitch)
  }

  static func median(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    guard !s.isEmpty else { return 0 }
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
  }

  /// 地の色(いちばん多い明るさ)。
  static func background(_ f: GrayFrame) -> Int {
    var hist = [Int](repeating: 0, count: 256)
    for p in f.pixels { hist[Int(p)] += 1 }
    return hist.indices.max { hist[$0] < hist[$1] } ?? 255
  }

  /// 文書読み取りの行(px・左上が原点)。
  struct Seen {
    var text: String
    var box: CGRect
    var paragraph: Int
  }

  /// 縦長の行を、中心の入る列に振り分ける。どの列にも入らなかった縦長の行の数も返す。
  static func assign(_ lines: [Seen], to cols: [Range<Int>], median med: Double) -> (got: [[Seen]], missed: Int) {
    let pad = 0.25 * med
    var got = [[Seen]](repeating: [], count: cols.count)
    var missed = 0
    for l in lines where l.box.height > l.box.width {
      let cx = Double(l.box.midX)
      if let i = cols.firstIndex(where: { Double($0.lowerBound) - pad <= cx && cx <= Double($0.upperBound) + pad }) {
        got[i].append(l)
      } else {
        missed += 1
      }
    }
    return (got, missed)
  }

  /// 窓全体を撮った1枚から、本文の枠だけを切り出して読む(1倍の画面の絵は広げてから)。
  public static func read(_ shot: Shot, text: TextRect) async throws -> ReadPage {
    guard let part = body(shot, text: text) else { return ReadPage(vertical: text.vertical, lines: []) }
    return try await read(image: part.image, scale: part.scale, vertical: text.vertical, origin: part.rect.origin)
  }

  /// 読む絵: 本文の枠を 12pt 広めに切り出し、粗ければ広げたもの。
  static func body(_ shot: Shot, text: TextRect) -> Shot? {
    let pad: CGFloat = 12
    let w: CGFloat = text.right - text.left + pad * 2
    let h: CGFloat = text.bottom - text.top + pad * 2
    return shot.crop(CGRect(x: text.left - pad, y: text.top - pad, width: w, height: h))?.enlarged()
  }

  /// 本文の枠を撮った絵を読む(撮る所と、録ったコマを流す道具で同じ)。箱は origin を足した pt。
  public static func read(image: CGImage, scale: CGFloat, vertical: Bool, origin: CGPoint = .zero) async throws -> ReadPage {
    let t0 = Date()
    guard var frame = PageFrames.gray(image, scale: scale) else { return ReadPage(vertical: vertical, lines: []) }
    var page = vertical ? try await readVertical(&frame) : try await readHorizontal(frame)
    page.lines = page.lines.map { l in
      var l = l
      l.box = CGRect(x: origin.x + l.box.minX / scale, y: origin.y + l.box.minY / scale, width: l.box.width / scale, height: l.box.height / scale)
      return l
    }
    page.ms = Int(Date().timeIntervalSince(t0) * 1000)
    return page
  }

  /// 縦書き: 列を見つけ、ふりがなを塗り、読んで列に振り分け、読み落とした列を読み直す。
  static func readVertical(_ frame: inout GrayFrame) async throws -> ReadPage {
    let bg = background(frame)
    let c = columns(bands(frame, background: bg))
    // ふりがなを地の色で塗る(左右に 1px 広げる)
    var px = frame.pixels
    for r in c.ruby {
      for x in max(0, r.lowerBound - 1)..<min(frame.width, r.upperBound + 1) {
        for y in 0..<frame.height { px[y * frame.width + x] = UInt8(bg) }
      }
    }
    frame = GrayFrame(width: frame.width, height: frame.height, pixels: px, scale: frame.scale)
    guard let image = cgImage(frame) else { return ReadPage(vertical: true, lines: []) }
    var (got, missed) = assign(try await documentLines(image, crop: nil, japanese: true), to: c.cols, median: c.median)
    // 行の無い列を、隣り合うまとまりごとに切り出して読み直す
    let empty = got.indices.filter { got[$0].isEmpty }
    var groups: [[Int]] = []
    for i in empty {
      if let last = groups.last?.last, Double(c.cols[i].lowerBound - c.cols[last].upperBound) < c.pitch * 1.6 {
        groups[groups.count - 1].append(i)
      } else {
        groups.append([i])
      }
    }
    var reread = 0
    for g in groups {
      let x0 = max(0, c.cols[g.first!].lowerBound - Int(c.median * 0.5))
      let x1 = min(frame.width, c.cols[g.last!].upperBound + Int(c.median * 0.5))
      let crop = CGRect(x: x0, y: 0, width: x1 - x0, height: frame.height)
      guard let part = image.cropping(to: crop) else { continue }
      let lines = try await documentLines(part, crop: crop, japanese: true)
      let again = assign(lines, to: c.cols, median: c.median).got
      for i in g where !again[i].isEmpty {
        got[i] = again[i]
        reread += 1
      }
    }
    // 右から左。列の中は上から下
    var out: [ReadLine] = []
    for i in got.indices.sorted(by: { c.cols[$0].lowerBound > c.cols[$1].lowerBound }) where !got[i].isEmpty {
      let ls = got[i].sorted { $0.box.minY < $1.box.minY }
      let top = ls.map(\.box.minY).min()!, bottom = ls.map(\.box.maxY).max()!
      let col = c.cols[i]
      out.append(ReadLine(
        text: ls.map(\.text).joined(),
        box: CGRect(x: CGFloat(col.lowerBound), y: top, width: CGFloat(col.count), height: bottom - top)
      ))
    }
    return ReadPage(vertical: true, lines: out, columns: c.cols.count, ruby: c.ruby.count, missed: missed, reread: reread)
  }

  /// 横書き: 文書読み取りの段落と行の順のまま。
  static func readHorizontal(_ frame: GrayFrame) async throws -> ReadPage {
    guard let image = cgImage(frame) else { return ReadPage(vertical: false, lines: []) }
    let lines = try await documentLines(image, crop: nil, japanese: false)
    return ReadPage(vertical: false, lines: lines.map { ReadLine(text: $0.text, box: $0.box, paragraph: $0.paragraph) })
  }

  /// 文書読み取りの行。箱は切り出し前の絵の px(左上が原点)。
  static func documentLines(_ image: CGImage, crop: CGRect?, japanese: Bool) async throws -> [Seen] {
    var req = RecognizeDocumentsRequest()
    if japanese {
      req.textRecognitionOptions.recognitionLanguages = [Locale.Language(identifier: "ja-JP")]
      req.textRecognitionOptions.automaticallyDetectLanguage = false
    }
    let docs = try await TextRecognition.shared.run { [req] in try await req.perform(on: image) }
    let W = CGFloat(image.width), H = CGFloat(image.height)
    let ox = crop?.minX ?? 0, oy = crop?.minY ?? 0
    var out: [Seen] = []
    var p = 0
    for d in docs {
      for para in d.document.paragraphs {
        for l in para.lines {
          let b = l.boundingBox
          let box = CGRect(x: ox + b.origin.x * W, y: oy + (1 - b.origin.y - b.height) * H, width: b.width * W, height: b.height * H)
          out.append(Seen(text: l.topCandidates(1).first?.string ?? "", box: box, paragraph: p))
        }
        p += 1
      }
    }
    return out
  }

  static func cgImage(_ f: GrayFrame) -> CGImage? {
    let data = Data(f.pixels) as CFData
    guard let provider = CGDataProvider(data: data) else { return nil }
    return CGImage(
      width: f.width, height: f.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: f.width,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )
  }
}
