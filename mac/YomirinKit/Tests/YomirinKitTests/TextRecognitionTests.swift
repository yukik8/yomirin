// 文字認識へ入る口(TextRecognition.swift): 同時に1つだけ・あきらめた分と取り消しと失敗のあとも順番が進む。

import Foundation
import Testing
@testable import YomirinKit

@Suite("文字認識へ入る口")
struct TextRecognitionTests {
  actor Count {
    var now = 0, most = 0, done = 0
    func start() { now += 1; most = max(most, now) }
    func end() { now -= 1; done += 1 }
  }

  /// 条件がそろうまで待つ(混んだ機械では遅れるので、長めに待つ)
  static func until(_ ok: () async -> Bool) async throws {
    for _ in 0..<3000 {
      if await ok() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("30 秒待っても、そろわなかった")
  }

  @Test("一斉に頼んでも、走るのは1つずつ。全部終わる")
  func one() async throws {
    let gate = TextRecognition(), n = Count()
    try await withThrowingTaskGroup(of: Void.self) { g in
      for _ in 0..<24 {
        g.addTask {
          try await gate.run {
            await n.start()
            try await Task.sleep(for: .milliseconds(2))
            await n.end()
          }
        }
      }
      try await g.waitForAll()
    }
    #expect(await n.most == 1)
    #expect(await n.done == 24)
  }

  @Test("頼んだ側が取り消しても、走っている認識には伝えず、終わるまで次を通さない。頼んだ側には取り消しとして返す")
  func abandoned() async throws {
    let gate = TextRecognition(), n = Count()
    let (finish, end) = AsyncStream<Void>.makeStream()
    let heard = Count() // 中で取り消しが見えたら数える
    let first = Task {
      try await gate.run {
        await n.start()
        await withTaskCancellationHandler {
          await Task.detached { for await _ in finish {} }.value
        } onCancel: {
          Task { await heard.start() }
        }
        if Task.isCancelled { await heard.start() }
        await n.end()
      }
    }
    try await Self.until { await n.now == 1 }
    first.cancel()
    let second = Task { try await gate.run { await n.start(); await n.end() } }
    try await Self.until { await gate.queued == 1 }
    #expect(await n.done == 0)
    end.finish()
    await #expect(throws: CancellationError.self) { try await first.value }
    try await second.value
    #expect(await n.most == 1)
    #expect(await n.done == 2)
    #expect(await heard.now == 0)
  }

  @Test("待っている間に取り消したら、走らせずに抜ける。後ろの順番は進む")
  func cancelled() async throws {
    let gate = TextRecognition(), n = Count()
    let (finish, end) = AsyncStream<Void>.makeStream()
    let first = Task { try await gate.run { await n.start(); for await _ in finish {}; await n.end() } }
    try await Self.until { await n.now == 1 }
    let second = Task { try await gate.run { await n.start(); await n.end() } }
    try await Self.until { await gate.queued == 1 }
    let third = Task { try await gate.run { await n.start(); await n.end() } }
    try await Self.until { await gate.queued == 2 }
    second.cancel()
    await #expect(throws: CancellationError.self) { try await second.value }
    #expect(await n.done == 0)
    end.finish()
    try await first.value
    try await third.value
    #expect(await n.done == 2)
  }

  @Test("失敗しても、次が走る")
  func failed() async throws {
    struct Oops: Error {}
    let gate = TextRecognition()
    await #expect(throws: Oops.self) { try await gate.run { throw Oops() } }
    #expect(try await gate.run { 7 } == 7)
  }

  @Test("終わらない認識があっても、限りを過ぎたら次を通す。あとから終わっても、いまの順番を崩さない")
  func stuck() async throws {
    let gate = TextRecognition(limit: .milliseconds(50)), n = Count()
    let (finish, end) = AsyncStream<Void>.makeStream()
    let first = Task { try await gate.run { await n.start(); for await _ in finish {}; await n.end() } }
    try await Self.until { await n.now == 1 }
    #expect(try await gate.run { 1 } == 1)
    #expect(await n.done == 0) // 1つめは、まだ終わっていない
    end.finish()
    try await first.value
    #expect(try await gate.run { 2 } == 2)
  }
}
