// よみりんの Mac アプリの入口(#74)。メニューバーに常駐する(Dock には出さない)。
// 「読む」「終える」・ダッシュボード・窓の題を読む許可(画面収録)・終了。

import AppKit
import UniformTypeIdentifiers
import YomirinKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private var model: AppModel?
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let menu = NSMenu()

  func applicationDidFinishLaunching(_ notification: Notification) {
    setIcon(measuring: false)
    menu.delegate = self
    item.menu = menu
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

  // 開くたびに作り直す(前の窓が本か・計測中か・許可があるかで替わる)
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard let model else {
      menu.addItem(withTitle: "起動できませんでした", action: nil, keyEquivalent: "")
      menu.addItem(withTitle: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
      return
    }
    if model.measuring {
      menu.addItem(withTitle: "終える", action: #selector(end), keyEquivalent: "").target = self
    } else if case .book(let book) = model.front {
      menu.addItem(withTitle: "「\(book.title)」を読む", action: #selector(read), keyEquivalent: "").target = self
    } else if case .unnamed = model.front {
      // 書名は、押してから窓の帯を読んで見分ける(それまでは何も撮らない)
      menu.addItem(withTitle: "Kindle の本を読む", action: #selector(read), keyEquivalent: "").target = self
    } else {
      let i = menu.addItem(withTitle: "読む(本を前に出してから)", action: nil, keyEquivalent: "")
      i.isEnabled = false
    }
    if let book = model.frontBook { menu.addItem(book.directionItem()) }
    menu.addItem(withTitle: "PDF・EPUB を開く…", action: #selector(openBook), keyEquivalent: "").target = self
    menu.addItem(.separator())
    menu.addItem(withTitle: "ダッシュボード", action: #selector(dashboard), keyEquivalent: "").target = self
    menu.addItem(withTitle: "拡張の記録を取り込む…", action: #selector(importExport), keyEquivalent: "").target = self
    if !CGPreflightScreenCaptureAccess() {
      // 窓の題(書名)を読むのと、「読む」から終えるまで本の窓を撮って、本の見分け・めくり・本文の読み取りをするのに要る
      menu.addItem(withTitle: "画面収録の許可(本の題と、計測中の本のページを読む)…", action: #selector(askScreen), keyEquivalent: "").target = self
    }
    menu.addItem(.separator())
    menu.addItem(withTitle: "よみりんを終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
  }

  @objc private func read() {
    Task {
      guard let message = await model?.read() else { return }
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
