// 計測中の窓の本が、始めたときの本のままか(#74)。窓の番号だけでは分からない(Kindle も Chrome も、同じ窓で別の本を
// 開ける)。確かめられないときは「分からない」と答え、呼ぶ側はその間を記録しない。推し量って前の本に付けない。

import Foundation

public enum BookVerdict: Equatable, Sendable {
  /// 始めた本のまま
  case same
  /// 別の本になった(計測を終える)
  case different
  /// 確かめられない(書名が読めない・撮れない)か、始めた本の一覧・目次・検索を開いている。記録を止めて待つ。離脱には数えない
  case unsure
  /// 本を離れた(ほかの窓・本の一覧)
  case away
}

public struct BookIdentity: Sendable {
  public let title: String
  /// 始めた本と違う(かもしれない)書名が見えた。次の鼓動の 20 秒に、別の本の時間が混じっているかもしれない
  private var doubted = false
  private var notBook = 0
  /// 本の形でない画面が続き始めた時刻。見回りとめくりの確かめが続けて走ると、同じ画面を一瞬に何度も読むので、回数だけでは決めない
  private var notBookSince: Date?
  static let leaveAfter: TimeInterval = 1.5
  /// この長さより短ければ、画面が替わる途中の1枚かもしれない(一覧から目次を閉じて検索を開くまでなど)
  static let glitch: TimeInterval = 0.8
  /// 始めた本の中で、本文でない画面(ページの一覧・目次・検索)を開いている。離れてはいないが、本文は見えていない
  private(set) var aside = false
  /// 最後に見えたのが、始めた本(その一覧・検索も含む)か
  private var inBook = true
  private var mismatch = 0
  /// 本の形でないと続けて読めたら、本を離れたとみなす回数
  static let readsToLeave = 3
  /// 違う書名が続けて読めたら、別の本とみなす回数(1回目は止めて待つだけ)
  static let readsToChange = 2

  public init(title: String) { self.title = title }

  /// 帯を読んだ結果を入れる。nil は撮れなかった(離れた証拠にはならない)。
  public mutating func judge(_ info: BookBands.Info?, at now: Date) -> BookVerdict {
    guard let info else { return .unsure }
    // 始めた本の中で、本文でない画面を開いている。読んではいないので、数えずに待つ。検索の画面には書名が出ないので、
    // 直前まで始めた本(かその一覧)だったときだけ、その本の検索とみる
    aside = Self.isOverview(of: title, info) || (info.isSearch && inBook)
    if aside {
      (notBook, notBookSince, inBook) = (0, nil, true)
      return .unsure
    }
    guard info.isBook else {
      notBook += 1
      let lasted = now.timeIntervalSince(notBookSince ?? now)
      notBookSince = notBookSince ?? now
      let left = notBook >= Self.readsToLeave && lasted >= Self.leaveAfter
      // 画面が替わる途中の、何も読めない・何とも読めない1枚では決めない
      if left || (!info.isBlank && lasted >= Self.glitch) { inBook = false }
      return left ? .away : .unsure
    }
    (notBook, notBookSince) = (0, nil)
    guard let t = info.title else { return .unsure }
    if Self.sameBook(title, t) {
      (mismatch, inBook) = (0, true)
      return .same
    }
    (doubted, inBook) = (true, false)
    // 似ているだけの書名は、読み違いか別の本(基礎編 / 応用編)か、字からは決められない。記録せずに待つ
    if Self.mayBeMisread(title, t) { return .unsure }
    mismatch += 1
    return mismatch >= Self.readsToChange ? .different : .unsure
  }

  /// 始めた本のページの一覧か。一覧の書名は暗い地に白い字で、1字ほど読み違える(本物で「ゴーシュ」が「ゴージュ」)。
  /// 時間も本文も付けない画面なので、読み違いの範囲なら同じ本とみる(巻の印が違えば別の本)。
  static func isOverview(of title: String, _ info: BookBands.Info) -> Bool {
    guard info.isOverview, let t = info.title else { return false }
    return mayBeOverview(of: title, t)
  }
  static func mayBeOverview(of title: String, _ seen: String) -> Bool { sameBook(title, seen) || mayBeMisread(title, seen) }

  /// 前に聞いてから、違う(かもしれない)書名が見えたか。聞いたら忘れる。
  mutating func takeDoubt() -> Bool {
    defer { doubted = false }
    return doubted
  }

  /// 2つの書名が同じ本だと言い切れるか(本の鍵と同じ正規化)。空白の有無と「一」「ー」のほかは、1字でも違えば言い切らない。
  public static func sameBook(_ a: String, _ b: String) -> Bool { ReadingApps.readLetters(a) == ReadingApps.readLetters(b) }

  /// 違う書名が、同じ本の読み違いかもしれないか(編集距離が近く、巻の印が同じ)。巻の印(数字・上中下・前後)が違えば別の本。
  static func mayBeMisread(_ a: String, _ b: String) -> Bool { BookBands.similar(a, b) && volumeMarks(a) == volumeMarks(b) }

  /// 巻を分ける字を順に拾う。「一」は長音「ー」と読み違えるので拾わない(二・三 … と違えば、それで分かれる)。
  static func volumeMarks(_ title: String) -> [Character] {
    let marks = Set("0123456789二三四五六七八九十上中下前後ivx")
    return ReadingApps.normalize(title).filter { marks.contains($0) }.map { $0 }
  }
}
