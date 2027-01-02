// 前の窓が本か、本なら書名は何かを見分ける(#74・アーキテクチャの ①②)。見るのは本のアプリの窓だけで、
// ほかのアプリの名前と題はここで捨てる(核には渡さない)。
//
// 窓の題の形(2026-12-15 に手元で見たもの。本を開いた窓は段の終わりに本物で確かめる):
//   - Chrome: いま開いているタブの題がそのまま窓の題。Play ブックスは「書名 - Google Play ブックス」
//   - プレビュー: ファイル名
//   - Apple Books: ライブラリの窓の題は左の欄の名前(「検索」など)。本の窓は書名(と見込む)
//   - Kindle(com.amazon.Lassen): 本を開いても窓の題は「Kindle」のまま(2026-12-20 に本物で確かめた)。
//     本の窓かどうかと書名は、窓の上と下の帯を読んで見分ける(BookBands)

import CoreGraphics
import Foundation

/// 本のアプリ。site は核の session.site と記録に入る決まった語(Play ブックスは拡張と同じ play_books)。
public struct ReadingApp: Sendable, Equatable {
  public let site: String
  public let bundleIDs: Set<String>
  /// 窓の題から書名を切り出す。本の窓でなければ nil。
  let parse: @Sendable (String) -> String?

  /// 窓の題に書名が出ないので、窓の帯を読んで見分ける(Kindle)。
  public var readsBands: Bool { site == "kindle" }

  /// 本文を探すときに外す、窓の上と下の帯(pt)。Kindle は窓の題・柱(上から 61〜73pt)とページ表示(下から 24〜35pt)、
  /// Chrome は題とタブとアドレスの欄、ほかは窓の題と道具の帯。
  public var bodyInsets: BodyInsets {
    switch site {
    case "kindle": BodyInsets(top: 90, bottom: 50)
    case "play_books": BodyInsets(top: 90, bottom: 0)
    default: BodyInsets(top: 52, bottom: 0)
    }
  }

  public static func == (a: ReadingApp, b: ReadingApp) -> Bool { a.site == b.site }
}

/// 前の窓が本だったときに、核へ渡すもの(core.book)。
public struct BookWindow: Sendable, Equatable {
  public let site: String
  public let title: String
  public let windowID: Int
  public let bounds: CGRect

  /// 題から作らない鍵(よみりんの窓で開いた本は、ファイルの中身から作る)
  private let given: String?

  public init(site: String, title: String, windowID: Int, bounds: CGRect, key: String? = nil) {
    (self.site, self.title, self.windowID, self.bounds, given) = (site, title, windowID, bounds, key)
  }

  /// 本の鍵の元(核が SHA-256 して page_id にする)。アプリ + 正規化した書名。文字認識で読む書名(Kindle)は、同じ本かの判定と
  /// 同じ正規化(ReadingApps.readLetters)を通す。見せる書名(title)は読んだまま
  public var key: String {
    if let given { return given }
    let read = ReadingApps.all.first { $0.site == site }?.readsBands ?? false
    return "\(site):\(read ? ReadingApps.readLetters(title) : ReadingApps.normalize(title))"
  }
}

public enum ReadingApps {
  /// よみりんの窓で開いた本の site(鍵は「file:中身の SHA-256」)
  public static let own = "file"

  /// ライブラリ・ストアの窓の題(本ではない)。日本語と英語。
  static let booksLibraryTitles: Set<String> = [
    "", "ブック", "Books", "ライブラリ", "Library", "検索", "Search", "ホーム", "Home", "ブックストア", "Book Store",
    "オーディオブックストア", "Audiobook Store", "今読んでいる本", "Reading Now", "すべて", "All", "読みたい本", "Want to Read",
    "読み終わった本", "Finished", "オーディオブック", "Audiobooks", "PDF", "PDFs", "マイサンプル", "My Samples",
  ]
  static let kindleLibraryTitles: Set<String> = ["", "Kindle", "ライブラリ", "Library", "Kindle ライブラリ", "Kindle Library"]

  public static let all: [ReadingApp] = [
    ReadingApp(site: "kindle", bundleIDs: ["com.amazon.Lassen", "com.amazon.Kindle"]) { title in
      let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
      return kindleLibraryTitles.contains(t) ? nil : t
    },
    ReadingApp(site: "books", bundleIDs: ["com.apple.iBooksX"]) { title in
      let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
      return booksLibraryTitles.contains(t) ? nil : t
    },
    ReadingApp(site: "play_books", bundleIDs: ["com.google.Chrome"]) { title in
      // 拡張の bookTitle と同じ: 「書名 - Google Play Books / ブックス」
      guard let r = title.range(of: #"\s*[-–—|]\s*Google\s*Play\s*(?:Books|ブックス)\s*$"#, options: [.regularExpression, .caseInsensitive])
      else { return nil }
      let t = String(title[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
      return t.isEmpty ? nil : t
    },
    ReadingApp(site: "pdf", bundleIDs: ["com.apple.Preview"]) { title in
      // 「名前.pdf」(ページの表示が後ろに付くこともある)。PDF だけを本とみなす
      guard let r = title.range(of: #"\.pdf\b"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
      let t = String(title[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
      return t.isEmpty ? nil : t
    },
  ]

  public static func app(bundleID: String?) -> ReadingApp? {
    guard let bundleID else { return nil }
    return all.first { $0.bundleIDs.contains(bundleID) }
  }

  /// 前の窓を本として見分ける。本のアプリでない・本の窓でなければ nil(題は捨てる)。
  public static func book(bundleID: String?, windowTitle: String?, windowID: Int, bounds: CGRect) -> BookWindow? {
    guard let app = app(bundleID: bundleID), let windowTitle, let title = app.parse(windowTitle) else { return nil }
    return BookWindow(site: app.site, title: title, windowID: windowID, bounds: bounds)
  }

  /// 書名の正規化(本の鍵用): Unicode の NFKC・前後の空白を落とす・連続する空白を1つに・小文字。
  public static func normalize(_ title: String) -> String {
    title.precomposedStringWithCompatibilityMapping
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .lowercased()
  }

  /// 文字認識で読んだ書名の正規化。normalize に加えて、読むたびに揺れ、別の本を分けることのない2つを無視する:
  /// 空白の有無と、形が同じ「一」と「ー」。同じ本かの判定(BookIdentity)と本の鍵(BookWindow.key)の両方がこれを使う。
  /// 窓の題から取れる書名(ファイル名など)には使わない(空白だけ違う別の物がありうる)。
  public static func readLetters(_ title: String) -> String {
    String(normalize(title).filter { !$0.isWhitespace }.map { $0 == "一" ? "ー" : $0 })
  }
}
