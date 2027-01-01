// 本の窓に重ねる窓(#74・アーキテクチャの ㉑㉒)。本の窓と同じ位置・大きさの、透明で前のアプリを奪わない板。
// クリックは下の本へ通す(板の ignoresMouseEvents)。絵が「押せる所」(クイズ・フィナーレの間は窓全体、うんちくとくまは
// 角のカード)を知らせてきたら、カーソルがそこにある間だけクリックを受ける(カーソルの位置を 0.1 秒ごとに見る。
// ほかのアプリの入力は見ない)。
// 中は SwiftUI の WebView(WebPage)で apps/shared/overlay/overlay.html を開き、核からの合図を __overlay(msg) で渡す。
// 描くのは読書中の演出(overlay.js)。セッションごとに開き直す(拡張で content script をセッションごとに入れるのと同じ)。
// 背景を透かすのは公開の webViewContentBackground(.hidden)(macOS 26)。前は WKWebView の非公開の drawsBackground だった。
// 読書アプリには何もしない(不変条件 1)。

import AppKit
import SwiftUI
import WebKit

@MainActor
public final class OverlayPanel {
  private let panel: NSPanel
  private let page: WebPage
  /// 重ねている本の窓 id(重ねていなければ nil)。
  public private(set) var windowID: Int?
  /// いま重ねている絵のセッション(前の絵から遅れて届いた合図を見分ける)。
  public private(set) var sessionID: String?
  /// 押せる所(板の中の pt・左上が原点)
  private var hits: [CGRect] = []
  private var hitTimer: Timer?

  public init(assets: WebAssets, env: [String: Any], handler: @escaping NativeBridge.Handler) {
    var config = WebPage.Configuration()
    if let scheme = URLScheme(WebAssets.scheme) {
      config.urlSchemeHandlers[scheme] = WebAssetsSchemeHandler(assets: assets)
    }
    NativeBridge.install(on: config.userContentController, env: env, handler: handler)
    page = WebPage(configuration: config)

    panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    let host = NSHostingView(rootView: WebView(page).webViewContentBackground(.hidden))
    host.layer?.backgroundColor = .clear
    panel.contentView = host
    watchPage()
  }

  /// 絵の WebView が落ちたら、押せる所を消す(絵は「押せる所なし」を送れない)。次に重ねるときに読み込み直す。
  private func watchPage() {
    let page = page
    Task { [weak self] in
      while self != nil {
        do {
          for try await _ in page.navigations {}
        } catch WebPage.NavigationError.webContentProcessTerminated {
          self?.pageDied()
        } catch {}
        try? await Task.sleep(for: .milliseconds(200)) // 流れは失敗で切れるので、つなぎ直す
      }
    }
  }

  func pageDied() {
    AppModel.debug("重ねた絵: WebView が落ちた")
    setHits([])
  }

  /// クリックを受ける所があるか(テスト用)
  var clickable: Bool { !hits.isEmpty || !panel.ignoresMouseEvents }

  /// どのセッションの絵かは URL の s で渡す(絵は、殻への合図と頼みにこれを添える)。
  static func url(session: String) -> URL {
    URL(string: "\(WebAssets.origin)/apps/shared/overlay/overlay.html")!.appending(queryItems: [URLQueryItem(name: "s", value: session)])
  }

  /// セッションの本の窓に重ねる。絵は開き直す(前のセッションの演出を持ち越さない)。
  public func attach(windowID: Int, sessionID: String, bounds: CGRect?) {
    self.windowID = windowID
    self.sessionID = sessionID
    setHits([])
    page.load(URLRequest(url: Self.url(session: sessionID)))
    follow(bounds)
  }

  /// 本の窓の位置に合わせる。nil なら隠す(離れた・閉じた)。
  public func follow(_ bounds: CGRect?) {
    guard windowID != nil, let bounds, bounds.width > 0 else {
      panel.orderOut(nil)
      return
    }
    panel.setFrame(Self.frame(for: bounds), display: true)
    panel.orderFrontRegardless()
  }

  /// 押せる所を替える。空なら、クリックはすべて下の本へ。
  public func setHits(_ rects: [CGRect]) {
    hits = rects
    hitTimer?.invalidate()
    hitTimer = nil
    guard !rects.isEmpty else {
      panel.ignoresMouseEvents = true
      return
    }
    updateHit()
    hitTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.updateHit() }
    }
  }

  private func updateHit() {
    let f = panel.frame
    let m = NSEvent.mouseLocation
    let p = CGPoint(x: m.x - f.minX, y: f.maxY - m.y)
    let inside = panel.isVisible && hits.contains { $0.contains(p) }
    if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
  }

  /// 畳む(終わりの演出のあと)。絵も空にする。
  public func detach() {
    setHits([])
    windowID = nil
    sessionID = nil
    panel.orderOut(nil)
    page.load(URLRequest(url: URL(string: "about:blank")!))
  }

  /// 核からの合図を重ねた絵へ。
  public func send(_ msg: [String: Any]) {
    let page = self.page
    let msg = msg.merging(["session": sessionID ?? ""]) { $1 }
    let json = String(data: (try? JSONSerialization.data(withJSONObject: msg)) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
    Task { @MainActor in
      _ = try? await page.callJavaScript("globalThis.__overlay?.(JSON.parse(msg))", arguments: ["msg": json], contentWorld: .page)
    }
  }

  /// CGWindowList の座標(左上が原点)を AppKit の座標(左下が原点)に直す。
  static func frame(for bounds: CGRect) -> NSRect {
    let height = NSScreen.screens.first?.frame.height ?? 0
    return NSRect(x: bounds.minX, y: height - bounds.maxY, width: bounds.width, height: bounds.height)
  }
}
