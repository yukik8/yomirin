// 計測中の窓の本が、始めたときの本のままか(#74)。窓の番号だけでは分からない(Kindle も Chrome も、同じ窓で別の本を
// 開ける)。確かめられないときは「分からない」と答え、呼ぶ側はその間を記録しない。推し量って前の本に付けない。

import Foundation

public enum BookVerdict: Equatable, Sendable {
  /// 始めた本のまま
  case same
  /// 別の本になった(計測を終える)
  case different
  /// 確かめられない(書名が読めない・撮れない)。記録を止めて待つ。離脱には数えない
  case unsure
  /// 本を離れた(ほかの窓・本の一覧)
  case away
}

public struct BookIdentity: Sendable {
  public let title: String
  /// 始めた本と違う(かもしれない)書名が見えた。次の鼓動の 20 秒に、別の本の時間が混じっているかもしれない
  private var doubted = false
  private var notBook = 0
  private var mismatch = 0
  /// 本の形でないと続けて読めたら、本を離れたとみなす回数
  static let readsToLeave = 3
  /// 違う書名が続けて読めたら、別の本とみなす回数(1回目は止めて待つだけ)
  static let readsToChange = 2

  public init(title: String) { self.title = title }

  /// 帯を読んだ結果を入れる。nil は撮れなかった(離れた証拠にはならない)。
  public mutating func judge(_ info: BookBands.Info?) -> BookVerdict {
    guard let info else { return .unsure }
    guard info.isBook else {
      notBook += 1
      return notBook >= Self.readsToLeave ? .away : .unsure
    }
    notBook = 0
    guard let t = info.title else { return .unsure }
    if Self.sameBook(title, t) {
      mismatch = 0
      return .same
    }
    doubted = true
    // 似ているだけの書名は、読み違いか別の本(基礎編 / 応用編)か、字からは決められない。記録せずに待つ
    if Self.mayBeMisread(title, t) { return .unsure }
    mismatch += 1
    return mismatch >= Self.readsToChange ? .different : .unsure
  }

  /// 前に聞いてから、違う(かもしれない)書名が見えたか。聞いたら忘れる。
  mutating func takeDoubt() -> Bool {
    defer { doubted = false }
    return doubted
  }

  /// 2つの書名が同じ本だと言い切れるか。無視するのは、文字認識でよく揺れ、別の本を分けることのない2つだけ:
  /// 空白の有無と、形が同じ「一」と「ー」。ほかは1字でも違えば言い切らない。
  public static func sameBook(_ a: String, _ b: String) -> Bool { letters(a) == letters(b) }

  private static func letters(_ title: String) -> [Character] {
    ReadingApps.normalize(title).filter { !$0.isWhitespace }.map { $0 == "一" ? "ー" : $0 }
  }

  /// 違う書名が、同じ本の読み違いかもしれないか(編集距離が近く、巻の印が同じ)。巻の印(数字・上中下・前後)が違えば別の本。
  static func mayBeMisread(_ a: String, _ b: String) -> Bool { BookBands.similar(a, b) && volumeMarks(a) == volumeMarks(b) }

  /// 巻を分ける字を順に拾う。「一」は長音「ー」と読み違えるので拾わない(二・三 … と違えば、それで分かれる)。
  static func volumeMarks(_ title: String) -> [Character] {
    let marks = Set("0123456789二三四五六七八九十上中下前後ivx")
    return ReadingApps.normalize(title).filter { marks.contains($0) }.map { $0 }
  }
}
