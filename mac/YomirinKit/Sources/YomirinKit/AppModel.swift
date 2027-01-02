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

  let db: SharedSQL
  let assets: WebAssets
  let env: [String: Any]
  public private(set) var core: JSCoreHost!
  let webRoot: URL
  let watcher = FrontWindowWatcher()
  let prompt = PromptPanel()
  /// 撮る入口と、計測の始まりから終わりまでの境
  let gate = CaptureGate()
  public private(set) var driver: SessionDriver!
  /// めくりと本文を、確かめてから核と本の上の絵へ渡す
  private var flow: PageFlow!
  private var overlay: OverlayPanel?
  private var followTimer: Timer?
  private var pages: [PageWindow.Page: PageWindow] = [:]
  /// 開いている本の窓(ファイルごとに1つ)
  private var books: [BookFile: BookWindowController] = [:]
  private struct BookFile: Hashable {
    var url: URL
    /// 開いたあとで中身が変わったファイルは、別の窓で開き直す
    var size: Int?
    var date: Date?
  }
  private var bookFlow: BookFlow!
  private var notes: BookNotes!
  private var watchdogTimer: Timer?
  public var front: FrontState { driver.front }
  public var measuring: Bool { driver.measuring }

  /// 計測中の印が替わった(メニューバーの絵を替える)。
  public var onIndicator: ((Bool) -> Void)?
  /// Dock と上のメニューを出す(true)・出さない。ダッシュボードを開いてから、よみりんの窓が全部閉じるまで出す
  /// (本の窓を残して引っ込めると、macOS がその窓まで後ろへ回すことがある)
  public var onInDock: ((Bool) -> Void)?
  private var inDock = false { didSet { if inDock != oldValue { onInDock?(inDock) } } }
  #if DEBUG
  /// 開発版だけ: 試しの記録(本人の記録と別のファイル)。最初の設定を自動で済ませ、「計測しますか?」に自動で「はい」と答える
  public var testProfile = false
  #endif

  public init(webRoot: URL, database: URL, env: [String: Any]) throws {
    try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
    db = SharedSQL(try SQLiteBridge(path: database.path))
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
    driver = SessionDriver(gate: gate, core: { [weak self] fn, args in try await self?.core.invoke(fn, args) }, liveFront: { [weak self] in self?.liveFront() ?? .none })
    driver.onPrompt = { [weak self] book in self?.ask(book) }
    let send: PageFlow.Send = { [weak self] session, msg in
      // 前のセッションの分を、始め直したセッションの絵に渡さない
      guard let overlay = self?.overlay, overlay.sessionID == session else { return }
      overlay.send(msg)
    }
    flow = PageFlow(driver: driver, core: { [weak self] fn, args in try await self?.core.invoke(fn, args) }, send: send)
    bookFlow = BookFlow(driver: driver, core: { [weak self] fn, args in try await self?.core.invoke(fn, args) }, send: send)
    notes = BookNotes(db)
    // 終わったら、絵からの知らせを待たずにクリックを本へ返す
    flow.onStop = { [weak self] in
      self?.bookFlow.stop()
      self?.overlay?.setHits([])
    }
    watcher.live = { [weak self] in self?.liveFront() ?? .none }
    watcher.onChange = { [weak self] state in Task { await self?.driver.frontChanged(state) } }
    watcher.onPoll = { [weak self] in Task { await self?.driver.poll() } }
    watcher.onClosed = { [weak self] id, at in Task { await self?.driver.windowClosed(id, at: at) } }
    // よみりんの本の窓は、閉じたと窓が知らせるまで、ある(全画面に替える間に、窓の一覧から消えても)
    watcher.exists = { [weak self] id in self?.books.values.contains { $0.window.windowNumber == id } == true || FrontWindowWatcher.windowExists(id) }
    driver.isAwaited = { [weak self] id in self?.watcher.isAwaited(id) ?? false }
    Task { [weak self] in
      guard let self else { return }
      await self.core.whenReady()
      Self.debug("核が動いた(鼓動の見回り \(Int(self.core.tickMs)) ms)")
      Self.debug("画面収録の許可: \(CGPreflightScreenCaptureAccess() ? "あり" : "なし")")
      self.watcher.start()
      self.driver.tickInterval = self.core.tickMs / 1000
      #if DEBUG
      if self.testProfile {
        await self.debugOnboard()
        return
      }
      #endif
      if !(await self.onboarded()) { self.open(.onboarding) }
    }
  }

  // MARK: 本人にたずねる

  /// 「計測しますか?」を出す(nil なら引っ込める)。窓の題で書名が分かる本だけ(Kindle はメニューの「読む」から)。
  private func ask(_ book: BookWindow?) {
    guard let book else { return prompt.close() }
    #if DEBUG
    if testProfile {
      Self.debug("試し: 「計測しますか?」に「はい」")
      Task { _ = self.started(await self.driver.answeredYes(book)) }
      return
    }
    #endif
    prompt.show(title: book.title, near: book.bounds, for: book.windowID) { [weak self] yes in
      guard yes, let self else { return }
      Task { _ = self.started(await self.driver.answeredYes(book)) }
    }
  }

  // MARK: メニューから

  /// 「読む」: 前の本の窓で始める。返すのは、始められなかったときに本人に見せる一言(無ければ nil)。
  public func read() async -> String? { started(await driver.read()) }

  /// 「終える」
  public func end() async { await driver.end() }

  private func started(_ r: SessionDriver.Start) -> String? {
    if case .started = r {} else { Self.debug("始めなかった: \(r)") } // 試験の合図から始めると、下の一言は画面に出ない
    switch r {
    case .started, .busy: return nil
    case .needsOnboarding:
      open(.onboarding)
      return nil
    case .noBook: return "本を前に出してから「読む」を押してください"
    case .unreadable: return "本の書名を読めなかったので、始めませんでした。書名とページの表示が見えるページを開いてから、もう一度どうぞ"
    case .noPermission: return "画面収録の許可がないので、始められませんでした。メニューから許可してください"
    case .failed:
      return "始められませんでした"
    }
  }

  /// アプリがもう一度開かれた(Finder・Launchpad・Spotlight・Dock)。メニューバーのアイコンは画面の切り欠きに隠れることがあるので、
  /// いつもダッシュボードを出す。
  public func reopen() {
    if let w = pages[.dashboard] { w.show() } else { open(.dashboard) }
  }

  /// 上のメニューの「読む」の相手。よみりんの本の窓が前ならそれ、ダッシュボードが前なら、最後に前にあった本の窓
  public var nextBook: FrontState { front == .none ? watcher.recent : front }

  /// 上のメニューの「読む」。本の窓を前へ戻してから始める。
  public func readNext() async -> String? {
    let asked = nextBook
    if let id = asked.windowID, liveFront().windowID != id {
      if let own = books.values.first(where: { $0.window.windowNumber == id }) {
        own.open()
      } else if let app = FrontWindowWatcher.owner(ofWindow: id) {
        NSApp.yieldActivation(to: app)
        app.activate(from: .current)
      }
    }
    return started(await driver.readWhenFront(asked)) // 全画面の本へは、画面が移るのに 1 秒ほどかかる
  }

  public func open(_ page: PageWindow.Page) {
    if page == .dashboard { inDock = true } // 前へ出す前に替えないと、上のメニューが出ない
    if let w = pages[page] {
      w.reload()
      w.show()
      return
    }
    let w = PageWindow(page: page, assets: assets, env: env) { [weak self] method, args in
      guard let self else { return nil }
      return try await self.pageAsks(method, args)
    }
    w.onClose = { [weak self] in
      self?.pages[page] = nil
      self?.windowClosed()
    }
    pages[page] = w
    w.show()
  }

  /// いまの前の窓。よみりんが前なら、いちばん手前が本の窓のときだけ本とみる(ダッシュボードや、ファイルを選ぶ窓は本でない)。
  private func liveFront() -> FrontState {
    guard NSApp.isActive else { return FrontWindowWatcher.liveFront() }
    return NSApp.modalWindow == nil ? frontBook?.front ?? .none : .none
  }

  /// よみりんの窓で、いちばん手前にある本
  public var frontBook: BookWindowController? { NSApp.isActive ? books.values.first { $0.window === NSApp.mainWindow } : nil }

  private func windowClosed() { if pages.isEmpty, books.isEmpty { inDock = false } }

  private func opened(_ w: BookWindowController, _ file: BookFile) {
    books[file] = w
    var settled = false // 覚えた向きを読んだ(か、本人が選んだ向きを覚えた)
    w.onClose = { [weak self, weak w] in
      self?.books[file] = nil
      self?.windowClosed()
      guard let id = w?.window.windowNumber else { return }
      Task { await self?.driver.windowClosed(id) }
    }
    w.onFront = { [weak self, weak w] in
      Task {
        guard let self, let w else { return }
        if !settled, w.book.key != nil {
          settled = true
          await self.notes.settle(w.book)
        }
        self.watcher.poll()
        self.bookFlow.returned()
      }
    }
    w.onDirection = { [weak self, weak w] in
      guard let book = w?.book, let key = book.key, let rtl = book.chosen else { return }
      Task { await self?.notes.set(key, rightToLeft: rtl) }
    }
  }

  /// 本人が選んだ PDF か EPUB を、よみりんの窓で開く。計測は、ほかの本と同じく、たずねてから始める。返すのは、開けなかったときに本人に見せる一言。
  public func openBook(_ url: URL) async -> String? {
    let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    let key = BookFile(url: url.resolvingSymlinksInPath(), size: v?.fileSize, date: v?.contentModificationDate)
    if let w = books[key] {
      w.open()
      return nil
    }
    do {
      let book: any WindowBook = if url.pathExtension.lowercased() == "epub" { try await EPUBPager.open(url) } else { try await PDFBook.open(url) }
      if books[key] == nil { opened(BookWindowController(book), key) } // 開いている間に、もう一度選んだなら、先の窓
      books[key]?.open()
      return nil
    } catch PDFText.Refused.locked {
      return "合言葉のかかった PDF は開けません"
    } catch PDFText.Refused.copyForbidden {
      return "写しを禁じている PDF なので、開けません"
    } catch EPUBFile.Refused.locked {
      return "鍵のかかった EPUB は開けません"
    } catch EPUBFile.Refused.tooLarge {
      return "大きすぎて開けないファイルでした"
    } catch EPUBPage.Refused.noRules {
      return "外への通信を止める準備ができなかったので、開くのをやめました。もう一度ためしてください"
    } catch {
      return "読めないファイルでした"
    }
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

  public func onboarded() async -> Bool { await driver.onboarded() }

  // MARK: 核から頼まれること

  private func coreAsks(_ method: String, _ args: [Any]) async throws -> Any? {
    switch method {
    case "sql":
      let (statement, params, mode) = try Self.sql(args)
      return try db.core(statement, params: params, mode: mode)
    case "fetch":
      return try await ServerFetch.perform(args.first as? [String: Any] ?? [:])
    case "idleSeconds":
      let idle = Idle.seconds()
      Self.debug("鼓動: 最後の操作から \(Int(min(idle, 99_999))) 秒")
      return idle
    case "windowAlive":
      return watcher.isAlive(Self.int(args, 0))
    case "watchdog":
      setWatchdog(args.first as? Bool ?? false)
      return nil
    case "indicator":
      driver.indicator(args.first as? Bool ?? false)
      onIndicator?(measuring)
      return nil
    case "overlay.attach":
      let id = Self.int(args, 0), session = args.count > 1 ? args[1] as? String ?? "" : ""
      try driver.attach(windowID: id, sessionID: session)
      overlayPanel().attach(windowID: id, sessionID: session, bounds: front.windowID == id ? FrontWindowWatcher.bounds(ofWindow: id) : nil)
      startFollowing()
      if let w = books.values.first(where: { $0.window.windowNumber == id }) { // よみりんの窓で開いた本は撮らない
        bookFlow.start(w)
        return nil
      }
      let site = driver.live?.book.site
      flow.start(insets: ReadingApps.all.first { $0.site == site }?.bodyInsets ?? BodyInsets(top: 52, bottom: 0))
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
      let (statement, params, mode) = try Self.sql(args)
      return try await db.page(statement, params: params, mode: mode)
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
      // 前のセッションの絵が遅れて畳んだ合図で、始め直したセッションの絵を畳まない
      guard args.first as? String == overlay?.sessionID else { return nil }
      Self.debug("重ねた絵: 畳んだ")
      overlay?.detach()
      followTimer?.invalidate()
      followTimer = nil
      return nil
    case "ui.send":
      guard let id = overlay?.windowID else { return ["ok": false, "error": "no-session"] }
      return try await core.invoke("fromOverlay", [args.first ?? NSNull(), id, args.count > 1 ? args[1] as? String ?? "" : ""])
    case "overlay.hit":
      let rects = (args.first as? [[String: Any]] ?? []).compactMap { d -> CGRect? in
        guard let x = d["x"] as? Double, let y = d["y"] as? Double, let w = d["w"] as? Double, let h = d["h"] as? Double else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
      }
      // 前のセッションの絵の「押せる所なし」で、いまのカードを押せなくしない
      // 終わったあとに遅れて届いた「押せる所」も受けない
      let session = args.count > 1 ? args[1] as? String : nil
      if session == overlay?.sessionID, rects.isEmpty || session == driver.sessionID { overlay?.setHits(rects) }
      return nil
    case "settings":
      // 絵が開いたときの設定と、いまの本文の枠(絵が開く前に撮れた分)
      var r = (try await core.invoke("overlaySettings", [])) as? [String: Any] ?? [:]
      bookFlow.resend()
      if let text = bookFlow.frame ?? flow.watcher.text { r["text"] = text.dict }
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

  /// 重ねている間、本の窓が前にあれば位置に合わせ、前に無ければ隠す(0.5 秒ごと)。前から外れたら絵に知らせる
  /// (離脱を挟んだページは読む速さの標本にしない)。
  private func startFollowing() {
    followTimer?.invalidate()
    var shown = true
    var left = 0
    followTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let overlay = self.overlay, let id = overlay.windowID else { return }
        // 本の中のページの一覧・目次・検索を開いている間は隠す。同じ窓のまま本の一覧に戻ったときも隠す。読み終えた画面も「本を離れた」になりうるので、フィナーレの間(4 秒)は残す
        left = self.driver.hasLeft ? left + 1 : 0
        let front = self.front.windowID == id && left < 8 && !self.driver.isAside
        overlay.follow(front ? FrontWindowWatcher.bounds(ofWindow: id) : nil)
        if front != shown {
          shown = front
          overlay.send(["type": "rs_visible", "on": front])
        }
      }
    }
  }

  private static func sql(_ args: [Any]) throws -> (String, [Any], SQLiteBridge.Mode) {
    guard let statement = args.first as? String else { throw Unknown(method: "sql") }
    let params = args.count > 1 ? (args[1] as? [Any] ?? []) : []
    let mode = SQLiteBridge.Mode(rawValue: args.count > 2 ? (args[2] as? String ?? "all") : "all") ?? .all
    return (statement, params, mode)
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
  /// 試しの記録の最初の設定(診断は全問 0 点 = θ がいちばん高い。本文を手元のサーバに送る・使われ方の要約は送らない)。
  func debugOnboard() async {
    guard !(await onboarded()) else { return }
    _ = try? await core.invoke("fromPage", [[
      "type": "complete_onboarding", "answers": [0, 0, 0, 0], "text": true, "trivia": true, "telemetry": false,
    ] as [String: Any]])
    Self.debug("試し: 最初の設定を済ませた")
  }

  /// 開発版だけ: 重ねた絵に、作ってあるクイズ・うんちく・くまを抽選なしで出させる。
  public func debugShow(_ what: String) {
    overlay?.send(["type": "rs_debug", "show": what])
  }

  /// 開発版だけ: θ を手で置く(核の SET_THETA。ストア版では核が断る)。
  public func debugTheta(_ value: Double) async {
    _ = try? await core.invoke("fromPage", [["type": "set_theta", "theta": value] as [String: Any]])
  }

  /// 開発版だけ: 画面の真ん中に重ねる窓を出し、終わりの合図を1回送る(重ねた絵の JS が動き、畳む合図が戻るかの確かめ)。
  public func overlayDemo() {
    guard let screen = NSScreen.screens.first else { return }
    let r = CGRect(x: screen.frame.midX - 400, y: screen.frame.midY - 300, width: 800, height: 600)
    overlayPanel().attach(windowID: -1, sessionID: "demo", bounds: r)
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

  static func int(_ args: [Any], _ i: Int) -> Int {
    guard args.count > i else { return 0 }
    return (args[i] as? NSNumber)?.intValue ?? 0
  }
}
