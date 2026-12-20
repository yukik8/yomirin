import CoreGraphics
import Testing
@testable import YomirinKit

@Suite("前の窓を本として見分ける")
struct ReadingAppsTests {
  let r = CGRect(x: 0, y: 0, width: 800, height: 600)

  @Test("Chrome は Play ブックスの題だけを本にし、書名を切り出す")
  func chrome() {
    #expect(ReadingApps.book(bundleID: "com.google.Chrome", windowTitle: "吾輩は猫である - Google Play ブックス", windowID: 1, bounds: r)?.title == "吾輩は猫である")
    #expect(ReadingApps.book(bundleID: "com.google.Chrome", windowTitle: "Moby Dick – Google Play Books", windowID: 1, bounds: r)?.title == "Moby Dick")
    #expect(ReadingApps.book(bundleID: "com.google.Chrome", windowTitle: "新しいタブ", windowID: 1, bounds: r) == nil)
    #expect(ReadingApps.book(bundleID: "com.google.Chrome", windowTitle: "こころ - Google Play ブックス", windowID: 1, bounds: r)?.site == "play_books")
    #expect(ReadingApps.book(bundleID: "com.google.Chrome", windowTitle: " - Google Play ブックス", windowID: 1, bounds: r) == nil)
  }

  @Test("Apple Books と Kindle はライブラリの窓を本にしない")
  func libraries() {
    #expect(ReadingApps.book(bundleID: "com.apple.iBooksX", windowTitle: "検索", windowID: 2, bounds: r) == nil)
    #expect(ReadingApps.book(bundleID: "com.apple.iBooksX", windowTitle: "", windowID: 2, bounds: r) == nil)
    #expect(ReadingApps.book(bundleID: "com.apple.iBooksX", windowTitle: "こころ", windowID: 2, bounds: r)?.site == "books")
    #expect(ReadingApps.book(bundleID: "com.amazon.Lassen", windowTitle: "Kindle", windowID: 3, bounds: r) == nil)
    #expect(ReadingApps.book(bundleID: "com.amazon.Lassen", windowTitle: "羅生門", windowID: 3, bounds: r)?.site == "kindle")
  }

  @Test("プレビューは PDF だけを本にする")
  func preview() {
    #expect(ReadingApps.book(bundleID: "com.apple.Preview", windowTitle: "論文.pdf", windowID: 4, bounds: r)?.title == "論文")
    #expect(ReadingApps.book(bundleID: "com.apple.Preview", windowTitle: "写真.png", windowID: 4, bounds: r) == nil)
  }

  @Test("本のアプリでなければ、題は見ない")
  func others() {
    #expect(ReadingApps.book(bundleID: "com.apple.mail", windowTitle: "受信", windowID: 5, bounds: r) == nil)
    #expect(ReadingApps.book(bundleID: nil, windowTitle: "こころ", windowID: 5, bounds: r) == nil)
  }

  @Test("本の鍵はアプリと正規化した書名(全角英数・空白・大文字の違いを吸収)")
  func key() {
    let a = ReadingApps.book(bundleID: "com.apple.iBooksX", windowTitle: "  ＡＢＣ　の  本 ", windowID: 1, bounds: r)!
    let b = ReadingApps.book(bundleID: "com.apple.iBooksX", windowTitle: "abc の 本", windowID: 9, bounds: r)!
    #expect(a.key == b.key)
    #expect(a.key == "books:abc の 本")
  }
}
