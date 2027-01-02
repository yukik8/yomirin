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
  /// 束の中の道(先頭の / は無し・% は戻したもの)から中身を返す。無ければ nil。画面の列の外で、1つずつ呼ぶ
  public typealias Source = @Sendable (String) -> Resource?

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

  /// 1回の show で返す量の上限。大きい絵を何度も頼む章で、固まったりメモリを使い切ったりしないように
  nonisolated static let sizeLimit = 256 << 20

  /// limit: 開き終えるのを待つ上限、size: 1回の show で返す量の上限(変えるのはテストだけ)
  static func open(_ source: @escaping Source, rules: String = EPUBPage.rules, limit: Duration, size: Int = sizeLimit) async throws -> EPUBPage {
    guard let list = try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: "yomirin-epub-1", encodedContentRuleList: rules) else { throw Refused.noRules }
    return EPUBPage(source, list, limit, size)
  }

  private init(_ source: @escaping Source, _ rules: WKContentRuleList, _ limit: Duration, _ size: Int) {
    self.limit = limit
    id = UUID().uuidString.lowercased()
    files = Files(id: id, source: source, headers: Self.headers(id), limit: size)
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
    // 「..」は WebKit が先に整えるので、頼んだ移り先と合わずに断られ、終わりの知らせも来ない。ここで断る
    guard let url = c.url, files.path(url) != nil, !path.split(separator: "/").contains(where: { [".", ".."].contains($0) }) else { throw Refused.notShown }
    finish(.failure(CancellationError()))
    files.begin()
    try await withCheckedThrowingContinuation { k in
      asked = url
      let n = view.load(URLRequest(url: url))
      waiting = (n, k)
      Task { [weak self, limit] in
        try? await Task.sleep(for: limit)
        guard let self, let w = waiting, w.navigation === n else { return }
        finish(.failure(Refused.tooLong))
        files.end()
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

  /// 1回の show で返せる量の残り。小さいものも 16KB と数え、頼む回数も抑える。
  final class Quota: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    init(_ n: Int) { left = n }
    var isEmpty: Bool { lock.withLock { left <= 0 } }
    func take(_ n: Int) -> Bool {
      lock.withLock {
        left -= max(n, 16 << 10)
        return left >= 0
      }
    }
    func close() { lock.withLock { left = 0 } }
  }

  /// 読み込み口。束の中のものだけを返す。広げるのは画面の列の外で、1つずつ。
  final class Files: NSObject, WKURLSchemeHandler {
    private final class Work: @unchecked Sendable {
      let task: any WKURLSchemeTask // 画面の列でだけ触る
      let lock = NSLock()
      private var stopped = false
      init(_ t: any WKURLSchemeTask) { task = t }
      var isStopped: Bool { lock.withLock { stopped } }
      func stop() { lock.withLock { stopped = true } }
    }

    private let id: String
    private let source: Source
    private let headers: [String: String]
    private let limit: Int
    private let queue = DispatchQueue(label: "yomirin.epub", qos: .userInitiated)
    private var running: [ObjectIdentifier: Work] = [:]
    private var quota: Quota

    init(id: String, source: @escaping Source, headers: [String: String], limit: Int = EPUBPage.sizeLimit) {
      self.id = id
      self.source = source
      self.headers = headers
      self.limit = limit
      quota = Quota(limit)
    }

    /// 次のページのぶんを数え始める。前のページが頼んでいたものは、もう広げない。
    func begin() {
      quota.close()
      quota = Quota(limit)
    }
    /// いまのページには、もう何も返さない。
    func end() { quota.close() }

    /// 頼みの行き先が束の中なら、その道
    func path(_ url: URL) -> String? {
      guard url.scheme == EPUBPage.scheme, url.host() == id else { return nil }
      let path = url.path(percentEncoded: false).drop { $0 == "/" }
      return path.isEmpty || path.split(separator: "/").contains("..") ? nil : String(path)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
      guard let url = task.request.url, let path = path(url) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
      let work = Work(task)
      running[ObjectIdentifier(task)] = work
      queue.async { [source, quota] in
        var r = work.isStopped || quota.isEmpty ? nil : source(path)
        if let n = r?.data.count, !quota.take(n) { r = nil }
        DispatchQueue.main.async { [r] in self.answer(work, url, r) }
      }
    }

    private func answer(_ work: Work, _ url: URL, _ r: Resource?) {
      guard !work.isStopped else { return } // 止められた頼みに返すと、WebKit が落とす
      running[ObjectIdentifier(work.task)] = nil
      guard let r else { return work.task.didFailWithError(URLError(.fileDoesNotExist)) }
      let h = headers.merging(["Content-Type": r.mime, "Content-Length": String(r.data.count)]) { $1 }
      guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: h) else { return work.task.didFailWithError(URLError(.badServerResponse)) }
      work.task.didReceive(response)
      if !work.isStopped { work.task.didReceive(r.data) }
      if !work.isStopped { work.task.didFinish() }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { running.removeValue(forKey: ObjectIdentifier(task))?.stop() }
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
