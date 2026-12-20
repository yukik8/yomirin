// 前の窓を見張る(#74・アーキテクチャの ①)。前のアプリが替わった通知と、1 秒ごとの見回りで、前の窓が本か、
// どの本かを知らせる。本のアプリの窓でなければ、窓の題は読まない(題を読むのは本のアプリのときだけ)。
// 窓の題を読むには「画面収録」の許可が要る(無ければ題は空で、本とは見分けられない)。

import AppKit
import CoreGraphics

@MainActor
public final class FrontWindowWatcher {
  /// 前が本の窓なら本、そうでなければ nil。替わったときだけ呼ぶ。
  public var onChange: ((BookWindow?) -> Void)?
  /// 見ていた本の窓が消えた(閉じた)。
  public var onClosed: ((Int) -> Void)?

  private var timer: Timer?
  private var observer: NSObjectProtocol?
  private var last: BookWindow??
  private var known: Set<Int> = []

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

  /// いま前にある本の窓(無ければ nil)。
  public static func frontBook() -> BookWindow? {
    guard let app = NSWorkspace.shared.frontmostApplication,
          ReadingApps.app(bundleID: app.bundleIdentifier) != nil else { return nil }
    // 画面の上の窓は手前から順に並ぶ。前のアプリのいちばん手前のふつうの窓(layer 0)を見る
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    guard let w = list.first(where: {
      ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0
    }) else { return nil }
    return ReadingApps.book(
      bundleID: app.bundleIdentifier,
      windowTitle: w[kCGWindowName as String] as? String,
      windowID: w[kCGWindowNumber as String] as? Int ?? 0,
      bounds: bounds(of: w)
    )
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
    let book = Self.frontBook()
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
