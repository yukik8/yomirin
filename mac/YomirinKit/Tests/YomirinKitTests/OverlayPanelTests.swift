import AppKit
import Foundation
import Testing
@testable import YomirinKit

@MainActor
@Suite("本の上の絵の板: クリックを受けたまま残らない")
struct OverlayPanelTests {
  @Test("クイズの間(窓全体が押せる)に WebView が落ちたら、クリックを本へ返す。畳んだとき・重ね直したときも")
  func clicks() {
    let p = OverlayPanel(assets: WebAssets(root: JSCoreHostTests.repo), env: [:]) { _, _ in nil }
    let whole = [CGRect(x: 0, y: 0, width: 400, height: 300)]
    #expect(!p.clickable)
    p.setHits(whole)
    #expect(p.clickable)
    p.pageDied()
    #expect(!p.clickable)
    p.setHits(whole)
    p.detach()
    #expect(!p.clickable)
  }
}
