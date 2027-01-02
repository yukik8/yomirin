import CoreGraphics
import Foundation
import Testing
import WebKit
@testable import YomirinKit

@MainActor
@Suite("EPUB を画面ずつに分ける", .serialized)
struct EPUBBookTests {
  static let room = CGSize(width: 640, height: 800)
  /// 番号の付いた段落を n 個
  static func body(_ n: Int, _ word: String = "番") -> String { "<h1>雨の駅</h1>" + (0..<n).map { "<p>\($0)\(word)。\(EPUBTextTests.story[0])</p>" }.joined() }

  /// 本文が「壊」だけの章は、束の中で壊れていて開けない
  func book(_ bodies: [String], _ css: String = "", direction: String = "", more: [MadeZip.Part] = [], title: String = "雨の駅", limit: Duration = .seconds(300)) throws -> EPUBBook {
    EPUBBook(try MadeEPUB.file(parts(bodies, css, direction: direction, more: more, title: title)), limits: .init(open: limit, move: .seconds(300), read: .seconds(300), draw: .seconds(300)))
  }

  func parts(_ bodies: [String], _ css: String, direction: String, more: [MadeZip.Part], title: String = "雨の駅") -> [MadeZip.Part] {
    let items = bodies.indices.map { "<item id=\"c\($0)\" href=\"c\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined(), refs = bodies.indices.map { "<itemref idref=\"c\($0)\"/>" }.joined()
    let opf = "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>\(title)</dc:title></metadata><manifest>\(items)</manifest><spine\(direction)>\(refs)</spine></package>"
    let pages = bodies.enumerated().map { k, b in
      MadeZip.Part(name: "OEBPS/c\(k).xhtml", data: Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>題</title><style>p { margin: 0; text-indent: 1em; line-height: 1.8 } \(css)</style></head><body>\(b)</body></html>".utf8), crc: b == "壊" ? 1 : nil)
    }
    return MadeEPUB.parts(opf: opf, pages + more)
  }

  /// 頭から終わりまで(前へ戻るなら逆に)
  func all(_ b: EPUBBook, from: EPUBBook.Target = .page(chapter: 0, index: 0), back: Bool = false) async throws -> [EPUBBook.Screen] {
    var out: [EPUBBook.Screen] = [], t: EPUBBook.Target? = from
    while let now = t, out.count < 200 {
      let s = try await b.screen(now, in: Self.room, scale: 1)
      out.append(s)
      t = back ? b.target(before: s) : b.target(after: s)
    }
    return out
  }
  func text(_ s: [EPUBBook.Screen]) -> String { s.flatMap { $0.page?.lines.map(\.text) ?? [] }.joined() }

  @Test("頭から終わりまで送ると、全部の字が1回ずつ出る。戻っても同じ画面になる", arguments: [true, false])
  func through(_ vertical: Bool) async throws {
    let b = try book([Self.body(30), "<p>短い章。</p>", Self.body(12, "号")], vertical ? EPUBTextTests.down : "")
    let s = try await all(b)
    let want = [30, 12].map { n in "雨の駅" + (0..<n).map { "\($0)\(n == 30 ? "番" : "号")。\(EPUBTextTests.story[0])" }.joined() }
    #expect(text(s) == want[0] + "短い章。" + want[1])
    #expect(s.allSatisfy { $0.vertical == vertical && $0.size.height == 800 && $0.size.width == 640 && $0.image != nil })
    #expect(s.map(\.isLast) == s.indices.map { $0 == s.count - 1 } && s.last?.progress == 1)
    #expect(zip(s, s.dropFirst()).allSatisfy { $0.progress < $1.progress } && Set(s.map(\.place)).count == s.count)
    // 字は、紙の余白の内側にある
    for l in s.flatMap({ $0.page?.lines ?? [] }) { #expect(CGRect(x: 40, y: 40, width: 560, height: 720).contains(l.box), "\(l)") }
    let r = try await all(b, from: .page(chapter: 2, index: nil), back: true)
    #expect(r.reversed().map(\.place) == s.map(\.place) && text(r.reversed()) == text(s))
  }

  @Test("窓の大きさと字の大きさを替えても、いた所の字が見えている", arguments: [true, false])
  func resize(_ vertical: Bool) async throws {
    let b = try book([Self.body(40)], vertical ? EPUBTextTests.down : "")
    let s = try await all(b)
    for k in [0, 1, s.count / 2, s.count - 1] {
      let first = try #require(s[k].page?.lines.first).text.prefix(6)
      for (room, zoom) in [(CGSize(width: 420, height: 500), 1.25), (CGSize(width: 1100, height: 900), 1.25), (Self.room, 1.75), (Self.room, 1.25)] {
        b.zoom = zoom
        let n = try await b.screen(.at(s[k].place), in: room, scale: 1)
        #expect(text([n]).contains(first), "\(k) \(room) \(zoom)")
        #expect(n.place == s[k].place && n.size.width == (vertical ? room.width : min(room.width, 720)))
      }
      b.zoom = 1.25
      #expect(try await b.screen(.at(s[k].place), in: Self.room, scale: 1).index == k)
    }
  }

  @Test("絵は頼んだ細かさで作る。字の箱は絵の上の字と合う")
  func picture() async throws {
    let b = try book(["<p style=\"margin-top:100px\">黒い字。</p>"])
    b.density = 2.5 // 画面の細かさは機械で違うので、わざと外しておく
    let s = try await b.screen(.page(chapter: 0, index: 0), in: Self.room, scale: 2), image = try #require(s.image), box = try #require(s.page?.lines.first).box
    #expect(image.width == 1280 && image.height == 1600, "\(image.width) \(image.height)")
    var px = [UInt8](repeating: 0, count: 1280 * 1600)
    let c = try #require(CGContext(data: &px, width: 1280, height: 1600, bitsPerComponent: 8, bytesPerRow: 1280, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    c.draw(image, in: CGRect(x: 0, y: 0, width: 1280, height: 1600))
    let dark = px.indices.filter { px[$0] < 128 }.map { CGPoint(x: Double($0 % 1280) / 2, y: Double($0 / 1280) / 2) }
    #expect(dark.count > 100 && dark.allSatisfy { box.insetBy(dx: -2, dy: -2).contains($0) })
  }

  @Test("大きい絵は1枚に収める。絵だけの画面も、いる所を覚える")
  func images() async throws {
    let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"3000\" height=\"4000\" viewBox=\"0 0 3000 4000\"><rect width=\"3000\" height=\"4000\" fill=\"gray\"/></svg>"
    let b = try book(["<p>前の字。</p><div>\(svg)</div><div>\(svg)</div><p>あとの字。</p>"])
    let s = try await all(b)
    #expect(s.count <= 4 && text(s) == "前の字。あとの字。", "\(s.map { "\($0.index)/\($0.count) \($0.place.offset) \($0.page?.lines.map(\.text) ?? [])" })")
    for k in s.indices { #expect(try await b.screen(.at(s[k].place), in: Self.room, scale: 1).index == k, "\(k)") }
  }

  @Test("動画と音声の所には、あることが分かる札を出す。札は本文の字に数えず、中身は束から広げない")
  func media() async throws {
    let plain = try await all(try book(["<p>前の字。</p><p>あとの字。</p>"]))[0]
    for (html, shown) in [("<video src=\"a.mp4\" controls=\"\">代わりの字</video>", true), ("<audio src=\"a.mp3\" controls=\"\"></audio>", true), ("<audio src=\"a.mp3\"></audio>", false)] {
      let s = try await all(try book(["<p>前の字。</p>\(html)<p>あとの字。</p>"]))
      #expect(s.count == 1 && s[0].page?.lines.map(\.text) == ["前の字。", "あとの字。"], "\(html)")
      let gap = { (p: EPUBBook.Screen) in p.page!.lines[1].box.minY - p.page!.lines[0].box.maxY }
      #expect((gap(s[0]) > gap(plain) + 50) == shown, "\(html)")
      let image = try #require(s[0].image)
      #expect(!shown || Self.ink(image, CGRect(x: 60, y: s[0].page!.lines[0].box.maxY + 4, width: 520, height: gap(s[0]) - 8)) > 100)
    }
    // 札だけの画面にも、自分の場所がある
    for css in ["", EPUBTextTests.down] {
      let b = try book(["<p>前の字。</p>" + String(repeating: "<video src=\"a.mp4\"></video>", count: 30) + "<p>あとの字。</p>"], css), s = try await all(b)
      #expect(s.count > 2 && Set(s.map(\.place)).count == s.count)
      for k in s.indices { #expect(try await b.screen(.at(s[k].place), in: Self.room, scale: 1).index == k, "\(k)") }
    }
    let f = try MadeEPUB.file(MadeEPUB.parts([.init(name: "OEBPS/a.mp4", data: Data([1])), .init(name: "OEBPS/a.mp3", data: Data([1]))]))
    #expect(f.find("OEBPS/a.mp4") != nil && EPUBBook(f).find("OEBPS/a.mp4") == nil && EPUBBook(f).find("OEBPS/b.png") != nil)
    #expect(f.isMedia("OEBPS/a.mp4") && f.isMedia("OEBPS/a.mp3") && !f.isMedia("OEBPS/b.png") && !f.isMedia("OEBPS/text/2.xhtml"))
  }

  /// 絵のその所(pt)にある、暗い点の数
  static func ink(_ image: CGImage, _ r: CGRect) -> Int {
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 255, count: w * h)
    guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return 0 }
    c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return px.indices.count { px[$0] < 160 && r.contains(CGPoint(x: $0 % w, y: $0 / w)) }
  }

  @Test("本が決めた余白・高さ・段・切り取りに負けない", arguments: ["html { margin: 90px !important; overflow: scroll !important } body { height: 300px !important; margin: 5em !important; columns: 3 !important; max-width: 20em !important }", "body { position: absolute; left: 200px; width: 50%; overflow: hidden; height: 100% } html { height: 100%; overflow: hidden }", "body { direction: rtl }", "body { float: right; display: flex; flex-direction: column; transform: scale(0.5) }"])
  func stubborn(_ css: String) async throws {
    let s = try await all(try book([Self.body(12)], css))
    #expect(s.count > 1 && text(s) == "雨の駅" + (0..<12).map { "\($0)番。\(EPUBTextTests.story[0])" }.joined(), "\(css)")
  }

  /// 空白の無い、どこも違う字の並び
  static func word(_ n: Int, _ head: String = "") -> String { String((head + (0..<n).map { "\($0)x" }.joined()).prefix(n)) }

  enum Wide: String, CaseIterable { case pre, preImportant, div, word, table, heading, headingImportant }

  @Test("長いコード・長い語・列の多い表・段をまたぐ見出しでも、字が全部1回ずつ、紙の中に出る", arguments: Wide.allCases, [false, true])
  func wide(_ what: Wide, _ vertical: Bool) async throws {
    let code = (0..<40).map { "line\($0): " + Self.word(300, "c\($0)_") }.joined(separator: "\n")
    let (html, css) = switch what {
    case .pre: ("<pre>\(code)</pre>", "")
    case .preImportant: ("<pre><code>\(code)</code></pre>", "pre { white-space: pre !important; overflow-wrap: normal !important } pre code { white-space: pre !important }")
    case .div: ("<div>\(code)</div>", "div { white-space: pre }")
    case .word: ("<p>前。\(Self.word(600)) 後。</p>", "")
    case .table: ("<table><tr>" + (0..<14).map { "<td>\(Self.word(40, "t\($0)_"))</td>" }.joined() + "</tr></table>", "")
    case .heading: (Self.body(20) + Self.body(20, "号"), "h1 { column-span: all }")
    case .headingImportant: (Self.body(20) + Self.body(20, "号"), "h1 { column-span: all !important }")
    }
    let s = try await all(try book([html + "<p>終わり。</p>"], css + (vertical ? EPUBTextTests.down : "")))
    let want = (html + "終わり。").replacing(/<[^>]*>|\s/, with: ""), got = text(s).replacing(/\s/, with: "")
    // 表は、列の並びの順に読むとは限らない
    #expect((what == .table ? got.sorted() == want.sorted() : got == want) && s.count < 60, "\(s.count) 枚・\(got.count) / \(want.count) 字")
    #expect(s.flatMap { $0.page?.lines ?? [] }.allSatisfy { CGRect(x: -1, y: -1, width: 642, height: 802).contains($0.box) })
  }

  @Test("本が決めた拡大・切り取り・囲い・書く向きで、字が欠けない。絵に無い字を拾わない", arguments: ["html { zoom: 2 }", "body { zoom: 1.7 !important }", "body { clip-path: inset(0 0 50% 0) }", "body { contain: strict } html { contain: paint }", "body { container-type: size }", EPUBTextTests.down + " body { direction: rtl }", EPUBTextTests.down + " html { direction: rtl !important }"])
  func boxed(_ css: String) async throws {
    let s = try await all(try book([Self.body(12)], css)), plain = try await all(try book([Self.body(12)], css.contains("vertical") ? EPUBTextTests.down : ""))
    #expect(text(s) == text(plain) && s.count == plain.count, "\(s.count) / \(plain.count)")
    for (a, b) in zip(s, plain) {
      let all = CGRect(x: 0, y: 0, width: 640, height: 800), x = Self.ink(try #require(a.image), all), y = Self.ink(try #require(b.image), all)
      #expect(abs(x - y) < max(200, y / 20), "\(x) / \(y)")
    }
  }

  @Test("改ページの決まりのある章題は、新しい1枚から始まる。頭と終わりに余分な白い紙を作らない", arguments: ["", EPUBTextTests.down])
  func breaks(_ css: String) async throws {
    for rule in ["h2 { break-before: page }", "h2 { page-break-before: always }", "h2 { break-before: recto }", "div { break-after: page }", "div { page-break-after: always }", "h2 { break-before: page } div { break-after: page }", "h2, h2 b { break-before: page } h2 b { display: block }"] {
      let s = try await all(try book(["<h2><b>一つめ</b></h2><p>前の文。</p><div>区切り。</div><h2><b>二つめ</b></h2><p>後の文。</p><div>終わり。</div>"], css + rule))
      #expect(s.map { text([$0]) } == ["一つめ前の文。区切り。", "二つめ後の文。終わり。"], "\(rule) \(s.map { text([$0]) })")
    }
  }

  @Test("字の無い画面にも、自分の場所がある")
  func blank() async throws {
    let b = try book(["<p>前。</p><div style=\"height:2000px\"></div><p>後。</p><div style=\"height:1500px\"></div>"]), s = try await all(b)
    #expect(s.count >= 4 && Set(s.map(\.place)).count == s.count)
    for k in s.indices { #expect(try await b.screen(.at(s[k].place), in: Self.room, scale: 1).index == k, "\(k)") }
  }

  @Test("作っている間に字の大きさを替えても、その1枚の字の箱はずれない")
  func zoomWhileMaking() async throws {
    let b = try book([Self.body(6)]), want = try await b.screen(.page(chapter: 0, index: 0), in: Self.room, scale: 1)
    let c = try book([Self.body(6)]), t = Task { try await c.screen(.page(chapter: 0, index: 0), in: Self.room, scale: 1) }
    while c.isIdle { await Task.yield() }
    c.zoom = 2
    #expect(try await t.value.page?.lines.map(\.box) == want.page?.lines.map(\.box))
  }

  @Test("WebKit の子のプロセスが片付けられても、次の1枚は開き直して出す。続けて落ちるなら、やり直しは1回")
  func gone() async throws {
    let t0 = ContinuousClock.now
    let b = try book([Self.body(12), "<p>次の章。</p>"]), want = try await all(b)
    /// 本当に落とす(自分のテストの窓の子だけ)
    func kill(_ w: EPUBPage) { if let pid = w.view.value(forKey: "_webProcessIdentifier") as? pid_t, pid > 0 { Darwin.kill(pid, SIGKILL) } else { Issue.record("子が分からない") } }
    for t in [EPUBBook.Target.page(chapter: 0, index: 1), .page(chapter: 1, index: 0)] { // 組んだままの章の次の1枚・次の章
      _ = try await b.screen(.page(chapter: 0, index: 0), in: Self.room, scale: 1)
      let old = try #require(b.window)
      kill(old)
      let s = try await b.screen(t, in: Self.room, scale: 1)
      #expect(s.image != nil && text([s]) == text(want.filter { $0.place.chapter == t.chapter && $0.index == (t.chapter == 0 ? 1 : 0) }))
      #expect(b.window !== old || t.chapter == 1) // 章を開くところからなら、同じ窓のままでも開ける
    }
    _ = try await b.screen(.page(chapter: 0, index: 0), in: Self.room, scale: 1)
    // WebKit が理由の無いエラーを返した(全部まとめて回したテストで、ときどき起きた)
    let c = try book([Self.body(12)])
    var errors = 1
    c.onLaid = { _ in if errors > 0 { errors -= 1; throw WKError(.unknown) } }
    #expect(text([try await c.screen(.page(chapter: 0, index: 1), in: Self.room, scale: 1)]) == text([want[1]]))
    var tries = 0
    b.onLaid = { w in tries += 1; kill(w) }
    kill(try #require(b.window))
    #expect(try await b.screen(.page(chapter: 0, index: 1), in: Self.room, scale: 1).image == nil && tries == 1)
    #expect(t0.duration(to: .now) < .seconds(120)) // 答えの来ない頼みを、上限(300 秒)まで待たない
  }

  @Test("絵を作るのに時間のかかりすぎる章は、上限でやめて白い紙にし、次の章を待たせない。取り消したら、上限も待たない")
  func heavyPicture() async throws {
    let heavy = (0..<300).map { "<p style=\"text-shadow: \((0..<40).map { k in "\(k)px \(k)px \(30 + k)px red" }.joined(separator: ","))\">重い影 \($0)</p>" }.joined()
    let b = try book(["<p>前。</p>", heavy, "<p>後。</p>"])
    b.limits.draw = .milliseconds(300)
    _ = try await b.screen(.page(chapter: 0, index: 0), in: Self.room, scale: 2)
    #expect(try await b.screen(.page(chapter: 1, index: 0), in: Self.room, scale: 2).image == nil)
    b.limits.draw = .seconds(60)
    #expect(text([try await b.screen(.page(chapter: 2, index: 0), in: Self.room, scale: 2)]) == "後。")
    let t = Task { try await b.screen(.page(chapter: 1, index: 0), in: Self.room, scale: 2) }
    while !b.drawing { try await Task.sleep(for: .milliseconds(5)) }
    t.cancel()
    _ = await t.result
    #expect(b.isIdle) // 描き終わるのを待たず、窓を捨てた
    #expect(text([try await b.screen(.page(chapter: 2, index: 0), in: Self.room, scale: 2)]) == "後。")
  }

  @Test("文法の壊れた章は、ふつうの HTML として開き直す。英語の知らせを本文にしない", arguments: ["<p>雨の&nbsp;駅。<br>傘</p>", "<p>雨の駅。<p>傘", "<p class=a>雨の駅。</p>傘</b>"])
  func loose(_ body: String) async throws {
    let s = try await all(try book(["<p>前。</p>", body, "<p>後。</p>"]))
    #expect(s.count == 3 && text(s).replacing(/\s/, with: "") == "前。雨の駅。傘後。", "\(text(s))")
  }

  @Test("開けない章は白い紙にして、先へ進める。開き終えるのが遅い章も")
  func broken() async throws {
    let s = try await all(try book(["<p>前。</p>", "壊", "<p>後。</p>"]))
    #expect(s.count == 3 && s[1].image == nil && s[1].page == nil && text(s) == "前。後。" && s[2].isLast)
    // 字の種類を頭に書いた、文法の壊れた章
    let sjis = "<?xml version=\"1.0\" encoding=\"Shift_JIS\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>雨の駅。<br></p></body></html>".data(using: .shiftJIS)!
    let parts = MadeEPUB.parts().map { $0.name == "OEBPS/text/一.xhtml" ? MadeZip.Part(name: $0.name, data: sjis) : $0 }, old = try await all(EPUBBook(try MadeEPUB.file(parts)))
    #expect(text(old) == "雨の駅。鈴が鳴る。", "\(text(old))")
    let slow = try book(["<p>前。</p>"], limit: .milliseconds(1)), one = try await slow.screen(.page(chapter: 0, index: 0), in: Self.room, scale: 1)
    #expect(one.image == nil && one.page == nil && one.count == 1 && !one.isLast && one.failed == .late)
  }

  @Test("続けて頼んでも1枚ずつ作る。取り消した分は作らず、次を待たせない")
  func inARow() async throws {
    let b = try book([Self.body(60), Self.body(3, "号")])
    _ = try await b.screen(.page(chapter: 0, index: 0), in: Self.room, scale: 1)
    let tasks = (0..<6).map { k in Task { try await b.screen(.page(chapter: k % 2, index: k / 2), in: Self.room, scale: 1) } }
    for t in tasks.dropLast() { t.cancel() }
    for t in tasks.dropLast() { await #expect(throws: CancellationError.self) { try await t.value } }
    let s = try await tasks[5].value
    #expect(s.place.chapter == 1)
    let both = [Task { try await b.screen(.page(chapter: 0, index: 1), in: Self.room, scale: 1) }, Task { try await b.screen(.page(chapter: 1, index: 0), in: Self.room, scale: 1) }]
    #expect(try await text([both[0].value]).contains("番。"))
    #expect(try await text([both[1].value]).contains("0号。"))
  }
}
