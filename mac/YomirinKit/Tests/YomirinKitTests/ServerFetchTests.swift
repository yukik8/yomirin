import Foundation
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
