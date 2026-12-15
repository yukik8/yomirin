// 核の fetch を受けて送る(#74・apps/shared/shell/fetch.js)。送り先はよみりんのサーバだけ(許可の表)。
// ほかへは送らない — 核やページの JS が何を頼んでも、本文や記録がよみりんのサーバ以外へ出ない。

import Foundation

public enum ServerFetch {
  public struct Refused: Error, CustomStringConvertible {
    public let url: String
    public var description: String { "よみりんのサーバ以外へは送らない: \(url)" }
  }

  /// 送ってよい先(スキーム・ホスト・ポート)。開発版だけ、手元の uvicorn(server/README.md)も。
  static func allowed(_ url: URL) -> Bool {
    if url.scheme == "https", url.host == "reading-scaffold.vercel.app", url.port == nil { return true }
    #if DEBUG
    if url.scheme == "http", url.host == "127.0.0.1", url.port == 8787 { return true }
    #endif
    return false
  }

  /// { url, method, headers, body } → { status, headers, body }
  @MainActor
  public static func perform(_ req: [String: Any], session: URLSession = .shared) async throws -> [String: Any] {
    let raw = req["url"] as? String ?? ""
    guard let url = URL(string: raw), allowed(url), url.user == nil, url.password == nil else { throw Refused(url: raw) }
    var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    r.httpMethod = (req["method"] as? String ?? "GET").uppercased()
    for (k, v) in req["headers"] as? [String: String] ?? [:] { r.setValue(v, forHTTPHeaderField: k) }
    if let body = req["body"] as? String { r.httpBody = Data(body.utf8) }
    r.httpShouldHandleCookies = false
    let (data, response) = try await session.data(for: r)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    var headers: [String: String] = [:]
    for (k, v) in http.allHeaderFields { headers[String(describing: k).lowercased()] = String(describing: v) }
    return ["status": http.statusCode, "headers": headers, "body": String(decoding: data, as: UTF8.self)]
  }
}
