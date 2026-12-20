import Foundation
import Testing
@testable import YomirinKit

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
