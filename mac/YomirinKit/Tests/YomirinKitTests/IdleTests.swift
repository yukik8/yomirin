import Testing
@testable import YomirinKit

@Suite("最後の操作からの秒")
struct IdleTests {
  @Test("0 以上の有限の秒を返す")
  func seconds() {
    let s = Idle.seconds()
    #expect(s >= 0)
    #expect(s.isFinite)
  }
}
