import CoreGraphics
import Foundation
import Testing
@testable import YomirinKit

@MainActor
@Suite("EPUB を画面ずつに分ける", .serialized)
struct EPUBBookTests {
  static let room = CGSize(width: 640, height: 800)
  /// 番号の付いた段落を n 個
  static func body(_ n: Int, _ word: String = "番") -> String { "<h1>雨の駅</h1>" + (0..<n).map { "<p>\($0)\(word)。\(EPUBTextTests.story[0])</p>" }.joined() }

  /// 本文が「壊」だけの章は、束の中で壊れていて開けない
  func book(_ bodies: [String], _ css: String = "", direction: String = "", more: [MadeZip.Part] = [], limit: Duration = .seconds(300)) throws -> EPUBBook {
    EPUBBook(try MadeEPUB.file(parts(bodies, css, direction: direction, more: more)), limit: limit)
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
    #expect(one.image == nil && one.page == nil && one.count == 1 && one.isLast)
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
