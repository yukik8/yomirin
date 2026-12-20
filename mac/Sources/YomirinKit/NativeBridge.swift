// WebView の JS から殻を呼ぶ口(#74)。JS は __native.call(method, ...args) → Promise で呼び、殻は handler で答える
// (apps/shared/shell/native.js)。文書の読み込みの最初に __native と __yomirin(版・ストア版か・素性)を置く。

import Foundation
import WebKit

@MainActor
public final class NativeBridge: NSObject, WKScriptMessageHandlerWithReply {
  public typealias Handler = @MainActor (_ method: String, _ args: [Any]) async throws -> Any?
  public static let name = "native"

  private let handler: Handler

  public init(handler: @escaping Handler) {
    self.handler = handler
  }

  /// WebView の設定に、yomirin:// の読み込み口と __native を差し込む。
  public static func configure(_ config: WKWebViewConfiguration, assets: WebAssets, env: [String: Any], handler: @escaping Handler) {
    config.setURLSchemeHandler(assets, forURLScheme: WebAssets.scheme)
    install(on: config.userContentController, env: env, handler: handler)
  }

  /// __native と __yomirin だけを差し込む(読み込み口は別に置くとき。SwiftUI の WebPage)。
  public static func install(on controller: WKUserContentController, env: [String: Any], handler: @escaping Handler) {
    let bridge = NativeBridge(handler: handler)
    controller.addScriptMessageHandler(bridge, contentWorld: .page, name: name)
    controller.addUserScript(WKUserScript(source: bootstrap(env: env), injectionTime: .atDocumentStart, forMainFrameOnly: true))
  }

  static func bootstrap(env: [String: Any]) -> String {
    let json = (try? JSONSerialization.data(withJSONObject: env)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    return """
    globalThis.__yomirin = Object.freeze(\(json));
    globalThis.__native = Object.freeze({
      call: (method, ...args) => window.webkit.messageHandlers.\(name).postMessage({ method, args: JSON.parse(JSON.stringify(args)) }),
    });
    // 画面の JS のエラーを殻の記録(log)へ。文言だけ(本文や記録は渡さない)
    const __report = (m) => globalThis.__native.call('log', String(m).slice(0, 300)).catch(() => {});
    addEventListener('error', (e) => __report(e.message + ' @ ' + (e.filename || '').split('/').slice(-2).join('/') + ':' + e.lineno));
    addEventListener('unhandledrejection', (e) => __report('unhandled: ' + (e.reason?.message ?? e.reason)));
    """
  }

  public func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage,
    replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
  ) {
    guard let body = message.body as? [String: Any], let method = body["method"] as? String else {
      replyHandler(nil, "呼び方が違う")
      return
    }
    let args = body["args"] as? [Any] ?? []
    let handler = self.handler
    Task { @MainActor in
      do {
        replyHandler(try await handler(method, args), nil)
      } catch {
        replyHandler(nil, String(describing: error))
      }
    }
  }
}
