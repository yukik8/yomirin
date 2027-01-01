import Foundation
import Testing
@testable import YomirinKit

/// 核を本当にまとめて(node tools/apps/bundle.mjs)、JSContext で動かし、記録の表(SQLite)までを通す。
@MainActor
@Suite("核を JSContext で動かす")
struct JSCoreHostTests {
  static let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func bundle() throws -> String {
    let out = FileManager.default.temporaryDirectory.appending(path: "yomirin-core-\(UUID().uuidString).js")
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/env")
    p.arguments = ["node", repo.appending(path: "tools/apps/bundle.mjs").path, repo.appending(path: "apps/shared/shell/host.js").path, out.path]
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    #expect(p.terminationStatus == 0)
    defer { try? FileManager.default.removeItem(at: out) }
    return try String(contentsOf: out, encoding: .utf8)
  }

  func makeHost(calls: Recorder) throws -> JSCoreHost {
    let db = try SQLiteBridge(path: nil)
    let prelude = try String(contentsOf: Self.repo.appending(path: "apps/shared/shell/jsc-prelude.js"), encoding: .utf8)
    return try JSCoreHost(prelude: prelude, bundle: try Self.bundle(), env: ["version": "0.1.0", "store": false, "userAgent": "yomirin-mac-test"]) { method, args in
      calls.methods.append(method)
      switch method {
      case "sql":
        let mode = SQLiteBridge.Mode(rawValue: args[2] as? String ?? "all") ?? .all
        return try db.execute(args[0] as! String, params: args[1] as? [Any] ?? [], mode: mode)
      case "idleSeconds": return 4.0
      case "windowAlive": return true
      case "fetch": throw ServerFetch.Refused(url: "テストではサーバを呼ばない")
      default: return nil
      }
    }
  }

  @Test("前の窓 → 最初の設定 → 「はい」→ 鼓動 → 離れて戻る → 終える が記録に残る")
  func session() async throws {
    let calls = Recorder()
    let core = try makeHost(calls: calls)
    await core.whenReady()
    #expect(core.tickMs == 20_000)
    let book: [String: Any] = ["window_id": 9, "site": "kindle", "title": "羅生門", "key": "kindle:羅生門"]
    let front = try await core.invoke("onFront", [book]) as? [String: Any]
    #expect((front?["prompt"] as? [String: Any])?["title"] as? String == "羅生門")
    let done = try await core.invoke("fromPage", [["type": "complete_onboarding", "answers": [2, 1, 1, 0], "telemetry": false, "text": false, "trivia": false]]) as? [String: Any]
    #expect(done?["ok"] as? Bool == true)
    let started = try await core.invoke("fromPrompt", [9]) as? [String: Any]
    #expect(started?["ok"] as? Bool == true)
    #expect(try await core.invoke("tick") as? Bool == true)
    _ = try await core.invoke("onFront", [NSNull()])
    #expect(try await core.invoke("tick") as? Bool == false)
    _ = try await core.invoke("onFront", [book])
    #expect(try await core.invoke("tick") as? Bool == true)
    let ended = try await core.invoke("fromPage", [["type": "end_session", "reason": "manual"]]) as? [String: Any]
    let s = ended?["session"] as? [String: Any]
    #expect((s?["read_ms"] as? NSNumber)?.intValue == 40_000)
    #expect((s?["escapes"] as? NSNumber)?.intValue == 1)
    let lib = try await core.invoke("fromPage", [["type": "get_library"]]) as? [String: Any]
    #expect(((lib?["library"] as? [[String: Any]])?.first?["title"] as? String) == "羅生門")
    #expect(!calls.methods.contains("fetch"))
    #expect(calls.methods.contains("overlay.attach"))
  }

  @Test("核の中で投げたら、殻には JSError で返る")
  func errors() async throws {
    let core = try makeHost(calls: Recorder())
    await core.whenReady()
    await #expect(throws: JSCoreHost.JSError.self) { _ = try await core.invoke("start", [NSNull()]) }
  }
}

@MainActor
final class Recorder {
  var methods: [String] = []
}
