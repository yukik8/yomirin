// 窓の題に書名を出さない本のアプリ(Kindle。窓の題はいつも「Kindle」)で、本を開いているか・書名は何かを、
// 窓の上と下の細い帯だけを撮って、端末の中の文字認識(Vision)で読む(#74)。
// 撮るのは、本人が「読む」を押してから計測が終わるまでだけ(CaptureGate)。撮った絵と読んだ文字は、その場で捨てる
// (残すのは本の窓かどうかと書名だけ。帯にかかった本文の切れ端は使わない)。
//
// 本の窓の形(2026-12-20 に Kindle for Mac で見たもの。1111×875pt の窓):
//   - 上: 窓の題「Kindle」(上から 9pt)。その下の真ん中に柱の書名(上から 61pt・字の高さ 11.5pt)。本文は 103pt から
//   - 下: 左に「23ページ中の3ページ目」、右に「7%」(下から 35pt・字の高さ 11.5pt。柱と同じ小さい字)
// 見分け方: 下の帯にページか位置か % があれば本の窓。書名は、上の帯で窓の真ん中にあり、下の帯と同じ小さい字の行のうち、
// いちばん上のもの(本文の字は大きく、窓の題は「Kindle」なので外れる)。

import CoreGraphics
import Foundation
import Vision

public enum BookBands {
  /// 読んだ1行(窓の座標・pt・左上が原点)。
  public struct Line: Equatable, Sendable {
    public var text: String
    public var box: CGRect
    public init(_ text: String, _ box: CGRect) {
      self.text = text
      self.box = box
    }
  }

  public struct Info: Equatable, Sendable {
    /// 下の帯にページ・位置・% があった(本を開いている)
    public var isBook = false
    public var title: String?
    public var page: Int?
    public var total: Int?
    public var percent: Int?
    /// ページや % の字の高さ(pt)。柱の書名も同じ小さい字
    public var chromeHeight: CGFloat?
  }

  /// 撮る帯の高さ(pt)。上は窓の題と柱、下はページと %(本文の下の端にかからない高さ)。
  static let topHeight: CGFloat = 120
  /// 柱(書名)が出る帯の下の端(pt)。ここより下は本文(ReadingApps の本文の上の余白と同じ)
  static let headerBottom: CGFloat = 90
  static let bottomHeight: CGFloat = 50

  /// 絵の中の文字を読む(テストでは作りものに替える)。
  public typealias Recognize = @MainActor (_ image: CGImage, _ rect: CGRect) async throws -> [Line]

  /// 計測中の本の窓の帯を読む。撮るのは必ず入口(CaptureGate)から。文字認識は重い(帯1本で 0.2 秒ほど)ので、
  /// 始めた本だと確かめられたときの柱の絵を1組だけ覚え、柱が同じ絵の間は、その書名のままとする(ページをめくっても柱の絵は
  /// 替わらない)。読めなかった・違う・似ているだけの結果は覚えず、次に見たときに必ず読み直す。計測が終わったら forget で捨てる。
  @MainActor
  public final class Reader {
    private let gate: CaptureGate
    private let recognize: Recognize
    /// 帯1本の文字認識を待つ長さ(ふつうは 0.2 秒ほど。初めの1回は読み込みで遅い)
    var limit: Duration = .seconds(10)
    private var known: (pass: CaptureGate.Pass, size: CGSize, top: Data, bottom: Data, info: Info)?

    public init(gate: CaptureGate, recognize: @escaping Recognize = { try await BookBands.lines(in: $0, rect: $1) }) {
      self.gate = gate
      self.recognize = recognize
    }

    public func forget() { known = nil }

    /// 下の帯で本の窓かを、上の帯で書名を読む。書名は毎回確かめる(同じ窓で本が替わったのを見落とさない)。
    /// book は始めた本の書名。nil なら、ここで読めた書名が始めた本になる(「読む」を押したとき)。
    public func read(_ pass: CaptureGate.Pass, book: String? = nil) async throws -> Info {
      let bottom = try await gate.shoot(pass, .bottom(bottomHeight))
      let top = try await gate.shoot(pass, .top(topHeight))
      return try await read(pass, top: top, bottom: bottom, book: book)
    }

    /// 窓全体を撮った1枚から読む。本文と書名が同じ瞬間の絵なので、「この本文はこの本のもの」と言える。
    func read(_ pass: CaptureGate.Pass, whole: Shot, book: String?) async throws -> Info {
      guard let top = whole.crop(.top(topHeight)), let bottom = whole.crop(.bottom(bottomHeight)) else { return Info() }
      return try await read(pass, top: top, bottom: bottom, book: book)
    }

    private func seen(_ band: Shot) async throws -> [Line] {
      let recognize = self.recognize, image = band.enlarged().image
      return try await within(limit) { try await recognize(image, band.rect) }
    }

