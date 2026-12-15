// ダッシュボード・最初の設定(オンボーディング)を開く窓(#74・アーキテクチャの ㉖)。拡張の画面をそのまま WebView で開き、
// chrome.runtime.sendMessage の代わりに口(ui.send)で核へ頼む。

import AppKit
import WebKit

@MainActor
public final class PageWindow: NSObject, NSWindowDelegate, WKUIDelegate {
  public enum Page: String, CaseIterable {
    case dashboard, onboarding
    var path: String { "/extension/src/\(rawValue)/\(rawValue).html" }
    var title: String { self == .dashboard ? "よみりん" : "よみりん — はじめに" }
  }

  public let page: Page
  private let window: NSWindow
  public var onClose: (() -> Void)?

  public init(page: Page, assets: WebAssets, env: [String: Any], handler: @escaping NativeBridge.Handler) {
    self.page = page
    let config = WKWebViewConfiguration()
    NativeBridge.configure(config, assets: assets, env: env, handler: handler)
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1080, height: 760), configuration: config)
    window = NSWindow(
      contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
      backing: .buffered, defer: false
    )
    super.init()
    view.uiDelegate = self
    window.title = page.title
    window.contentView = view
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.setFrameAutosaveName("yomirin.\(page.rawValue)")
    window.center()
    view.load(URLRequest(url: URL(string: WebAssets.origin + page.path)!))
  }

  public func show() {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }

  public func reload() {
    (window.contentView as? WKWebView)?.reload()
  }

  public func windowWillClose(_ notification: Notification) {
    onClose?()
  }

  // ページの window.close()(オンボーディングの「閉じる」)
  public func webViewDidClose(_ webView: WKWebView) {
    window.close()
  }
}
