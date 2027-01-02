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

  @Test("よみりんの画面やほかのアプリが前に来ても、最後に前にあった本の窓を覚えている。閉じたら忘れる")
  @MainActor
  func recent() {
    let w = FrontWindowWatcher()
    var open: Set<Int> = [1, 2], front = FrontState.none, closed: [Int] = [], changes = 0
    w.exists = { open.contains($0) }
    w.live = { front }
    w.onClosed = { closed.append($0) }
    w.onChange = { _ in changes += 1 }
    w.poll()
    #expect(w.recent == .none)
    let book = FrontState.book(BookWindow(site: "play_books", title: "作りものの本A", windowID: 1, bounds: r)), kindle = FrontState.unnamed(UnnamedWindow(site: "kindle", windowID: 2, bounds: r))
    for f in [book, .none, kindle, .none, .none] {
      front = f
      w.poll()
    }
    #expect(w.recent == kindle && changes == 5 && closed.isEmpty) // 前の窓の知らせ方は替わらない
    open = [1]
    #expect(w.recent == .none)
    w.poll()
    #expect(w.recent == .none && closed == [2])
    front = book
    w.poll()
    front = .none
    w.poll()
    #expect(w.recent == book)
  }

  @Test("上のメニューの「読む」: 待っている間に目当ての本が前に来たら始める。来なければ、ほかの本が前でも始めない")
  @MainActor
  func askedOnly() async throws {
    let book = { (t: String, id: Int) in FrontState.book(BookWindow(site: "play_books", title: t, windowID: id, bounds: r)) }, asked = book("作りものの本A", 1)
    let kindle = { (id: Int) in FrontState.unnamed(UnnamedWindow(site: "kindle", windowID: id, bounds: r)) }
    let rig = try await Rig()
    // 別の窓・同じ窓で替わった本・前に本が無い・書名の分からない別の窓
    for (want, now) in [(asked, book("作りものの本B", 2)), (asked, book("作りものの本B", 1)), (asked, .none), (asked, kindle(1)), (kindle(3), kindle(4))] {
      await rig.go(now)
      #expect(await rig.driver.readWhenFront(want, tries: 2) == .noBook && !rig.driver.measuring && rig.driver.live == nil)
    }
    #expect(rig.screen.shots.isEmpty)
    let late = Task { try? await Task.sleep(for: .milliseconds(120)); rig.front = asked }
    #expect(await rig.driver.readWhenFront(asked) == .started && rig.driver.live?.book.title == "作りものの本A")
    await late.value
  }
}
