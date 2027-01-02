import CoreGraphics
import Foundation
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

  @Test("Kindle の書名は文字認識で読むので、空白の有無と「一」「ー」の読み違いでも同じ本の鍵になる。見せる書名は読んだまま")
  func readTitle() {
    func key(_ title: String, _ site: String = "kindle") -> String { BookWindow(site: site, title: title, windowID: 1, bounds: r).key }
    #expect(key("データ分析の教科書 第2版") == key("データ分析の教科書第2版"))
    #expect(key("コーヒーの本") == key("コ一ヒ一の本"))
    #expect(key("作りものの物語 上") != key("作りものの物語 下"))
    #expect(key("作りものの本 2") != key("作りものの本 3"))
    #expect(BookWindow(site: "kindle", title: "データ分析の教科書 第2版", windowID: 1, bounds: r).title == "データ分析の教科書 第2版")
    // 窓の題から正確に取れるアプリは、空白の違いも別の物(ファイル名など)
    #expect(key("記録 v1 0", "pdf") != key("記録 v10", "pdf"))
    #expect(key("第一巻", "books") != key("第ー巻", "books"))
  }

  @Test("同じ本かの判定と本の鍵は、いつも同じ答え", arguments: [
    ("データ分析の教科書 第2版", "データ分析の教科書第2版"), ("コーヒーの本", "コ一ヒ一の本"), ("ＡＢＣ の本", "abcの 本"),
    ("作りものの物語 上", "作りものの物語 下"), ("作りものの英文法 基礎編", "作りものの英文法 応用編"), ("本", "本2"),
  ])
  func sameRule(_ a: String, _ b: String) {
    let keys = [a, b].map { BookWindow(site: "kindle", title: $0, windowID: 1, bounds: r).key }
    #expect(BookIdentity.sameBook(a, b) == (keys[0] == keys[1]))
  }

  @Test("書名の空白の読み方だけが違う2回の計測は、本棚の同じ1行に付く")
  @MainActor func oneRow() async throws {
    let rig = try await Rig()
    for title in ["データ分析の教科書 第2版", "データ分析の教科書第2版"] {
      rig.screen.show(title)
      await rig.go(Rig.kindle())
      #expect(await rig.driver.read() == .started)
      await rig.driver.tick()
      await rig.driver.end()
    }
    let pages = try rig.rows("pages")
    #expect(pages.count == 1)
    #expect((pages.first?["total_read_ms"] as? NSNumber)?.intValue == 40_000)
  }

  @Test("前の窓を選ぶとき、透明な窓と低い窓を飛ばす(全画面の Kindle は、高さ 32pt の透明な帯を本の窓より手前に持つ)")
  @MainActor func fullScreen() {
    func w(_ id: Int, pid: pid_t = 7, height: Double, alpha: Double? = 1, layer: Int = 0) -> [String: Any] {
      var d: [String: Any] = ["kCGWindowNumber": id, "kCGWindowOwnerPID": pid, "kCGWindowLayer": layer, "kCGWindowBounds": ["X": 0.0, "Y": 0.0, "Width": 1512.0, "Height": height]]
      d["kCGWindowAlpha"] = alpha
      return d
    }
    func id(_ list: [[String: Any]]) -> Int? { FrontWindowWatcher.main(of: 7, in: list)?["kCGWindowNumber"] as? Int }
    let book = w(1, height: 949), other = w(2, height: 600)
    #expect(id([w(9, height: 32, alpha: 0), book, other]) == 1)
    #expect(id([w(9, height: 32), book]) == 1)
    #expect(id([w(9, height: 949, alpha: 0), book]) == 1)
    #expect(id([w(9, pid: 8, height: 900), w(8, height: 900, layer: 25), book]) == 1)
    #expect(id([other, book]) == 2) // いちばん手前
    #expect(id([w(1, height: 400, alpha: nil)]) == 1)
    #expect(id([w(9, height: 32, alpha: 0)]) == nil && id([]) == nil)
  }
}
