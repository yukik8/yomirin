// 核を動かす所(#74)。JavaScriptCore(JSContext)で、前置き(apps/shared/shell/jsc-prelude.js)と、核を1つにまとめた
// スクリプト(tools/apps/bundle.mjs が apps/shared/shell/host.js から作る)を読み、globalThis.yomirin の関数を呼ぶ。
// 2026-12-15 に測って決めた: 起動 5 ms・メモリ 44 MB・1つのプロセス・隠しても時計が遅れない(見えない WKWebView は
// 150〜250 ms・157 MB・4つのプロセス・隠すと短い setTimeout が 1 秒刻み)。
// JS とのやりとりは JSON の文字列だけ(型の取り違えを避ける)。JS を動かすのはいつもメインスレッド。

import CryptoKit
import Foundation
import JavaScriptCore

@MainActor
public final class JSCoreHost {
  public struct JSError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { "核: \(message)" }
  }

  public typealias Handler = @MainActor (_ method: String, _ args: [Any]) async throws -> Any?

  public private(set) var tickMs: Double = 20_000
  private let context: JSContext
  private let handler: Handler
  private var timers: [Int: DispatchWorkItem] = [:]
  private var booted = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  /// prelude・bundle を読み、boot() を呼ぶ。env は殻の素性(版・ストア版か・素性。JS の __yomirin)。殻への頼みは handler へ。
  public init(prelude: String, bundle: String, env: [String: Any], handler: @escaping Handler) throws {
    guard let context = JSContext() else { throw JSError(message: "JSContext を作れない") }
    self.context = context
    self.handler = handler
    context.name = "yomirin core"
    context.exceptionHandler = { _, exception in
      NSLog("yomirin core: %@", exception?.toString() ?? "?")
    }
    installHost(env: env)
    context.evaluateScript(prelude, withSourceURL: URL(string: "yomirin://app/jsc-prelude.js"))
    context.evaluateScript(bundle, withSourceURL: URL(string: "yomirin://app/core-bundle.js"))
    guard context.objectForKeyedSubscript("yomirin")?.isObject == true else {
      throw JSError(message: "核を読めない(yomirin が無い)")
    }
    Task { await boot() }
  }

  private func boot() async {
    let info = try? await invoke("boot") as? [String: Any]
    if let ms = (info?["tickMs"] as? NSNumber)?.doubleValue, ms > 0 { tickMs = ms }
    booted = true
    let w = waiters
    waiters = []
    w.forEach { $0.resume() }
  }

  /// 表を作り、残っていたセッションを閉じ終えるまで待つ。
  public func whenReady() async {
    if booted { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  /// globalThis.yomirin[fn](...args) を呼び、返る Promise の値(JSON から戻したもの)を返す。
  public func invoke(_ fn: String, _ args: [Any] = []) async throws -> Any? {
    if fn != "boot" { await whenReady() }
    let json = try await invokeJSON(fn, Self.json(args))
    return try JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
  }

  private func invokeJSON(_ fn: String, _ argsJSON: String) async throws -> String {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
      let done: @convention(block) (JSValue?, JSValue?) -> Void = { err, value in
        if let err, !err.isNull, !err.isUndefined {
          cont.resume(throwing: JSError(message: err.toString() ?? "?"))
        } else {
          cont.resume(returning: value?.toString() ?? "null")
        }
      }
      let callback = JSValue(object: unsafeBitCast(done, to: AnyObject.self), in: context)
      context.objectForKeyedSubscript("__invoke")?.call(withArguments: [fn, argsJSON, callback as Any])
    }
  }

  // MARK: 素の JSContext に置く小さな関数(__host)。前置きがこの上に setTimeout・crypto・__native を作る

  private func installHost(env: [String: Any]) {
    let host = JSValue(newObjectIn: context)!
    let setTimer: @convention(block) (Int, Double) -> Void = { [weak self] id, ms in
      MainActor.assumeIsolated { self?.schedule(id, ms) }
    }
    let clearTimer: @convention(block) (Int) -> Void = { [weak self] id in
      MainActor.assumeIsolated { self?.timers.removeValue(forKey: id)?.cancel() }
    }
    let uuid: @convention(block) () -> String = { UUID().uuidString.lowercased() }
    let sha256: @convention(block) (JSValue?) -> [Int] = { value in
      let bytes = (value?.toArray() ?? []).map { UInt8(truncating: ($0 as? NSNumber) ?? 0) }
      return SHA256.hash(data: Data(bytes)).map { Int($0) }
    }
    let call: @convention(block) (String, String, JSValue?, JSValue?) -> Void = { [weak self] method, argsJSON, resolve, reject in
      let reply = Reply(resolve: resolve, reject: reject)
      MainActor.assumeIsolated { self?.native(method, argsJSON, reply) }
    }
    for (name, block) in [("setTimer", setTimer as Any), ("clearTimer", clearTimer), ("uuid", uuid), ("sha256", sha256), ("call", call)] {
      host.setObject(unsafeBitCast(block as AnyObject, to: AnyObject.self), forKeyedSubscript: name as NSString)
    }
    context.setObject(host, forKeyedSubscript: "__host" as NSString)
    context.setObject(env, forKeyedSubscript: "__yomirin" as NSString)
  }

  private func schedule(_ id: Int, _ ms: Double) {
    let item = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { self?.fire(id) }
    }
    timers[id] = item
    DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: item)
  }

  private func fire(_ id: Int) {
    guard timers.removeValue(forKey: id) != nil else { return }
    context.objectForKeyedSubscript("__fireTimer")?.call(withArguments: [id])
  }

  private func native(_ method: String, _ argsJSON: String, _ reply: Reply) {
    let args = (try? JSONSerialization.jsonObject(with: Data(argsJSON.utf8))) as? [Any] ?? []
    let handler = self.handler
    Task { @MainActor in
      do {
        let value = try await handler(method, args)
        reply.resolve?.call(withArguments: [Self.json(value)])
      } catch {
        reply.reject?.call(withArguments: [String(describing: error)])
      }
    }
  }

  /// JSON の文字列にする。JSON にできないもの(無限大・NaN・ほかの型)は null。
  static func json(_ value: Any?) -> String {
    guard let value, !(value is NSNull) else { return "null" }
    if let d = value as? Double, !d.isFinite { return "null" }
    let wrapped = [value]
    guard JSONSerialization.isValidJSONObject(wrapped),
          let data = try? JSONSerialization.data(withJSONObject: wrapped),
          let s = String(data: data, encoding: .utf8) else { return "null" }
    return String(s.dropFirst().dropLast()) // [ … ] を外す
  }
}

/// JS の resolve・reject(メインスレッドでだけ触る)。
private final class Reply: @unchecked Sendable {
  let resolve: JSValue?
  let reject: JSValue?
  init(resolve: JSValue?, reject: JSValue?) {
    self.resolve = resolve
    self.reject = reject
  }
}
