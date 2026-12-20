// 窓の題に書名を出さない本のアプリ(Kindle。窓の題はいつも「Kindle」)で、本を開いているか・書名は何かを、
// 窓の上と下の細い帯だけを撮って、端末の中の文字認識(Vision)で読む(#74)。撮った絵と読んだ文字は、その場で捨てる
// (残すのは本の窓かどうかと書名だけ。帯にかかった本文の切れ端は使わない)。
//
// 本の窓の形(2026-12-20 に Kindle for Mac で見たもの。1111×875pt の窓):
//   - 上: 窓の題「Kindle」(上から 9pt)。その下の真ん中に柱の書名(上から 61pt・字の高さ 11.5pt)。本文は 103pt から
//   - 下: 左に「23ページ中の3ページ目」、右に「7%」(下から 35pt・字の高さ 11.5pt。柱と同じ小さい字)
// 見分け方: 下の帯にページか位置か % があれば本の窓。書名は、上の帯で窓の真ん中にあり、下の帯と同じ小さい字の行のうち、
// いちばん上のもの(本文の字は大きく、窓の題は「Kindle」なので外れる)。

import CoreGraphics
import Foundation
import ScreenCaptureKit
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

  /// 本の窓を見るたびに読む。文字認識は重い(帯1本で 0.2 秒ほど)ので、下の帯の絵が前と同じ(ページも画面も
  /// 替わっていない)なら読み直さない。撮るのは軽い(0.03 秒ほど)。
  @MainActor
  public final class Reader {
    private var last: (windowID: Int, size: CGSize, pixels: Data, info: Info)?

    public init() {}

    /// 下の帯で本の窓かを見て、本なら withTitle のとき上の帯から書名も読む。
    public func read(windowID: Int, withTitle: Bool) async throws -> Info {
      let window = try await shareable(windowID: windowID)
      let size = window.frame.size
      let bottomRect = CGRect(x: 0, y: max(0, size.height - bottomHeight), width: size.width, height: min(bottomHeight, size.height))
      let image = try await capture(window, rect: bottomRect)
      let pixels = image.dataProvider?.data as Data? ?? Data()
      if let last, last.windowID == windowID, last.size == size, last.pixels == pixels,
         !withTitle || !last.info.isBook || last.info.title != nil {
        return last.info
      }
      var info = parse(top: [], bottom: try await lines(in: image, rect: bottomRect), width: size.width)
      if withTitle, info.isBook {
        let topRect = CGRect(x: 0, y: 0, width: size.width, height: min(topHeight, size.height))
        let top = try await lines(in: try await capture(window, rect: topRect), rect: topRect)
        info.title = parse(top: top, bottom: [], width: size.width, chromeHeight: info.chromeHeight).title
      }
      last = (windowID, size, pixels, info)
      return info
    }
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

  /// 1つの窓について、帯を読んだ結果から「いまの本の書名」を決める。字の読み違いと、帯が一時的に読めないのをならす。
  public struct Tracker: Sendable {
    public private(set) var windowID: Int?
    public private(set) var title: String?
    public private(set) var misses = 0
    /// 本ではないと続けて読めたら、本を離れたとみなす回数(2 秒ごとに読むので 6 秒ほど)
    static let missesToLeave = 3

    public init() {}

    /// 次に読むとき、書名も読むか(知らない窓・書名がまだ無い・本の形が崩れたあと)。
    public func wantsTitle(windowID: Int) -> Bool { self.windowID != windowID || title == nil || misses > 0 }

    /// 読んだ結果を入れる(info が nil は撮れなかった)。
    public mutating func update(windowID: Int, info: Info?) {
      if self.windowID != windowID {
        self.windowID = windowID
        title = nil
        misses = 0
      }
      guard let info, info.isBook else {
        misses += 1
        if misses >= Self.missesToLeave { title = nil }
        return
      }
      misses = 0
      // 同じ本の読み違い(数字の違い程度)なら前の書名のまま。大きく違えば別の本を開いた
      if let t = info.title, !(title.map { BookBands.similar($0, t) } ?? false) { title = t }
    }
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
  static func lines(in image: CGImage, rect: CGRect) async throws -> [Line] {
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

  public struct NotFound: Error, CustomStringConvertible {
    public var description: String { "本の窓を撮れない(画面収録の許可が要る)" }
  }

  static func shareable(windowID: Int) async throws -> SCWindow {
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard let window = content.windows.first(where: { Int($0.windowID) == windowID }) else { throw NotFound() }
    return window
  }

  /// 本の窓のうち、rect(窓の中の pt)だけを撮る。ほかの窓は写らない。
  static func capture(_ window: SCWindow, rect: CGRect) async throws -> CGImage {
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    let scale = CGFloat(filter.pointPixelScale)
    config.sourceRect = rect
    config.width = Int(rect.width * scale)
    config.height = Int(rect.height * scale)
    config.showsCursor = false
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
  }
}
