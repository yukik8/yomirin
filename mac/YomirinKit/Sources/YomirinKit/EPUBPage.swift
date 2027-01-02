// EPUB の中のページを、外へ何も知らせずに見せる閉じた窓(#75)。EPUB は他人が書いた Web ページの束なので、開いただけで外へ
// 知らせる絵や、動くスクリプトを入れられる。何を読んでいるかが漏れないよう、止める仕組みを重ねる(1つが抜けても次で止まる):
//   1. 読み込み口は yomirin-epub://<開くたびに変わる id>/ だけ。中身は渡された束(メモリの中)からだけ返す
//   2. CSP を全部の返事に付ける   3. WKContentRuleList で、ほかの行き先を全部止める   4. ページのスクリプトは動かさない
//   5. 移れるのは show で開いたページだけ   6. 保存場所は使い捨て
//   7. 通信は全部、行き止まりの中継へ向ける。外へのリンクを押すと、移り先を断っても WebKit が先に接続だけ張る(2・3・5 では止まらない)
//   8. 押しても、何も始めさせない(7 と同じ穴を、ページの側でもふさぐ。影の木の中のリンクは外から見分けられないので、相手によらない)
// まだ画面にはつないでいない。アプリのほかの画面(yomirin://)とは、読み込み口も保存場所も分ける。

import Foundation
import Network
import WebKit

@MainActor
public final class EPUBPage: NSObject {
  public struct Resource: Sendable {
    public var data: Data
    public var mime: String
    public init(data: Data, mime: String) {
      self.data = data
      self.mime = mime
    }
  }
  /// 束の中の道(先頭の / は無し・% は戻したもの)から中身を返す。無ければ nil
  public typealias Source = @MainActor (String) -> Resource?

  public enum Refused: Error, Equatable {
    /// 止める決まりを組めなかった(守りが減ったままでは開かない)
    case noRules
    /// 束に無い・開けなかった
    case notShown
    /// 上限までに開き終えなかった(もう一度頼めば開けるかもしれない)
    case tooLong
  }

  nonisolated static let scheme = "yomirin-epub"

  /// 部品の中だけで使う。外から触れると、上の守りを外せてしまう
  let view: WKWebView
  private let id: String
  private let files: Files
  /// 自分のスクリプトだけが動く、ページから見えない世界
  private let world = WKContentWorld.world(name: "yomirin-epub")
  /// show が頼んだ、まだ開き終えていない移り先
  private var asked: URL?
  let limit: Duration
  private var waiting: (navigation: WKNavigation?, done: CheckedContinuation<Void, any Error>)?

  public static func open(_ source: @escaping Source) async throws -> EPUBPage {
    try await open(source, rules: rules, limit: .seconds(20))
  }

