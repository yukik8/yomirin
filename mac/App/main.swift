// よみりんの Mac アプリの入口(#74)。メニューバーに常駐する(Dock に出すのは、ダッシュボードを出している間だけ)。
// 「読む」「終える」・ダッシュボード・窓の題を読む許可(画面収録)・終了。

import AppKit
import UniformTypeIdentifiers
import YomirinKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private var model: AppModel?
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let menu = NSMenu()
  private let appMenu = NSMenu(title: "よみりん")
  private let fileMenu = NSMenu(title: "ファイル")

  func applicationDidFinishLaunching(_ notification: Notification) {
    setIcon(measuring: false)
    menu.delegate = self
    item.menu = menu
    setMainMenu()
    do {
      let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      let web = Bundle.main.resourceURL!.appending(path: "web")
      let info = Bundle.main.infoDictionary ?? [:]
      let version = info["CFBundleShortVersionString"] as? String ?? "0.0.0"
      let env: [String: Any] = [
        "version": version,
        // 出す版か(開発用の機能を隠す)。開発版のビルドだけ false。手元で組んだ Release も出す版と同じに扱う(安全な側)
        "store": !Self.debugBuild,
        "userAgent": "Yomirin/\(version) macOS/\(ProcessInfo.processInfo.operatingSystemVersionString)",
      ]
      var file = "yomirin.sqlite"
      #if DEBUG
      // 開発版だけ: 試しの記録(本人の記録・θ を動かさない)。外からの合図で読む・終える・θ を置ける(下の listenDebug)
      let test = CommandLine.arguments.contains("--test-profile")
      if test { file = "yomirin-test.sqlite" }
      ServerFetch.localOnly = test
      #endif
      let m = try AppModel(webRoot: web, database: support.appending(path: "Yomirin/\(file)"), env: env)
      m.onInDock = { on in
        NSApp.setActivationPolicy(on ? .regular : .accessory)
        guard on else { return }
        // これだけでは、上のメニューが前のアプリのまま残る。自分のメニューを1度引っ込めて出すと替わる(よみりんの分だけで、ほかのアプリには効かない)
        NSMenu.setMenuBarVisible(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { NSMenu.setMenuBarVisible(true) }
      }
      m.onIndicator = { [weak self] on in self?.setIcon(measuring: on) }
      #if DEBUG
      m.testProfile = test
      if test { listenDebug(m) }
      #endif
      try m.start()
      model = m
      #if DEBUG
      // 開発版だけ: 起動してすぐダッシュボードを開く(画面の確かめ用)
      if CommandLine.arguments.contains("--dashboard") { m.open(.dashboard) }
      if CommandLine.arguments.contains("--overlay-demo") { m.overlayDemo() }
      #endif
    } catch {
      NSLog("yomirin: 起動できない: %@", String(describing: error))
    }
  }

  #if DEBUG
  /// 試しの記録のときだけ、外からの合図(Distributed Notification)を受ける: 読む・終える・θ(0〜8)。
  /// 名前だけで渡す(サンドボックスのアプリには userInfo が届かない)。
  private func listenDebug(_ m: AppModel) {
    let center = DistributedNotificationCenter.default()
    let prefix = "io.github.yukik8.yomirin.debug."
    let names = ["read", "end", "show.quiz", "show.trivia", "show.peek", "show.finale", "show.paced"] + (0...8).map { "theta.\($0)" }
    for name in names {
      center.addObserver(forName: Notification.Name(prefix + name), object: nil, queue: .main) { [weak m] _ in
        MainActor.assumeIsolated {
          guard let m else { return }
          NSLog("yomirin: 試し: 合図 %@", name)
          switch name {
          case "read": Task { _ = await m.read() }
          case "end": Task { await m.end() }
          case let n where n.hasPrefix("show."): m.debugShow(String(n.dropFirst("show.".count)))
          default: if let n = Double(name.dropFirst("theta.".count)) { Task { await m.debugTheta(n) } }
          }
        }
      }
    }
  }

  static let debugBuild = true
  #else
  static let debugBuild = false
  #endif

  private func setIcon(measuring: Bool) {
    let name = measuring ? "book.fill" : "book"
    let image = NSImage(systemSymbolName: name, accessibilityDescription: measuring ? "よみりん(計測中)" : "よみりん")
    image?.isTemplate = true
    item.button?.image = image
  }

  /// もう一度開かれた。アイコンが見えるかどうかに関わらず、いつもダッシュボードを出す
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    model?.reopen()
    return false
  }

  /// 上のメニュー(ダッシュボードを出している間だけ見える)。メニューバーのアイコンのメニューと同じことに届く
  private func setMainMenu() {
    let main = NSMenu()
    for m in [appMenu, fileMenu] {
      m.delegate = self
      let i = NSMenuItem(title: m.title, action: nil, keyEquivalent: "")
      i.submenu = m
      main.addItem(i)
    }
    NSApp.mainMenu = main
  }

  // 開くたびに作り直す(前の窓が本か・計測中か・許可があるかで替わる)
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard let model else {
      menu.addItem(withTitle: "起動できませんでした", action: nil, keyEquivalent: "")
      if menu !== fileMenu { addQuit(menu, "終了") }
      return
    }
    switch menu {
    case appMenu:
      addSettings(menu)
      menu.addItem(.separator())
      addQuit(menu, "よみりんを終了")
    case fileMenu:
      // 前にあるのはダッシュボードなので、最後に前にあった本を読む
      addReading(menu, model, model.nextBook, #selector(readNext))
      menu.addItem(.separator())
      menu.addItem(withTitle: "ダッシュボード", action: #selector(dashboard), keyEquivalent: "").target = self
    default:
      addReading(menu, model, model.front, #selector(read))
      menu.addItem(.separator())
      menu.addItem(withTitle: "ダッシュボード", action: #selector(dashboard), keyEquivalent: "").target = self
      addSettings(menu)
      menu.addItem(.separator())
      addQuit(menu, "よみりんを終了")
    }
  }

  private func addReading(_ menu: NSMenu, _ model: AppModel, _ front: FrontState, _ read: Selector) {
    if model.measuring {
      menu.addItem(withTitle: "終える", action: #selector(end), keyEquivalent: "").target = self
    } else if case .book(let book) = front {
      menu.addItem(withTitle: "「\(book.title)」を読む", action: read, keyEquivalent: "").target = self
    } else if case .unnamed = front {
      // 書名は、押してから窓の帯を読んで見分ける(それまでは何も撮らない)
      menu.addItem(withTitle: "Kindle の本を読む", action: read, keyEquivalent: "").target = self
    } else {
      let i = menu.addItem(withTitle: "読む(本を前に出してから)", action: nil, keyEquivalent: "")
      i.isEnabled = false
    }
    if let book = model.frontBook { menu.addItem(book.directionItem()) }
    menu.addItem(withTitle: "PDF・EPUB を開く…", action: #selector(openBook), keyEquivalent: "").target = self
  }

  private func addSettings(_ menu: NSMenu) {
    menu.addItem(withTitle: "拡張の記録を取り込む…", action: #selector(importExport), keyEquivalent: "").target = self
    if !CGPreflightScreenCaptureAccess() {
      // 窓の題(書名)を読むのと、「読む」から終えるまで本の窓を撮って、本の見分け・めくり・本文の読み取りをするのに要る
      menu.addItem(withTitle: "画面収録の許可(本の題と、計測中の本のページを読む)…", action: #selector(askScreen), keyEquivalent: "").target = self
    }
  }

  private func addQuit(_ menu: NSMenu, _ title: String) {
    menu.addItem(withTitle: title, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  }

  @objc private func read() { start { await $0.read() } }
  @objc private func readNext() { start { await $0.readNext() } }

  /// 始める。始められなければ、その一言を出す
  private func start(_ read: @escaping (AppModel) async -> String?) {
    Task {
      guard let model, let message = await read(model) else { return }
      let alert = NSAlert()
      alert.messageText = message
      NSApp.activate()
      alert.runModal()
    }
  }

  @objc private func end() {
    Task { await model?.end() }
  }

  @objc private func dashboard() {
    model?.open(.dashboard)
  }

  @objc private func openBook() {
    NSApp.activate()
    let panel = NSOpenPanel()
    panel.message = "読む PDF か EPUB を選んでください"
    panel.allowedContentTypes = [.pdf, .epub]
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url, let model else { return }
    Task {
      let message = await model.openBook(url)
      url.stopAccessingSecurityScopedResource() // 中身はもう開いてある(閉じるまで読める)。選んだファイルに触れる許可を返す
      guard let message else { return }
      let alert = NSAlert()
      alert.messageText = message
      NSApp.activate()
      alert.runModal()
    }
  }

  @objc private func importExport() {
    NSApp.activate()
    let panel = NSOpenPanel()
    panel.message = "拡張のダッシュボードの「書き出す」で保存した JSON を選んでください"
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url, let model else { return }
    Task {
      let message = await model.importExport(from: url)
      let alert = NSAlert()
      alert.messageText = message
      alert.runModal()
    }
  }

  @objc private func askScreen() {
    _ = CGRequestScreenCaptureAccess()
  }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
