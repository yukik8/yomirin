// EPUB の中のページを、外へ何も知らせずに見せる閉じた窓(#75)。EPUB は他人が書いた Web ページの束なので、開いただけで外へ
// 知らせる絵や、動くスクリプトを入れられる。何を読んでいるかが漏れないよう、止める仕組みを重ねる(1つが抜けても次で止まる):
//   1. 読み込み口は yomirin-epub://<開くたびに変わる id>/ だけ。中身は渡された束(メモリの中)からだけ返す
//   2. CSP を全部の返事に付ける   3. WKContentRuleList で、ほかの行き先を全部止める   4. ページのスクリプトは動かさない
//   5. 移れるのは show で開いたページだけ   6. 保存場所は使い捨て
//   7. 通信は全部、行き止まりの中継へ向ける。外へのリンクを押すと、移り先を断っても WebKit が先に接続だけ張る(2・3・5 では止まらない)
//   8. 押しても、何も始めさせない(7 と同じ穴を、ページの側でもふさぐ。影の木の中のリンクは外から見分けられないので、相手によらない)
// アプリのほかの画面(yomirin://)とは、読み込み口も保存場所も分ける。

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

  /// WebKit の子のプロセスが落ちた(片付けられた)。中身のせいとは限らない
  struct Gone: Error {}

  nonisolated static let scheme = "yomirin-epub"

  /// 部品の中だけで使う。外から触れると、上の守りを外せてしまう
  let view: WKWebView
  /// 子のプロセスが落ちたら止まる。次に show したら(新しい子が始まる)戻る
  let halt = Halt()
  private let id: String
  private let files: Files
  /// 自分のスクリプトだけが動く、ページから見えない世界
  private let world = WKContentWorld.world(name: "yomirin-epub")
  /// show が頼んだ、まだ開き終えていない移り先
  private var asked: URL?
  let limit: Duration
  /// show を呼んだ回数
  private var shows = 0
  private var waiting: (navigation: WKNavigation?, done: CheckedContinuation<Void, any Error>)?

  /// sizes: 広げる前に分かる、中身の大きさ(分からなければ nil)。上限を超えるものを、広げずに断るため
  public static func open(_ source: @escaping Source, sizes: @escaping Sizes = { _ in nil }) async throws -> EPUBPage {
    try await open(source, sizes: sizes, rules: rules, limit: .seconds(20))
  }

  public typealias Sizes = @Sendable (String) -> Int?

  /// 1回の show で返す量の上限。大きい絵を何度も頼む章で、固まったりメモリを使い切ったりしないように
  nonisolated static let sizeLimit = 256 << 20

  /// limit: 開き終えるのを待つ上限、size: 1回の show で返す量の上限(変えるのはテストだけ)
  static func open(_ source: @escaping Source, sizes: @escaping Sizes = { _ in nil }, rules: String = EPUBPage.rules, limit: Duration, size: Int = sizeLimit) async throws -> EPUBPage {
    guard let list = try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: "yomirin-epub-1", encodedContentRuleList: rules) else { throw Refused.noRules }
    return EPUBPage(Files.Book(source: source, sizes: sizes, keep: size), list, limit, size)
  }

  private init(_ book: Files.Book, _ rules: WKContentRuleList, _ limit: Duration, _ size: Int) {
    self.limit = limit
    id = UUID().uuidString.lowercased()
    files = Files(id: id, book: book, headers: Self.headers(id), limit: size)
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

  /// 窓を捨てたら、頼まれて待っているものを、もう広げない
  isolated deinit { files.end() }

  /// 束の中のページを開き、読み込み終わるまで待つ(待つのを取り消せば、読み込みもやめる)。前に頼んだページがまだなら、そちらは CancellationError で終わる。
  public func show(_ path: String) async throws {
    var c = URLComponents()
    c.scheme = Self.scheme
    c.host = id
    c.path = "/" + path
    // 「..」は WebKit が先に整えるので、頼んだ移り先と合わずに断られ、終わりの知らせも来ない。ここで断る
    guard let url = c.url, files.path(url) != nil, !path.split(separator: "/").contains(where: { [".", ".."].contains($0) }) else { throw Refused.notShown }
    finish(.failure(CancellationError()))
    halt.reset()
    files.begin()
    shows += 1
    let number = shows
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { k in
        asked = url
        waiting = (view.load(URLRequest(url: url)), k)
        Task { [weak self, limit] in
          try? await Task.sleep(for: limit)
          self?.giveUp(number, Refused.tooLong)
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.giveUp(number, CancellationError()) }
    }
  }

  /// number 回目の show がまだなら、やめる。
  private func giveUp(_ number: Int, _ why: any Error) {
    guard number == shows, waiting != nil else { return }
    finish(.failure(why))
    files.end()
    view.stopLoading() // 止めないと、断ったページがあとから出る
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
  /// この Mac の中(127.0.0.1)と、となりの機器(169.254.…・fe80::…)あてだけは、中継を通らない。そこは手前の守り(止める決まり・CSP・移動の断り)だけで止める
  static func sealed(port: UInt16 = 1) -> WKWebsiteDataStore {
    let store = WKWebsiteDataStore.nonPersistent()
    var wall = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
    wall.allowFailover = false
    store.proxyConfigurations = [wall]
    return store
  }

  static let noLinks = "for (const t of ['click', 'auxclick']) addEventListener(t, e => e.preventDefault(), true)"

  /// 止める決まり。先につなぐだけ・名前を引くだけの頼み(preconnect・dns-prefetch)は CSP では止まらず、この1枚だけが止めている
  static let rules = """
    [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^\(scheme)://"}, "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}}]
    """

  /// 1回の show で返せる量と、広げられる量の残り。小さいものも 16KB と数え、頼む回数も抑える。
  final class Quota: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Int
    private var work: Int
    /// 広げる量は、返す量の 4 倍まで(範囲を分けて頼まれる音と動画は、返す量より多く広げることがある)
    init(_ n: Int) { (left, work) = (n, n * 4) }
    var isEmpty: Bool { lock.withLock { left <= 0 || work <= 0 } }
    /// 返す
    func take(_ n: Int) -> Bool { lock.withLock { Self.take(&left, n) } }
    /// 広げる
    func open(_ n: Int) -> Bool { lock.withLock { Self.take(&work, n) } }
    func close() { lock.withLock { (left, work) = (0, 0) } }
    private static func take(_ left: inout Int, _ n: Int) -> Bool {
      left -= max(n, 16 << 10)
      return left >= 0
    }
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

    /// 束から広げる所。queue の中だけで使う
    final class Book: @unchecked Sendable {
      private let source: Source
      let sizes: Sizes
      /// 範囲を分けて頼まれるもの(音・動画)を、頼まれるたびに広げ直さないよう持っておく。使った順で、合わせて keep まで
      private var kept: [(path: String, resource: Resource)] = []
      /// 1回の show で返せる量と同じ(1つの章の音を、互いに追い出して広げ直さない)
      private let keep: Int
      init(source: @escaping Source, sizes: @escaping Sizes, keep: Int = EPUBPage.sizeLimit) {
        self.keep = keep
        self.source = source
        self.sizes = sizes
      }

      func find(_ path: String, keep holds: Bool, _ quota: Quota) -> Resource? {
        if let i = kept.firstIndex(where: { $0.path == path }) {
          kept.append(kept.remove(at: i))
          return kept[kept.count - 1].resource
        }
        let size = sizes(path)
        if let size, !quota.open(size) { return nil }
        guard let r = source(path) else { return nil }
        if size == nil, !quota.open(r.data.count) { return nil }
        if holds, r.data.count <= keep {
          kept.append((path, r))
          while kept.reduce(0, { $0 + $1.resource.data.count }) > keep { kept.removeFirst() }
        }
        return r
      }

      func forget() { kept = [] }
    }

    private let id: String
    private let book: Book
    private let headers: [String: String]
    private let limit: Int
    private let queue = DispatchQueue(label: "yomirin.epub", qos: .userInitiated)
    private var running: [ObjectIdentifier: Work] = [:]
    private var quota: Quota

    init(id: String, book: Book, headers: [String: String], limit: Int = EPUBPage.sizeLimit) {
      self.id = id
      self.book = book
      self.headers = headers
      self.limit = limit
      quota = Quota(limit)
    }

    /// 次のページのぶんを数え始める。前のページが頼んでいたものは、もう広げない。
    func begin() {
      end()
      quota = Quota(limit)
    }
    /// いまのページには、もう何も返さない。
    func end() {
      quota.close()
      queue.async { [book] in book.forget() }
    }

    /// 頼みの行き先が束の中なら、その道
    func path(_ url: URL) -> String? {
      guard url.scheme == EPUBPage.scheme, url.host() == id else { return nil }
      let path = url.path(percentEncoded: false).drop { $0 == "/" }
      return path.isEmpty || path.split(separator: "/").contains("..") ? nil : String(path)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
      guard let url = task.request.url, let path = path(url) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
      let work = Work(task), range = task.request.value(forHTTPHeaderField: "Range")
      running[ObjectIdentifier(task)] = work
      queue.async { [book, quota] in
        let r = work.isStopped || quota.isEmpty ? nil : Self.reply(book, path, range, quota)
        DispatchQueue.main.async { self.answer(work, url, r) }
      }
    }

    struct Reply: Sendable {
      var resource: Resource
      /// 一部だけを返すときの Content-Range
      var part: String?
    }

    /// 返すもの。上限を超えるなら nil(大きさが分かっていれば、広げずに断る)
    private nonisolated static func reply(_ book: Book, _ path: String, _ range: String?, _ quota: Quota) -> Reply? {
      if range == nil, let n = book.sizes(path) {
        guard quota.take(n), let r = book.find(path, keep: false, quota) else { return nil }
        return Reply(resource: r)
      }
      guard var r = book.find(path, keep: range != nil, quota) else { return nil }
      let all = r.data.count, want = range.flatMap { Self.part($0, of: all) }
      if let want { r.data = r.data.subdata(in: want) }
      return quota.take(r.data.count) ? Reply(resource: r, part: want.map { "bytes \($0.lowerBound)-\($0.upperBound - 1)/\(all)" }) : nil
    }

    /// 「bytes=0-7」「bytes=100-」「bytes=-500」の範囲。読めないもの・中身の外を指すものは nil(全部を返す)。
    nonisolated static func part(_ range: String, of size: Int) -> Range<Int>? {
      guard let m = range.wholeMatch(of: /bytes=(\d{0,15})-(\d{0,15})/) else { return nil }
      switch (Int(m.1), Int(m.2)) {
      case (let from?, let to): return from < size && to ?? from >= from ? from..<min(size, (to ?? size) + 1) : nil
      case (nil, let last?): return last > 0 && size > 0 ? max(0, size - last)..<size : nil
      default: return nil
      }
    }

    private func answer(_ work: Work, _ url: URL, _ r: Reply?) {
      guard !work.isStopped else { return } // 止められた頼みに返すと、WebKit が落とす
      defer { running[ObjectIdentifier(work.task)] = nil } // 返している間に止められたことも分かるよう、最後に外す
      guard let r else { return work.task.didFailWithError(URLError(.fileDoesNotExist)) }
      var h = headers.merging(["Content-Type": r.resource.mime, "Content-Length": String(r.resource.data.count), "Accept-Ranges": "bytes"]) { $1 }
      h["Content-Range"] = r.part
      guard let response = HTTPURLResponse(url: url, statusCode: r.part == nil ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: h) else { return work.task.didFailWithError(URLError(.badServerResponse)) }
      work.task.didReceive(response)
      if !work.isStopped { work.task.didReceive(r.resource.data) }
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
  public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    halt.stop(Gone()) // 落ちた子に頼んだスクリプトの答えは、来ない
    finish(.failure(Gone()))
  }
}
