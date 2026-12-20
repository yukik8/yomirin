// Mac アプリの中心(#74)。前の窓の見張り・核・記録・画面をつなぐ。殻がするのは、出来事を核へ渡すことと、
// 核に頼まれたこと(SQL・サーバへの通信・操作の秒・窓があるか・見張り・印)を返すことだけ。決めるのは核。

import AppKit
import CoreGraphics
import Foundation

@MainActor
public final class AppModel {
  public struct Unknown: Error, CustomStringConvertible {
    public let method: String
    public var description: String { "その頼みは受けない: \(method)" }
  }

  let db: SQLiteBridge
  let assets: WebAssets
  let env: [String: Any]
  public private(set) var core: JSCoreHost!
  let webRoot: URL
  let watcher = FrontWindowWatcher()
  let prompt = PromptPanel()
  let pageWatcher = PageWatcher()
  private var overlay: OverlayPanel?
  private var followTimer: Timer?
  private var pages: [PageWindow.Page: PageWindow] = [:]
  private var tickTimer: Timer?
  private var watchdogTimer: Timer?
  private var books: [Int: BookWindow] = [:]
  public private(set) var front: BookWindow?
  public private(set) var measuring = false

  /// 計測中の印が替わった(メニューバーの絵を替える)。
  public var onIndicator: ((Bool) -> Void)?

  public init(webRoot: URL, database: URL, env: [String: Any]) throws {
    try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
    db = try SQLiteBridge(path: database.path)
    assets = WebAssets(root: webRoot)
    self.webRoot = webRoot
    self.env = env
  }

