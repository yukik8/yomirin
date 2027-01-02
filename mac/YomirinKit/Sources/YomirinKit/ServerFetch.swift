// 核の fetch を受けて送る(#74・apps/shared/shell/fetch.js)。送り先はよみりんのサーバだけ(許可の表)。
// ほかへは送らない — 核やページの JS が何を頼んでも、本文や記録がよみりんのサーバ以外へ出ない。サーバが別の所への転送を
// 返しても従わない(307・308 は本文ごと送り直すので)。

import Foundation

public enum ServerFetch {
  public struct Refused: Error, CustomStringConvertible {
    public let url: String
    public var description: String { "よみりんのサーバ以外へは送らない: \(url)" }
  }

  #if DEBUG
  /// 開発版の試験用の記録(--test-profile)では、本番のサーバへ送らず、同じ道で手元の uvicorn へ送る
  /// (自分で試すときに AI の代金を本番に付けない・試験の要約を本番に混ぜない)
  @MainActor public static var localOnly = false
  #endif

  /// 送ってよい先(スキーム・ホスト・ポート)。開発版だけ、手元の uvicorn(server/README.md)も。
  static func allowed(_ url: URL) -> Bool {
    if url.scheme == "https", url.host == "reading-scaffold.vercel.app", url.port == nil { return true }
    #if DEBUG
    if url.scheme == "http", url.host == "127.0.0.1", url.port == 8787 { return true }
    #endif
    return false
  }

  /// 転送は、いま送っている所(スキーム・ホスト・ポート)の中だけ従う。ほかなら転送の返事(3xx)をそのまま受け取る。
  private final class SameServer: NSObject, URLSessionTaskDelegate {
    let url: URL
    init(_ url: URL) { self.url = url }

    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
      guard let to = request.url, to.scheme == url.scheme, to.host == url.host, to.port == url.port, to.user == nil, to.password == nil else { return nil }
      return request
    }
  }

  /// サーバへ名乗る名前。付けないと、macOS が CFNetwork と Darwin の版(OS の版が分かる)を付けて送る
  static let userAgent = "Yomirin/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0")"

  /// { url, method, headers, body } → { status, headers, body }
  @MainActor
  public static func perform(_ req: [String: Any], session: URLSession = .shared) async throws -> [String: Any] {
    let raw = req["url"] as? String ?? ""
    guard var url = URL(string: raw), allowed(url), url.user == nil, url.password == nil else { throw Refused(url: raw) }
    #if DEBUG
    if localOnly, url.scheme == "https", var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      c.scheme = "http"
      c.host = "127.0.0.1"
      c.port = 8787
      url = c.url ?? url
    }
    #endif
    return try await exchange(url, req, session: session, userAgent: userAgent)
  }

  /// 送って返事を受け取る。送り先は perform が確かめてある。
  @MainActor
  static func exchange(_ url: URL, _ req: [String: Any], session: URLSession, userAgent: String) async throws -> [String: Any] {
    var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    r.httpMethod = (req["method"] as? String ?? "GET").uppercased()
    for (k, v) in req["headers"] as? [String: String] ?? [:] { r.setValue(v, forHTTPHeaderField: k) }
    // 何も決めないと付く、端末のこと(OS の版・本人が選んだ言語の一覧)を送らない
    r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    r.setValue("ja", forHTTPHeaderField: "Accept-Language")
    if let body = req["body"] as? String { r.httpBody = Data(body.utf8) }
    r.httpShouldHandleCookies = false
    let (data, response) = try await session.data(for: r, delegate: SameServer(url))
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    var headers: [String: String] = [:]
    for (k, v) in http.allHeaderFields { headers[String(describing: k).lowercased()] = String(describing: v) }
    return ["status": http.statusCode, "headers": headers, "body": String(decoding: data, as: UTF8.self)]
  }
}
