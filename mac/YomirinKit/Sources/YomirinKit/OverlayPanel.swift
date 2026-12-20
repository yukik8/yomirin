// 本の窓に重ねる窓(#74・アーキテクチャの ㉑㉒)。本の窓と同じ位置・大きさの、透明で前のアプリを奪わない板。
// クリックは下の本へ通す(板の ignoresMouseEvents。カードの所だけ受けるのは、クイズを出す段3(#75)から)。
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
  }

  static let url = URL(string: "\(WebAssets.origin)/apps/shared/overlay/overlay.html")!

  /// セッションの本の窓に重ねる。絵は開き直す(前のセッションの演出を持ち越さない)。
  public func attach(windowID: Int, bounds: CGRect?) {
    self.windowID = windowID
    page.load(URLRequest(url: Self.url))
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

  /// 畳む(終わりの演出のあと)。絵も空にする。
  public func detach() {
    windowID = nil
    panel.orderOut(nil)
    page.load(URLRequest(url: URL(string: "about:blank")!))
  }

  /// 核からの合図を重ねた絵へ。
  public func send(_ msg: [String: Any]) {
    let page = self.page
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