  public func start() throws {
    // 核は JSContext で動かす(組むときに1つにまとめたもの・mac/scripts/copy-web.sh)
    let prelude = try String(contentsOf: webRoot.appending(path: "apps/shared/shell/jsc-prelude.js"), encoding: .utf8)
    let bundle = try String(contentsOf: webRoot.appending(path: "core-bundle.js"), encoding: .utf8)
    core = try JSCoreHost(prelude: prelude, bundle: bundle, env: env) { [weak self] method, args in
      guard let self else { return nil }
      return try await self.coreAsks(method, args)
    }
    watcher.onChange = { [weak self] book in self?.frontChanged(book) }
    watcher.onClosed = { [weak self] id in self?.windowClosed(id) }
    pageWatcher.onText = { [weak self] id, rect in
      guard let self, self.overlay?.windowID == id else { return }
      self.overlay?.send(["type": "rs_text", "rect": rect.dict])
    }
    pageWatcher.onTurn = { [weak self] id in
      Self.debug("めくり")
      Task { _ = try? await self?.core.invoke("onTurn", [id]) }
    }
    Task { [weak self] in
      guard let self else { return }
      await self.core.whenReady()
      Self.debug("核が動いた(鼓動の見回り \(Int(self.core.tickMs)) ms)")
      Self.debug("画面収録の許可: \(CGPreflightScreenCaptureAccess() ? "あり" : "なし")")
      self.watcher.start()
      self.tickTimer = Timer.scheduledTimer(withTimeInterval: self.core.tickMs / 1000, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.tick() }
      }
      if !(await self.onboarded()) { self.open(.onboarding) }
    }
  }

  // MARK: 出来事を核へ

  private func frontChanged(_ book: BookWindow?) {
    front = book
    if let book { books[book.windowID] = book }
    if book?.windowID != nil, prompt.isShowingFor != book?.windowID { prompt.close() }
    Task { [weak self] in
      guard let self else { return }
      let res = try? await self.core.invoke("onFront", [book.map(Self.dict) ?? NSNull()]) as? [String: Any]
      guard let p = res?["prompt"] as? [String: Any], let id = (p["window_id"] as? NSNumber)?.intValue,
            let b = self.books[id], self.front?.windowID == id else { return }
      self.prompt.show(title: b.title, near: b.bounds, for: id) { [weak self] yes in
        guard yes, let self else { return }
        Task { [weak self] in
          guard let self else { return }
          let r = try? await self.core.invoke("fromPrompt", [id]) as? [String: Any]
          if (r?["ok"] as? Bool) != true, !(await self.onboarded()) { self.open(.onboarding) }
        }
      }
    }
  }

  private func windowClosed(_ id: Int) {
    books[id] = nil
    Task { _ = try? await core.invoke("onClosed", [id]) }
  }

  private func tick() {
    guard measuring else { return }
    Task { _ = try? await core.invoke("tick", []) }
  }

  // MARK: メニューから

  /// 「読む」: 前の本の窓で始める。
  public func read() async throws {
    prompt.close()
    _ = try await core.invoke("start", [])
  }

  /// 「終える」
  public func end() async {
    _ = try? await core.invoke("end", [])
  }

  public func open(_ page: PageWindow.Page) {
    if let w = pages[page] {
      w.reload()
      w.show()
      return
    }
    let w = PageWindow(page: page, assets: assets, env: env) { [weak self] method, args in
      guard let self else { return nil }
      return try await self.pageAsks(method, args)
    }
    w.onClose = { [weak self] in self?.pages[page] = nil }
    pages[page] = w
    w.show()
  }

  /// 拡張の書き出し(JSON)を取り込む。本人が選んだファイルだけを読む(サンドボックスの user-selected)。
  /// 返すのは本人に見せる一言。
  public func importExport(from url: URL) async -> String {
    guard let data = try? Data(contentsOf: url),
          let json = try? JSONSerialization.jsonObject(with: data) else { return "読めないファイルでした" }
    let r = (try? await core.invoke("importExport", [json])) as? [String: Any]
    if r?["ok"] as? Bool == true {
      let n = ((r?["counts"] as? [String: Any])?["sessions"] as? NSNumber)?.intValue ?? 0
      pages[.dashboard]?.reload()
      return "取り込みました(読書 \(n) 回分)"
    }
    switch r?["error"] as? String {
    case "not-export": return "よみりんの拡張の書き出しではありませんでした"
    case "not-empty": return "このアプリにはもう読書の記録があるので、取り込みませんでした(混ざると記録がぶつかるため)"
    case "measuring": return "計測中は取り込めません。終えてからもう一度どうぞ"
    default: return "取り込めませんでした"
    }
  }

  public func onboarded() async -> Bool {
    let r = try? await core.invoke("fromPage", [["type": "rs_get_status"]]) as? [String: Any]
    return ((r?["state"] as? [String: Any])?["onboarded_at"] as? NSNumber) != nil
  }

  // MARK: 核から頼まれること

  private func coreAsks(_ method: String, _ args: [Any]) async throws -> Any? {
    switch method {
    case "sql":
      return try sql(args)
    case "fetch":
      return try await ServerFetch.perform(args.first as? [String: Any] ?? [:])
    case "idleSeconds":
      return Idle.seconds()
    case "windowAlive":
      return FrontWindowWatcher.windowExists(Self.int(args, 0))
    case "watchdog":
      setWatchdog(args.first as? Bool ?? false)
      return nil
    case "indicator":
      measuring = args.first as? Bool ?? false
      onIndicator?(measuring)
      // 撮るのは計測中だけ(不変条件 2)。始まりは overlay.attach、終わりはここ
      if !measuring { pageWatcher.stop() }
      return nil
    case "overlay.attach":
      let id = Self.int(args, 0)
      overlayPanel().attach(windowID: id, bounds: front?.windowID == id ? FrontWindowWatcher.bounds(ofWindow: id) : nil)
      startFollowing()
      let insets = books[id].flatMap { b in ReadingApps.all.first { $0.site == b.site } }?.bodyInsets ?? BodyInsets(top: 52, bottom: 0)
      pageWatcher.start(windowID: id, insets: insets) { [weak self] in self?.front?.windowID == id }
      return nil
    case "overlay.send":
      if let msg = args.count > 1 ? args[1] as? [String: Any] : nil, overlay?.windowID == Self.int(args, 0) {
        overlay?.send(msg)
      }
      return nil
    default:
      throw Unknown(method: method)
    }
  }

  /// 画面(ダッシュボード・オンボーディング)から頼まれること。サーバへの通信と窓の操作は受けない。
  private func pageAsks(_ method: String, _ args: [Any]) async throws -> Any? {
    if method != "log" { Self.debug("画面から: \(method)") }
    switch method {
    case "sql":
      return try sql(args)
    case "ui.send":
      return try await core.invoke("fromPage", [args.first ?? NSNull()])
    case "ui.openUrl":
      // 本棚の本を開く。https だけ(Play ブックスの本)
      if let s = args.first as? String, let url = URL(string: s), url.scheme == "https" { NSWorkspace.shared.open(url) }
      return nil
    case "ui.openPage":
      if let name = args.first as? String, let page = PageWindow.Page(rawValue: name) { open(page) }
      return nil
    case "log":
      NSLog("yomirin page: %@", String(describing: args.first ?? ""))
      return nil
    default:
      throw Unknown(method: method)
    }
  }

  /// 重ねた絵から頼まれること。核へは「本の上の絵から」として渡す(全消去・θ・開始は核が断る)。
  private func overlayAsks(_ method: String, _ args: [Any]) async throws -> Any? {
    switch method {
    case "overlay.done":
      Self.debug("重ねた絵: 畳んだ")
      pageWatcher.stop()
      overlay?.detach()
      followTimer?.invalidate()
      followTimer = nil
      return nil
    case "ui.send":
      guard let id = overlay?.windowID else { return ["ok": false, "error": "no-session"] }
      return try await core.invoke("fromOverlay", [args.first ?? NSNull(), id])
    case "settings":
      // 絵が開いたときの設定と、いまの本文の枠(絵が開く前に撮れた分)
      var r = (try await core.invoke("overlaySettings", [])) as? [String: Any] ?? [:]
      if let text = pageWatcher.text { r["text"] = text.dict }
      return r
    case "log":
      NSLog("yomirin overlay: %@", String(describing: args.first ?? ""))
      return nil
    default:
      throw Unknown(method: method)
    }
  }

  private func overlayPanel() -> OverlayPanel {
    if let overlay { return overlay }
    let o = OverlayPanel(assets: assets, env: env) { [weak self] method, args in
      guard let self else { return nil }
      return try await self.overlayAsks(method, args)
    }
    overlay = o
    return o
  }

  /// 重ねている間、本の窓が前にあれば位置に合わせ、前に無ければ隠す(0.5 秒ごと)。
  private func startFollowing() {
    followTimer?.invalidate()
    followTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let overlay = self.overlay, let id = overlay.windowID else { return }
        overlay.follow(self.front?.windowID == id ? FrontWindowWatcher.bounds(ofWindow: id) : nil)
      }
    }
  }

  private func sql(_ args: [Any]) throws -> Any {
    guard let statement = args.first as? String else { throw Unknown(method: "sql") }
    let params = args.count > 1 ? (args[1] as? [Any] ?? []) : []
    let mode = SQLiteBridge.Mode(rawValue: args.count > 2 ? (args[2] as? String ?? "all") : "all") ?? .all
    return try db.execute(statement, params: params, mode: mode)
  }

  private func setWatchdog(_ on: Bool) {
    watchdogTimer?.invalidate()
    watchdogTimer = nil
    guard on else { return }
    watchdogTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        Task { _ = try? await self.core.invoke("onWatchdog", []) }
      }
    }
  }

  #if DEBUG
  /// 開発版だけ: 画面の真ん中に重ねる窓を出し、終わりの合図を1回送る(重ねた絵の JS が動き、畳む合図が戻るかの確かめ)。
  public func overlayDemo() {
    guard let screen = NSScreen.screens.first else { return }
    let r = CGRect(x: screen.frame.midX - 400, y: screen.frame.midY - 300, width: 800, height: 600)
    overlayPanel().attach(windowID: -1, bounds: r)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
      MainActor.assumeIsolated { self?.overlay?.send(["type": "rs_stop", "celebrate": true, "read_min": 0]) }
    }
  }
  #endif

  /// 開発版だけの記録(呼んだものの名前だけ。中身は書かない)。
  static func debug(_ message: String) {
    #if DEBUG
    NSLog("yomirin: %@", message)
    #endif
  }

  static func dict(_ b: BookWindow) -> [String: Any] {
    ["window_id": b.windowID, "site": b.site, "title": b.title, "key": b.key]
  }

  static func int(_ args: [Any], _ i: Int) -> Int {
    guard args.count > i else { return 0 }
    return (args[i] as? NSNumber)?.intValue ?? 0
  }
}