  /// limit: 開き終えるのを待つ上限(変えるのはテストだけ)
  static func open(_ source: @escaping Source, rules: String = EPUBPage.rules, limit: Duration) async throws -> EPUBPage {
    guard let list = try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: "yomirin-epub-1", encodedContentRuleList: rules) else { throw Refused.noRules }
    return EPUBPage(source, list, limit)
  }

  private init(_ source: @escaping Source, _ rules: WKContentRuleList, _ limit: Duration) {
    self.limit = limit
    id = UUID().uuidString.lowercased()
    files = Files(id: id, source: source, headers: Self.headers(id))
    let c = WKWebViewConfiguration()
    c.setURLSchemeHandler(files, forURLScheme: Self.scheme)
    c.websiteDataStore = Self.sealed()
    c.userContentController.add(rules)
    c.userContentController.addUserScript(WKUserScript(source: Self.noLinks, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
    c.defaultWebpagePreferences.allowsContentJavaScript = false
    c.preferences.javaScriptCanOpenWindowsAutomatically = false
    c.preferences.isFraudulentWebsiteWarningEnabled = false // 行き先を外の一覧と照らさせない
    c.mediaTypesRequiringUserActionForPlayback = .all
    c.allowsAirPlayForMediaPlayback = false
    view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: c)
    super.init()
    view.navigationDelegate = self
    view.uiDelegate = self
    view.allowsLinkPreview = false
    view.allowsBackForwardNavigationGestures = false
  }

  /// 束の中のページを開き、読み込み終わるまで待つ。前に頼んだページがまだなら、そちらは CancellationError で終わる。
  public func show(_ path: String) async throws {
    var c = URLComponents()
    c.scheme = Self.scheme
    c.host = id
    c.path = "/" + path
    guard let url = c.url, files.find(url) != nil else { throw Refused.notShown }
    finish(.failure(CancellationError()))
    try await withCheckedThrowingContinuation { k in
      asked = url
      let n = view.load(URLRequest(url: url))
      waiting = (n, k)
      Task { [weak self, limit] in
        try? await Task.sleep(for: limit)
        guard let self, let w = waiting, w.navigation === n else { return }
        finish(.failure(Refused.tooLong))
        view.stopLoading() // 止めないと、断ったページがあとから出る
      }
    }
  }

  /// 自分のスクリプトを、ページから見えない世界で動かす。
  func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
    try await view.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: world)
  }

  /// その読み込みが終わった。前に頼んだページのものなら、いまのページの終わりとしない。
  private func finish(_ n: WKNavigation?, _ r: Result<Void, any Error>) {
    if let w = waiting, w.navigation === n { finish(r) }
  }

  private func finish(_ r: Result<Void, any Error>) {
    guard let w = waiting else { return }
    waiting = nil
    asked = nil
    w.done.resume(with: r)
  }

  // MARK: 止める決まり

  static func headers(_ id: String) -> [String: String] {
    let own = "\(scheme)://\(id)"
    return [
      "Content-Security-Policy": [
        "default-src 'none'", "img-src \(own) data:", "style-src \(own) 'unsafe-inline'", "font-src \(own) data:", "media-src \(own)",
        "script-src 'none'", "connect-src 'none'", "frame-src 'none'", "object-src 'none'", "form-action 'none'", "base-uri 'none'",
      ].joined(separator: "; "),
      "Referrer-Policy": "no-referrer",
      "X-Content-Type-Options": "nosniff",
      "X-DNS-Prefetch-Control": "off",
      "Cache-Control": "no-store",
    ]
  }

  /// 使い捨ての保存場所。通信は全部、だれも聞いていない中継へ向ける(名前を引くのも中継の仕事なので、引かれない)。
  /// この Mac の中(127.0.0.1)あてだけは、中継を通らない
  static func sealed(port: UInt16 = 1) -> WKWebsiteDataStore {
    let store = WKWebsiteDataStore.nonPersistent()
    var wall = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
    wall.allowFailover = false
    store.proxyConfigurations = [wall]
    return store
  }

  static let noLinks = "for (const t of ['click', 'auxclick']) addEventListener(t, e => e.preventDefault(), true)"

  static let rules = """
    [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^\(scheme)://"}, "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}}]
    """

  /// 読み込み口。束の中のものだけを返す。
  final class Files: NSObject, WKURLSchemeHandler {
    private let id: String
    private let source: Source
    private let headers: [String: String]

    init(id: String, source: @escaping Source, headers: [String: String]) {
      self.id = id
      self.source = source
      self.headers = headers
    }

    func find(_ url: URL) -> Resource? {
      guard url.scheme == EPUBPage.scheme, url.host() == id else { return nil }
      let path = url.path(percentEncoded: false).drop { $0 == "/" }
      guard !path.isEmpty, !path.split(separator: "/").contains("..") else { return nil }
      return source(String(path))
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
      guard let url = task.request.url, let r = find(url) else {
        task.didFailWithError(URLError(.fileDoesNotExist))
        return
      }
      let h = headers.merging(["Content-Type": r.mime, "Content-Length": String(r.data.count)]) { $1 }
      guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: h) else {
        task.didFailWithError(URLError(.badServerResponse))
        return
      }
      task.didReceive(response)
      task.didReceive(r.data)
      task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
  }
}

extension EPUBPage: WKNavigationDelegate, WKUIDelegate {
  /// 移れるのは、show で頼んだページへ、開き終えるまでだけ。リンク・自動の移動・枠の中の移動・ダウンロードは断る
  public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard !action.shouldPerformDownload, action.targetFrame?.isMainFrame == true, let url = action.request.url, url == asked else { return .cancel }
    return .allow
  }

  public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
    response.canShowMIMEType ? .allow : .cancel
  }

  public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

  public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(navigation, .success(())) }
  public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finish(navigation, .failure(Refused.notShown)) }
  public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finish(navigation, .failure(Refused.notShown)) }
  public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(Refused.notShown)) }
}
