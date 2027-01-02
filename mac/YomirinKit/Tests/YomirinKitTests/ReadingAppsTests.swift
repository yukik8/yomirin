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

  /// 窓の一覧を手で替えられる見張り。窓は全部、番号 7 のアプリのもの
  @MainActor final class Windows {
    let w = FrontWindowWatcher()
    var open: Set<Int> = [1], front = FrontState.none, running = true, time = Date(timeIntervalSince1970: 100)
    var closed: [(id: Int, at: TimeInterval)] = [], changes: [Int?] = []
    init() {
      w.exists = { [unowned self] in open.contains($0) }
      w.live = { [unowned self] in front }
      w.owner = { [unowned self] in open.contains($0) ? 7 : nil }
      w.isRunning = { [unowned self] _ in running }
      w.now = { [unowned self] in time }
      w.onClosed = { [unowned self] in closed.append(($0, $1.timeIntervalSince1970)) }
      w.onChange = { [unowned self] in changes.append($0.windowID) }
    }
    func poll(_ f: FrontState, _ ids: Set<Int>, after s: TimeInterval = 1) {
      (front, open) = (f, ids)
      time += s
      w.poll()
    }
  }

  @Test("本の窓が一度だけ見えなくなっても、閉じたとしない。3 秒続けば、消えた時刻で1回だけ閉じたとする。見回りと、核がたずねる「窓はあるか」で同じ")
  @MainActor func closing() {
    let k = Rig.kindle(1), stand = Rig.kindle(48)
    var t = Windows()
    t.poll(k, [1])
    t.poll(stand, [48], after: 0.3) // 全画面へ替わる途中。仮の窓は知らせない
    #expect(t.w.isAlive(1) && t.w.isAwaited(1) && t.w.recent == k) // 「読む」の相手も、仮の窓にしない
    t.poll(.none, [], after: 0.3)
    t.poll(k, [1], after: 0.3)
    #expect(t.closed.isEmpty && t.changes == [1] && t.w.isAlive(1) && !t.w.isAwaited(1))
    t.poll(stand, [48], after: 5) // 戻すときも。前の分とは続けて数えない
    t.poll(k, [1])
    #expect(t.closed.isEmpty && t.changes == [1])
    // 本当に閉じた
    for _ in 0..<6 { t.poll(stand, [48]) }
    #expect(t.closed.map(\.id) == [1] && t.closed.map { Int($0.at * 10 + 0.5) } == [1089] && t.changes == [1, 48] && !t.w.isAlive(1))
    // 消えている間に、ほかのアプリへ行った。窓が戻ったら、そこで離れたと知らせる
    t = Windows()
    t.poll(k, [1])
    t.poll(.none, [])
    #expect(t.changes == [1] && t.closed.isEmpty && t.w.isAwaited(1) && t.w.isAlive(1))
    t.poll(.none, [1])
    #expect(t.changes == [1, nil] && t.closed.isEmpty)
    // 閉じていたなら、閉じたことが先
    t = Windows()
    t.poll(k, [1])
    for _ in 0..<3 { t.poll(.none, []) }
    #expect(t.changes == [1] && t.closed.isEmpty)
    t.w.onChange = { _ in #expect(t.closed.map(\.id) == [1]); t.changes.append(0) }
    t.poll(.none, [])
    #expect(t.changes == [1, 0])
    // アプリが終わったら待たない
    t = Windows()
    t.poll(k, [1])
    t.poll(.none, [])
    t.running = false
    #expect(!t.w.isAlive(1))
    t.poll(.none, [])
    #expect(t.closed.map(\.at) == [102])
    // よみりんの窓は待たない(閉じたことは窓が直に知らせる)
    t = Windows()
    t.w.owner = { _ in getpid() }
    t.poll(k, [1])
    t.poll(.none, [])
    #expect(t.closed.map(\.id) == [1] && t.changes == [1, nil])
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

  @Test("よみりんの画面やほかのアプリが前に来ても、最後に前にあった本の窓を覚えている。閉じたら忘れる")
  @MainActor
  func recent() {
    let w = FrontWindowWatcher()
    var open: Set<Int> = [1, 2], front = FrontState.none, closed: [Int] = [], changes = 0
    w.exists = { open.contains($0) }
    w.live = { front }
    w.owner = { _ in nil } // 消えたら、すぐ閉じたとする
    w.onClosed = { id, _ in closed.append(id) }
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
