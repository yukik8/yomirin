// 前の窓を見張る(#74・アーキテクチャの ①)。前のアプリが替わった通知と、1 秒ごとの見回りで、前の窓が本か、
// どの本かを知らせる。本のアプリの窓でなければ、窓の題は読まない(題を読むのは本のアプリのときだけ)。
// 窓の題を読むには「画面収録」の許可が要る(無ければ題は空で、本とは見分けられない)。
// 窓の題に書名が出ない Kindle は、前にある間だけ 2 秒ごとに窓の上と下の帯を読んで見分ける(BookBands)。

import AppKit
import CoreGraphics

@MainActor
public final class FrontWindowWatcher {
  /// 前が本の窓なら本、そうでなければ nil。替わったときだけ呼ぶ。
  public var onChange: ((BookWindow?) -> Void)?
  /// 見ていた本の窓が消えた(閉じた)。
  public var onClosed: ((Int) -> Void)?
  /// 帯を読んだ(窓 id と、読めたページ表示)。最後のページに着いたかを見る(読了フィナーレ)
  public var onBands: ((Int, BookBands.Info) -> Void)?

  private var timer: Timer?
  private var observer: NSObjectProtocol?
  private var last: BookWindow??
  private var known: Set<Int> = []

  // 帯を読む本のアプリ(Kindle)
  private let reader = BookBands.Reader()
  private var tracker = BookBands.Tracker()
  private var reading = false
  private var lastRead = Date.distantPast
  static let bandInterval: TimeInterval = 2

  public init() {}

  public func start(interval: TimeInterval = 1.0) {
    observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.poll() }
    }
    timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.poll() }
    }
    poll()
  }

  public func stop() {
    timer?.invalidate()
    timer = nil
    if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observer = nil
  }

  struct Front {
    let app: ReadingApp
    let bundleID: String?
    let title: String?
    let id: Int
    let bounds: CGRect
  }

  /// いま前にある本のアプリの窓(本のアプリでなければ nil。題はまだ見分けない)。
  static func frontWindow() -> Front? {
    guard let running = NSWorkspace.shared.frontmostApplication,
          let app = ReadingApps.app(bundleID: running.bundleIdentifier) else { return nil }
    // 画面の上の窓は手前から順に並ぶ。前のアプリのいちばん手前のふつうの窓(layer 0)を見る
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    guard let w = list.first(where: {
      ($0[kCGWindowOwnerPID as String] as? pid_t) == running.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0
    }) else { return nil }
    return Front(
      app: app,
      bundleID: running.bundleIdentifier,
      title: w[kCGWindowName as String] as? String,
      id: w[kCGWindowNumber as String] as? Int ?? 0,
      bounds: bounds(of: w)
    )
  }

  /// いま前にある本の窓(無ければ nil)。帯を読むアプリは、読んだ結果(少し遅れる)で答える。
  func frontBook() -> BookWindow? {
    guard let w = Self.frontWindow() else { return nil }
    if let book = ReadingApps.book(bundleID: w.bundleID, windowTitle: w.title, windowID: w.id, bounds: w.bounds) { return book }
    guard w.app.readsBands else { return nil }
    readBandsIfDue(w.id)
    guard tracker.windowID == w.id, let title = tracker.title else { return nil }
    return BookWindow(site: w.app.site, title: title, windowID: w.id, bounds: w.bounds)
  }

  /// 帯を読む(2 秒ごと。知らない窓ならすぐ)。読み終えたら見回りをもう1回する。
  private func readBandsIfDue(_ id: Int) {
    guard !reading, tracker.windowID != id || Date().timeIntervalSince(lastRead) >= Self.bandInterval else { return }
    reading = true
    let withTitle = tracker.wantsTitle(windowID: id)
    Task { [weak self] in
      guard let self else { return }
      let info = try? await self.reader.read(windowID: id, withTitle: withTitle)
      let before = self.tracker.title
      self.tracker.update(windowID: id, info: info)
      if let info { self.onBands?(id, info) }
      if self.tracker.title != before {
        AppModel.debug("帯: \(self.tracker.title.map { "本の窓(書名 \($0.count) 字)" } ?? (info == nil ? "撮れない" : "本ではない"))")
      }
      self.lastRead = Date()
      self.reading = false
      self.poll()
    }
  }

  /// その窓がまだあるか(画面に出ていなくても、閉じていなければ true)。
  public static func windowExists(_ id: Int) -> Bool {
    let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]] ?? []
    return !list.isEmpty
  }

  /// その窓のいまの位置(画面の座標・左上が原点)。無ければ nil。
  public static func bounds(ofWindow id: Int) -> CGRect? {
    let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]] ?? []
    return list.first.map(bounds(of:))
  }

  private static func bounds(of w: [String: Any]) -> CGRect {
    guard let d = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: d) else { return .zero }
    return r
  }

  private func poll() {
    let book = frontBook()
    if let book { known.insert(book.windowID) }
    for id in known where id != book?.windowID && !Self.windowExists(id) {
      known.remove(id)
      onClosed?(id)
    }
    // 同じ窓・同じ書名なら知らせない(位置が動いただけは重ねる窓が追う)
    let same: Bool = switch (last, book) {
    case (.some(.some(let a)), .some(let b)): a.windowID == b.windowID && a.title == b.title
    case (.some(.none), .none): true
    default: false
    }
    if same { return }
    last = .some(book)
    onChange?(book)
  }
}
