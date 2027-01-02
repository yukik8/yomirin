// Apple の文字認識(Vision)へ入る、アプリでただ1つの口。1つずつ並べて走らせる。
// 同時にいくつも走らせると、Vision の中(TextRecognition)でプロセスごと落ちることがある。よみりんのコードを使わない
// 小さなプログラムでも、3つ以上を同時に走らせると落ちた(SIGSEGV。2つと1つでは落ちていない)。CI の mac も1回落ちた。
//   - 順番は、頼んだ側が時間切れであきらめても、走っている認識が本当に終わるまで次に渡さない。Vision は取り消すと
//     すぐ返るが、計算は裏で最後まで続く。なので、走り始めた認識には取り消しを伝えず、終わってから取り消しとして返す
//   - 待っている間に取り消されたら、走らせずに抜ける
//   - 終わらない認識が1つあっても、ずっと待たせない(limit を過ぎたら次を通す。そのときだけ2つになる)

actor TextRecognition {
  static let shared = TextRecognition()

  private let limit: Duration
  private var current: Int?
  private var last = 0
  private var waiting: [(ticket: Int, go: CheckedContinuation<Bool, Never>)] = []

  init(limit: Duration = .seconds(30)) { self.limit = limit }

  nonisolated func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let ticket = try await enter()
    let limit = limit
    let guardian = Task.detached {
      try await Task.sleep(for: limit)
      await self.leave(ticket)
    }
    defer { guardian.cancel() }
    // 別の Task で走らせると、頼んだ側の取り消しは中へ伝わらない
    let r = await Task { try await work() }.result
    await leave(ticket)
    try Task.checkCancellation() // あきらめた分の続き(切れた列の読み直しなど)へ進ませない
    return try r.get()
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
