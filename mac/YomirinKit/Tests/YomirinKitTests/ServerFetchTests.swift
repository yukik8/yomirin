import Foundation
import Network
import Synchronization
import Testing
@testable import YomirinKit

/// 通信しない作りもののサーバ: /quiz?to=… は 307 で転送し、ほかは自分の URL を本文にして返す
final class FakeServer: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let url = request.url!
    let to = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "to" }?.value
    let response = HTTPURLResponse(url: url, statusCode: to == nil ? 200 : 307, httpVersion: nil, headerFields: to.map { ["Location": $0] })!
    if let to { client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: to)!), redirectResponse: response) }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if to == nil { client?.urlProtocol(self, didLoad: Data(url.absoluteString.utf8)) }
    client?.urlProtocolDidFinishLoading(self)
  }
}

/// 手元の受け口(この Mac の中だけ)。届いたヘッダを残し、/from は /to へ 307 で転送する
final class LocalServer: Sendable {
  private let listener: NWListener
  private let heard = Mutex<[String]>([])
  var requests: [String] { heard.withLock { $0 } }
  private let met = Mutex(0)
  /// つながれた回数(何も頼まずにつなぐだけのものも数える)
  var connections: Int { met.withLock { $0 } }

  /// 道ごとに返す中身(無ければ空)
  private let files: [String: String]

  init(_ files: [String: String] = [:]) throws {
    self.files = files
    let p = NWParameters.tcp
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: p)
  }

  func start() async throws -> UInt16 {
    listener.newConnectionHandler = { [weak self] c in
      self?.met.withLock { $0 += 1 }
      c.start(queue: .global())
      self?.read(c, Data())
    }
    return try await withCheckedThrowingContinuation { k in
      listener.stateUpdateHandler = { [listener] state in
        switch state {
        case .ready:
          listener.stateUpdateHandler = nil
          k.resume(returning: listener.port!.rawValue)
        case .failed(let e):
          listener.stateUpdateHandler = nil
          k.resume(throwing: e)
        default: break
        }
      }
      listener.start(queue: .global())
    }
  }

  func stop() { listener.cancel() }

  private func read(_ c: NWConnection, _ before: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
      let all = before + (data ?? Data())
      guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
        if !done, error == nil { self?.read(c, all) } else { c.cancel() }
        return
      }
      let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
      let length = head.lowercased().components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
        .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
      guard all.count - end.upperBound >= length else {
        if !done, error == nil { self?.read(c, all) } else { c.cancel() }
        return
      }
      self?.heard.withLock { $0.append(head) }
      let reply = head.hasPrefix("POST /from ") ? "307 Temporary Redirect\r\nLocation: /to" : "200 OK"
      let body = self?.files[head.split(separator: " ").dropFirst().first.map(String.init) ?? ""] ?? ""
      c.send(content: Data("HTTP/1.1 \(reply)\r\nContent-Length: \(body.utf8.count)\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n\(body)".utf8), completion: .contentProcessed { _ in c.cancel() })
    }
  }
}

@Suite("よみりんのサーバ以外へは送らない")
struct ServerFetchTests {
  @Test("許すのは本番のサーバだけ(開発版は手元の 8787 も)")
  func allowed() {
    #expect(ServerFetch.allowed(URL(string: "https://reading-scaffold.vercel.app/quiz")!))
    #expect(!ServerFetch.allowed(URL(string: "http://reading-scaffold.vercel.app/quiz")!))
    #expect(!ServerFetch.allowed(URL(string: "https://reading-scaffold.vercel.app:8443/quiz")!))
    #expect(!ServerFetch.allowed(URL(string: "https://reading-scaffold.vercel.app.example.com/")!))
    #expect(!ServerFetch.allowed(URL(string: "https://example.com/")!))
    #expect(!ServerFetch.allowed(URL(string: "http://127.0.0.1:9999/")!))
    #if DEBUG
    #expect(ServerFetch.allowed(URL(string: "http://127.0.0.1:8787/trivia")!))
    #endif
  }

  @Test("別の所への転送には従わない(転送の返事をそのまま返す)。同じサーバの中の転送には従う", arguments: [
    ("https://example.com/take", false), ("http://reading-scaffold.vercel.app/quiz2", false), ("https://reading-scaffold.vercel.app:8443/q", false),
    ("http://127.0.0.1:8787/quiz", false), ("https://user:pw@reading-scaffold.vercel.app/q", false), ("https://reading-scaffold.vercel.app/quiz2", true),
  ])
  @MainActor
  func redirect(_ to: String, _ follow: Bool) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FakeServer.self]
    let from = "https://reading-scaffold.vercel.app/quiz?to=\(to.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"
    let r = try await ServerFetch.perform(["url": from, "method": "POST", "body": "本文"], session: URLSession(configuration: config))
    #expect(r["status"] as? Int == (follow ? 200 : 307))
    #expect(r["body"] as? String == (follow ? to : ""))
  }

  @Test("サーバに届く名前は「Yomirin/版」だけで、OS の版も言語の一覧も付かない。転送のあとも・頼んだ側が別の名前を付けても同じ")
  @MainActor
  func plainHeaders() async throws {
    let server = try LocalServer()
    let port = try await server.start()
    defer { server.stop() }
    let r = try await ServerFetch.exchange(
      URL(string: "http://127.0.0.1:\(port)/from")!,
      ["method": "POST", "headers": ["content-type": "application/json", "user-agent": "Mozilla/5.0", "accept-language": "de"], "body": "{}"],
      session: URLSession(configuration: .ephemeral), userAgent: "Yomirin/0.1.0"
    )
    #expect(r["status"] as? Int == 200)
    #expect(server.requests.count == 2)
    for head in server.requests {
      let lines = head.components(separatedBy: "\r\n").dropFirst().map { $0.lowercased() }
      #expect(lines.filter { $0.hasPrefix("user-agent:") } == ["user-agent: yomirin/0.1.0"])
      #expect(lines.filter { $0.hasPrefix("accept-language:") } == ["accept-language: ja"])
      // 端末のことが分かる項目が増えていないか
      let names = Set(lines.compactMap { $0.components(separatedBy: ":").first })
      #expect(names.isSubset(of: ["host", "content-type", "connection", "accept", "user-agent", "content-length", "accept-language", "accept-encoding"]), "\(names)")
    }
    #expect(ServerFetch.userAgent.wholeMatch(of: /Yomirin\/[0-9.]+/) != nil)
  }

  @Test("許していない先は、送る前に断る")
  @MainActor
  func refused() async {
    await #expect(throws: ServerFetch.Refused.self) {
      _ = try await ServerFetch.perform(["url": "https://example.com/", "method": "POST", "body": "本文"])
    }
    await #expect(throws: ServerFetch.Refused.self) {
      _ = try await ServerFetch.perform(["url": "https://user:pw@reading-scaffold.vercel.app/quiz"])
    }
  }
}
