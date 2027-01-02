// ダッシュボード・最初の設定(オンボーディング)を開く窓(#74・アーキテクチャの ㉖)。拡張の画面をそのまま WebView で開き、
// chrome.runtime.sendMessage の代わりに口(ui.send)で核へ頼む。

import AppKit
import UniformTypeIdentifiers
import WebKit

@MainActor
public final class PageWindow: NSObject, NSWindowDelegate, WKUIDelegate, WKNavigationDelegate, WKDownloadDelegate {
  public enum Page: String, CaseIterable {
    case dashboard, onboarding
    var path: String { "/extension/src/\(rawValue)/\(rawValue).html" }
    var title: String { self == .dashboard ? "よみりん" : "よみりん — はじめに" }
  }

  public let page: Page
  let window: NSWindow
  public var onClose: (() -> Void)?

  public init(page: Page, assets: WebAssets, env: [String: Any], handler: @escaping NativeBridge.Handler) {
    self.page = page
    let config = WKWebViewConfiguration()
    NativeBridge.configure(config, assets: assets, env: env, handler: handler)
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1080, height: 760), configuration: config)
    window = ClosableWindow(
      contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
      backing: .buffered, defer: false
    )
    super.init()
    view.uiDelegate = self
    view.navigationDelegate = self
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
    if window.isMiniaturized { window.deminiaturize(nil) }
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

  // 書き出し(ダッシュボードの「書き出す」は <a download> で保存する)。本人が選んだ場所にだけ書く
  public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
    if navigationAction.shouldPerformDownload { return .download }
    // 画面の中の移動は yomirin://app の中だけ。https のリンク(説明のページなど)はふだんのブラウザで開く
    guard let url = navigationAction.request.url else { return .cancel }
    if url.scheme == WebAssets.scheme { return .allow }
    if url.scheme == "https" { NSWorkspace.shared.open(url) }
    return .cancel
  }

  // target="_blank" のリンク: 窓を増やさず、https ならふだんのブラウザで開く
  public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    if let url = navigationAction.request.url, url.scheme == "https" { NSWorkspace.shared.open(url) }
    return nil
  }

  public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
    download.delegate = self
  }

  public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = suggestedFilename
    panel.allowedContentTypes = [.json]
    return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
  }
}
