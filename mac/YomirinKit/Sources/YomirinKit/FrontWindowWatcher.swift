// 前の窓を見張る(#74・アーキテクチャの ①)。前のアプリが替わった通知と、1 秒ごとの見回りで、前の窓が本か、
// どの本かを知らせる。本のアプリの窓でなければ、窓の題は読まない(題を読むのは本のアプリのときだけ)。
// 窓の題を読むには「画面収録」の許可が要る(無ければ題は空で、本とは見分けられない)。
// 窓の題に書名が出ない Kindle は、ここでは「書名の分からない本のアプリの窓」とだけ知らせる。見張りでは何も撮らない
// (書名を読むのは、本人が「読む」を押してから・SessionDriver)。

import AppKit
import CoreGraphics

@MainActor
public final class FrontWindowWatcher {
  /// 前の窓が替わったときだけ呼ぶ。
  public var onChange: ((FrontState) -> Void)?
  /// 1 秒ごとの見回りのたびに呼ぶ(計測中の本を確かめ直すきっかけ)。
  public var onPoll: (() -> Void)?
  /// 見ていた本の窓が消えた(閉じた)。
  public var onClosed: ((Int) -> Void)?

  /// 前の窓の見方(よみりんの本の窓は、アプリの側で足す)
  public var live: () -> FrontState = { FrontWindowWatcher.liveFront() }

  private var timer: Timer?
  private var observer: NSObjectProtocol?
  private var last: FrontState?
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
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    guard let w = main(of: running.processIdentifier, in: list) else { return nil }
    return Front(
      app: app,
      bundleID: running.bundleIdentifier,
      title: w[kCGWindowName as String] as? String,
      id: w[kCGWindowNumber as String] as? Int ?? 0,
      bounds: bounds(of: w)
    )
  }

  /// 本が開いている窓とみる、いちばん低い高さ(pt)
  static let minHeight: CGFloat = 200

  /// 画面の上の窓(手前から順)のうち、そのアプリのいちばん手前のふつうの窓(layer 0)。
  /// 全画面のアプリは、上の帯だけの透明な窓を本の窓より手前に持つ(Kindle は高さ 32pt)ので、見えない窓と低い窓は飛ばす。
  static func main(of pid: pid_t, in list: [[String: Any]]) -> [String: Any]? {
    list.first {
      ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        && ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0 && bounds(of: $0).height >= minHeight
    }
  }

  /// いまの前の窓。窓の題だけで見分け、何も撮らない。
  public static func liveFront() -> FrontState { state(of: frontWindow()) }

  static func state(of w: Front?) -> FrontState {
    guard let w else { return .none }
    if let book = ReadingApps.book(bundleID: w.bundleID, windowTitle: w.title, windowID: w.id, bounds: w.bounds) { return .book(book) }
    return w.app.readsBands ? .unnamed(UnnamedWindow(site: w.app.site, windowID: w.id, bounds: w.bounds)) : .none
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

  /// 見回る(1 秒ごと・前のアプリが替わったとき・よみりんの本の窓が前に来たとき)。
  func poll() {
    let now = live()
    if let id = now.windowID { known.insert(id) }
    for id in known where id != now.windowID && !Self.windowExists(id) {
      known.remove(id)
      onClosed?(id)
    }
    // 同じ窓・同じ書名なら知らせない(位置が動いただけは重ねる窓が追う)
    if !(last?.same(as: now) ?? false) {
      last = now
      onChange?(now)
    }
    onPoll?()
  }
}

/// 書名の分からない本のアプリの窓(Kindle)。本を開いているかも、まだ分からない。
public struct UnnamedWindow: Sendable, Equatable {
  public let site: String
  public let windowID: Int
  public let bounds: CGRect
}

/// 前の窓。
public enum FrontState: Sendable, Equatable {
  /// 本のアプリの窓でない
  case none
  /// 窓の題で書名まで分かった
  case book(BookWindow)
  case unnamed(UnnamedWindow)

  public var windowID: Int? {
    switch self {
    case .none: nil
    case .book(let b): b.windowID
    case .unnamed(let w): w.windowID
    }
  }

  /// 同じ窓・同じ書名か(位置は見ない)。
  func same(as o: FrontState) -> Bool {
    switch (self, o) {
    case (.none, .none): true
    case (.book(let a), .book(let b)): a.windowID == b.windowID && a.title == b.title && a.key == b.key
    case (.unnamed(let a), .unnamed(let b)): a.windowID == b.windowID
    default: false
    }
  }
}
