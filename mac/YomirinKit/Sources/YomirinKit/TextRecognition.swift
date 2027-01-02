// Apple の文字認識(Vision)へ入る、アプリでただ1つの口。1つずつ並べて走らせる。
// 同時にいくつも走らせると、Vision の中(TextRecognition)でプロセスごと落ちることがある。よみりんのコードを使わない
// 小さなプログラムでも、3つ以上を同時に走らせると落ちた(SIGSEGV。2つと1つでは落ちていない)。CI の mac も1回落ちた。
//   - 順番は、頼んだ側が時間切れであきらめても、走っている認識が本当に終わるまで次に渡さない
//   - 待っている間に取り消されたら、走らせずに抜ける
//   - 終わらない認識が1つあっても、ずっと待たせない(limit を過ぎたら次を通す。そのときだけ2つになる)

actor TextRecognition {
  static let shared = TextRecognition()

  private let limit: Duration
  private var current: Int?
  private var last = 0
  private var waiting: [(ticket: Int, go: CheckedContinuation<Bool, Never>)] = []

  init(limit: Duration = .seconds(30)) { self.limit = limit }

  nonisolated func run<T>(_ work: () async throws -> T) async throws -> T {
    let ticket = try await enter()
    let limit = limit
    let guardian = Task.detached {
      try await Task.sleep(for: limit)
      await self.leave(ticket)
    }
    defer { guardian.cancel() }
    do {
      let r = try await work()
      await leave(ticket)
      return r
    } catch {
      await leave(ticket)
      throw error
    }
  }

  /// 待っている数(テスト用)
  var queued: Int { waiting.count }

  private func enter() async throws -> Int {
    try Task.checkCancellation()
    last += 1
    let ticket = last
    guard current != nil else {
      current = ticket
      return ticket
    }
    let mine = await withTaskCancellationHandler {
      await withCheckedContinuation { go in
        if Task.isCancelled { go.resume(returning: false) } else { waiting.append((ticket, go)) }
      }
    } onCancel: {
      Task { await self.drop(ticket) }
    }
    guard mine else { throw CancellationError() }
    return ticket
  }

  private func leave(_ ticket: Int) {
    guard current == ticket else { return } // limit を過ぎて、もう次に渡している
    guard !waiting.isEmpty else {
      current = nil
      return
    }
    let next = waiting.removeFirst()
    current = next.ticket
    next.go.resume(returning: true)
  }

  private func drop(_ ticket: Int) {
    guard let i = waiting.firstIndex(where: { $0.ticket == ticket }) else { return }
    waiting.remove(at: i).go.resume(returning: false)
  }
}