    func read(_ pass: CaptureGate.Pass, top: Shot, bottom: Shot, book: String?) async throws -> Info {
      let size = bottom.window
      let tp = BookBands.pixels(top.image, rows: Int(headerBottom * top.scale)), bp = BookBands.pixels(bottom.image)
      let same = known.flatMap { $0.pass == pass && $0.size == size && $0.top == tp ? $0 : nil }
      if let same, same.bottom == bp { return same.info }
      var info = parse(top: [], bottom: try await seen(bottom), width: size.width)
      if info.isBook {
        if let same {
          info.title = same.info.title
        } else {
          let lines = try await seen(top)
          info.title = parse(top: lines, bottom: [], width: size.width, chromeHeight: info.chromeHeight).title
        }
      }
      // 読んでいる間に終わっていたら、何も残さず、結果も渡さない
      guard gate.isOpen(pass) else { throw CaptureGate.Refused.closed }
      if info.isBook, let t = info.title, book.map({ BookIdentity.sameBook($0, t) }) ?? true { known = (pass, size, tp, bp, info) }
      return info
    }
  }

  /// 絵の上から rows 行の画素(比べるためだけ)。
  static func pixels(_ image: CGImage, rows: Int? = nil) -> Data {
    let w = image.width, h = min(image.height, max(1, rows ?? image.height))
    var out = Data(count: w * h * 4)
    out.withUnsafeMutableBytes { buf in
      guard let ctx = CGContext(
        data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return }
      ctx.draw(image, in: CGRect(x: 0, y: h - image.height, width: w, height: image.height))
    }
    return out
  }

  /// 帯の行から、本の窓か・書名・ページを取り出す。
  public static func parse(top: [Line], bottom: [Line], width: CGFloat, chromeHeight: CGFloat? = nil) -> Info {
    var info = Info()
    var chrome: [CGFloat] = [] // ページや % の行の字の高さ(柱も同じ小さい字)
    for line in bottom {
      var hit = false
      if let m = line.text.firstMatch(of: /(\d+)\s*ページ中の\s*(\d+)\s*ページ目/) {
        info.total = Int(m.1)
        info.page = Int(m.2)
        hit = true
      } else if let m = line.text.firstMatch(of: /(?i)page\s*(\d+)\s*of\s*(\d+)/) {
        info.page = Int(m.1)
        info.total = Int(m.2)
        hit = true
      } else if line.text.contains(/位置\s*No|(?i)\blocation\s*\d|(?i)\bloc\s*\d|残り|(?i)\bleft in\b/) {
        hit = true
      }
      if let m = line.text.firstMatch(of: /^\s*(\d{1,3})\s*%\s*$/), let p = Int(m.1), p <= 100 {
        info.percent = p
        hit = true
      }
      if hit { chrome.append(line.box.height) }
    }
    info.isBook = !chrome.isEmpty
    if info.isBook { info.chromeHeight = chrome.reduce(0, +) / CGFloat(chrome.count) }
    guard let h = info.chromeHeight ?? chromeHeight else { return info }
    // 書名(柱)は、本文より上の帯(headerBottom まで)の真ん中の行。字はページの行より少し大きいことがある
    // (字の大きさの設定で 1.2〜1.5 倍)。大きすぎる行(章の見出し)と小さすぎる行(ふりがな)は外す
    info.title = top
      .filter { line in
        let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.lowercased() != "kindle"
          && abs(line.box.midX - width / 2) <= width * 0.06
          && line.box.maxY <= headerBottom
          && line.box.height >= h * 0.7 && line.box.height <= h * 2
      }
      .min { $0.box.minY < $1.box.minY }
      .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    return info
  }

  /// 2つの書名が読み違いの範囲か(正規化して、編集距離が長いほうの 1/4 以下)。
  public static func similar(_ a: String, _ b: String) -> Bool {
    let x = Array(ReadingApps.normalize(a)), y = Array(ReadingApps.normalize(b))
    if x == y { return true }
    guard !x.isEmpty, !y.isEmpty else { return false }
    var row = Array(0...y.count)
    for i in 1...x.count {
      var prev = row[0]
      row[0] = i
      for j in 1...y.count {
        let cur = row[j]
        row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1))
        prev = cur
      }
    }
    return row[y.count] * 4 <= max(x.count, y.count)
  }

  /// 帯の絵の中の文字の行(窓の座標に直す)。
  public static func lines(in image: CGImage, rect: CGRect) async throws -> [Line] {
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = [Locale.Language(identifier: "ja-JP"), Locale.Language(identifier: "en-US")]
    request.usesLanguageCorrection = false
    let observations = try await request.perform(on: image, orientation: nil)
    return observations.compactMap { o in
      guard let text = o.topCandidates(1).first?.string else { return nil }
      let b = o.boundingBox // 0〜1・左下が原点
      let box = CGRect(
        x: rect.minX + b.origin.x * rect.width,
        y: rect.minY + (1 - b.origin.y - b.height) * rect.height,
        width: b.width * rect.width,
        height: b.height * rect.height
      )
      return Line(text, box)
    }
  }
}
