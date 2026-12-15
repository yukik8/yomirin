// 本の窓に重ねる窓(#74・アーキテクチャの ㉑㉒)。本の窓と同じ位置・大きさの、透明で前のアプリを奪わない板。
// クリックは下の本へ通す(カードの所だけ受けるのは、クイズを出す段3(#75)から)。中は WKWebView で
// apps/shared/overlay/overlay.html を開き、核からの合図を __overlay(msg) で渡す。読書アプリには何もしない(不変条件 1)。

import AppKit
import WebKit

@MainActor
public final class OverlayPanel {
  private let panel: NSPanel
  private let web: WKWebView
  /// 重ねている本の窓 id(重ねていなければ nil)。
  public private(set) var windowID: Int?

  public init(assets: WebAssets, env: [String: Any], handler: @escaping NativeBridge.Handler) {
    let config = WKWebViewConfiguration()
    NativeBridge.configure(config, assets: assets, env: env, handler: handler)
    web = WKWebView(frame: .zero, configuration: config)
    // 透明に描く(WKWebView の背景を塗らない)。drawsBackground は公開の API ではないが、macOS で WKWebView を
    // 透明にする手段がほかに無い。段5(#77)の審査で問われたら見直す
    web.setValue(false, forKey: "drawsBackground")
    web.underPageBackgroundColor = .clear
    panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.contentView = web
    web.load(URLRequest(url: URL(string: "\(WebAssets.origin)/apps/shared/overlay/overlay.html")!))
  }

  /// セッションの本の窓に重ねる。
  public func attach(windowID: Int, bounds: CGRect?) {
    self.windowID = windowID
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

  /// 畳む(終わりの演出のあと)。
  public func detach() {
    windowID = nil
    panel.orderOut(nil)
  }

  /// 核からの合図を重ねた絵へ。
  public func send(_ msg: [String: Any]) {
    web.callAsyncJavaScript("globalThis.__overlay?.(msg)", arguments: ["msg": msg], in: nil, in: .page) { _ in }
  }

  /// CGWindowList の座標(左上が原点)を AppKit の座標(左下が原点)に直す。
  static func frame(for bounds: CGRect) -> NSRect {
    let height = NSScreen.screens.first?.frame.height ?? 0
    return NSRect(x: bounds.minX, y: height - bounds.maxY, width: bounds.width, height: bounds.height)
  }
}
