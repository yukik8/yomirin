import Compression
import Foundation
import Testing
@testable import YomirinKit

/// 試しの zip と EPUB(文は全部ここで作ったもの)。
struct MadeZip {
  struct Part {
    var name: String
    var data: Data
    var deflate = true
    var flags = 0x0800
    /// 書く大きさ・CRC をごまかすとき
    var size: Int?
    var crc: UInt32?
  }
  var parts: [Part] = []
  var note = Data()

  static func le(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }

  static func pack(_ d: Data) -> Data {
    var out = Data(count: d.count + 1024)
    let n = out.withUnsafeMutableBytes { o in d.withUnsafeBytes { p in
      compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, o.count, p.bindMemory(to: UInt8.self).baseAddress!, p.count, nil, COMPRESSION_ZLIB)
    } }
    return out.prefix(n)
  }

  var data: Data {
    var out = Data(), list = Data()
    for p in parts {
      let name = Data(p.name.utf8), deflate = p.deflate && !p.data.isEmpty, body = deflate ? Self.pack(p.data) : p.data
      let same = Self.le(20, 2) + Self.le(p.flags, 2) + Self.le(deflate ? 8 : 0, 2) + Self.le(0, 4) + Self.le(Int(p.crc ?? Zip.crc32(p.data)), 4)
        + Self.le(body.count, 4) + Self.le(p.size ?? p.data.count, 4) + Self.le(name.count, 2)
      list += Self.le(0x0201_4B50, 4) + Self.le(20, 2) + same + Self.le(0, 2) + Self.le(0, 2) + Self.le(0, 2) + Self.le(0, 2) + Self.le(0, 4) + Self.le(out.count, 4) + name
      out += Self.le(0x0403_4B50, 4) + same + Self.le(3, 2) + name + Data([1, 2, 3]) + body // extra は、一覧の側と長さが違うことがある
    }
    return out + list + Self.le(0x0605_4B50, 4) + Self.le(0, 4) + Self.le(parts.count, 2) + Self.le(parts.count, 2) + Self.le(list.count, 4) + Self.le(out.count, 4)
      + Self.le(note.count, 2) + note
  }
}

enum MadeEPUB {
  static let container = #"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/本.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#
  static let opf = """
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:title id="s">ちいさな副題</dc:title><dc:title id="m">傘と鈴の
          はなし</dc:title><meta refines="#m" property="title-type">main</meta><dc:language>ja</dc:language>
      </metadata>
      <manifest>
        <item id="c1" href="text/%E4%B8%80.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="./text/../text/2.xhtml#top" media-type="application/xhtml+xml"/>
        <item id="note" href="text/note.xhtml" media-type="application/xhtml+xml"/><item id="css" href="a.css" media-type="text/css"/>
        <item id="far" href="https://example.invalid/3.xhtml" media-type="application/xhtml+xml"/><item id="up" href="../../x.xhtml" media-type="application/xhtml+xml"/>
        <item id="gone" href="text/none.xhtml" media-type="application/xhtml+xml"/><item id="font" href="f.otf" media-type="font/otf"/>
      </manifest>
      <spine page-progression-direction="rtl"><itemref idref="c1"/><itemref idref="note" linear="no"/><itemref idref="far"/><itemref idref="up"/><itemref idref="gone"/><itemref idref="c2"/></spine>
    </package>
    """
  static func page(_ s: String) -> Data { Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p>\(s)</p></body></html>".utf8) }

  static func parts(opf: String = opf, container: String = container, _ more: [MadeZip.Part] = []) -> [MadeZip.Part] {
    [.init(name: "mimetype", data: Data("application/epub+zip".utf8), deflate: false), .init(name: "META-INF/container.xml", data: Data(container.utf8)), .init(name: "OEBPS/", data: Data()),
     .init(name: "OEBPS/本.opf", data: Data(opf.utf8)), .init(name: "OEBPS/text/一.xhtml", data: page("朝の駅で、古い傘をひろった。")), .init(name: "OEBPS/text/2.xhtml", data: page("鈴が鳴る。")),
     .init(name: "OEBPS/text/note.xhtml", data: page("注")), .init(name: "OEBPS/a.css", data: Data("p { margin: 0 }".utf8)), .init(name: "OEBPS/b.png", data: Data([1, 2, 3]), deflate: false),
     .init(name: "OEBPS/f.otf", data: Data([9, 9, 9]))] + more
  }
  static func lock(_ how: String, _ path: String) -> MadeZip.Part {
    .init(name: "META-INF/encryption.xml", data: Data("""
      <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:EncryptionMethod Algorithm="\(how)"/>
      <enc:CipherData><enc:CipherReference URI="\(path)"/></enc:CipherData></enc:EncryptedData></encryption>
      """.utf8))
  }
  static func file(_ parts: [MadeZip.Part]) throws -> EPUBFile { try EPUBFile(data: MadeZip(parts: parts).data) }
}

@Suite("EPUB の束を読む")
struct EPUBFileTests {
  @Test("読む順・書名・めくる向き。本文でない章・外に置いた章・束の外を指す章・無い章は入れない")
  func book() throws {
    let b = try MadeEPUB.file(MadeEPUB.parts())
    #expect(b.title == "傘と鈴の はなし" && b.language == "ja" && b.rightToLeft == true)
    #expect(b.chapters == ["OEBPS/text/一.xhtml", "OEBPS/text/2.xhtml"])
    let one = try #require(b.find(b.chapters[0]))
    #expect(String(decoding: one.data, as: UTF8.self).contains("古い傘をひろった") && one.mime == "application/xhtml+xml")
    #expect(b.find("OEBPS/a.css")?.mime == "text/css")
    #expect(b.find("OEBPS/b.png").map { [$0.mime, "\($0.data.count)"] } == ["image/png", "3"]) // OPF に無いものは、名前から
    #expect(b.find("OEBPS/none") == nil && b.find("OEBPS/") == nil && b.find("") == nil)
  }

  @Test("題が1つ・向きの決まりなし・名前の付け方(NFD)が違っても読む。後ろに注の付いた zip も読む")
  func variants() throws {
    let opf = MadeEPUB.opf.replacing(" page-progression-direction=\"rtl\"", with: "").replacing("<dc:title id=\"s\">ちいさな副題</dc:title>", with: "").replacing("%E4%B8%80", with: "が")
    var parts = MadeEPUB.parts(opf: opf)
    parts[4].name = "OEBPS/text/が.xhtml".decomposedStringWithCanonicalMapping
    var z = MadeZip(parts: parts)
    z.note = Data("PK めも".utf8)
    let b = try EPUBFile(data: z.data)
    #expect(b.title == "傘と鈴の はなし" && b.rightToLeft == nil && b.chapters.count == 2)
    #expect(b.find(b.chapters[0]) != nil)
  }

  @Test("種類の書き漏らし・古い種類・<?xml の前の空行・&nbsp; があっても読む")
  func loose() throws {
    let opf = "\n  \n" + MadeEPUB.opf.replacing("<item id=\"c1\" href=\"text/%E4%B8%80.xhtml\" media-type=\"application/xhtml+xml\"/>", with: "<item id=\"c1\" href=\"text/%E4%B8%80.xhtml\"/>")
      .replacing("2.xhtml#top\" media-type=\"application/xhtml+xml\"", with: "2.xhtml#top\" media-type=\"text/x-oeb1-document\"").replacing("傘と鈴の", with: "傘と&nbsp;鈴の")
    let b = try MadeEPUB.file(MadeEPUB.parts(opf: opf))
    #expect(b.title == "傘と 鈴の はなし")
    #expect(b.chapters.map { b.find($0)?.mime } == ["application/xhtml+xml", "text/html"])
    // 先頭の印(BOM)のあとの空行・CDATA の中の &nbsp;・.html と .htm の章の種類の書き漏らし
    let more = "\u{FEFF}\n" + MadeEPUB.opf.replacing("傘と鈴の", with: "<![CDATA[傘と&nbsp;鈴の]]>").replacing("text/%E4%B8%80.xhtml\" media-type=\"application/xhtml+xml\"", with: "text/a.HTML\"")
      .replacing("./text/../text/2.xhtml#top\" media-type=\"application/xhtml+xml\"", with: "text/b.htm\"")
    let c = try MadeEPUB.file(MadeEPUB.parts(opf: more, [.init(name: "OEBPS/text/a.HTML", data: MadeEPUB.page("一")), .init(name: "OEBPS/text/b.htm", data: MadeEPUB.page("二"))]))
    #expect(c.title == "傘と 鈴の はなし" && c.chapters == ["OEBPS/text/a.HTML", "OEBPS/text/b.htm"])
    #expect(c.size("OEBPS/f.otf") == 3 && c.size("none") == nil)
  }

  @Test("名前だけから決める種類")
  func types() throws {
    let names = ["a.mp4": "video/mp4", "a.mp3": "audio/mpeg", "a.jpg": "image/jpeg", "a.svg": "image/svg+xml", "a.css": "text/css", "a.ttf": nil, "a.zzz": "application/octet-stream", "a": "application/octet-stream"] as [String: String?]
    let b = try MadeEPUB.file(MadeEPUB.parts(names.keys.map { .init(name: $0, data: Data([1])) }))
    for (n, want) in names where want != nil { #expect(b.find(n)?.mime == want, "\(n)") }
    #expect(b.find("a.ttf")?.mime.contains("font") == true)
  }

  @Test("鍵のかかったものは断る。書体の難読化だけなら開き、その書体は無いものとする")
  func locked() throws {
    let aes = "http://www.w3.org/2001/04/xmlenc#aes256-cbc", idpf = "http://www.idpf.org/2008/embedding"
    for more in [MadeEPUB.lock(aes, "OEBPS/text/2.xhtml"), MadeEPUB.lock(aes, "OEBPS/f.otf"), MadeEPUB.lock(idpf, "OEBPS/text/2.xhtml"),
                 .init(name: "META-INF/encryption.xml", data: Data("<encryption".utf8)), .init(name: "META-INF/rights.xml", data: Data("<r/>".utf8)), .init(name: "META-INF/sinf.xml", data: Data("<r/>".utf8)), .init(name: "META-INF/license.lcpl", data: Data("{}".utf8)),
                 .init(name: "a", data: Data([1]), flags: 0x0801)] {
      #expect(throws: EPUBFile.Refused.locked, "\(more.name)") { try MadeEPUB.file(MadeEPUB.parts([more])) }
    }
    let b = try MadeEPUB.file(MadeEPUB.parts([MadeEPUB.lock(idpf, "OEBPS/f.otf")]))
    #expect(b.find("OEBPS/f.otf") == nil && b.find("OEBPS/text/2.xhtml") != nil)
    #expect(try MadeEPUB.file(MadeEPUB.parts([MadeEPUB.lock(idpf, "/OEBPS/f.otf")])).find("OEBPS/f.otf") == nil) // 根から書いた道も
    #expect(try MadeEPUB.file(MadeEPUB.parts()).find("OEBPS/f.otf")?.data == Data([9, 9, 9]))
  }

  @Test("EPUB として読めないものは断る")
  func unreadable() throws {
    for data in [Data(), Data("字".utf8), Data(count: 100), MadeZip().data, MadeZip(parts: [.init(name: "a", data: Data([1]))]).data, MadeZip(parts: MadeEPUB.parts()).data.dropLast(30)] {
      #expect(throws: EPUBFile.Refused.unreadable) { try EPUBFile(data: data) }
    }
    for parts in [MadeEPUB.parts(container: MadeEPUB.container.replacing("OEBPS/本.opf", with: "../本.opf")), MadeEPUB.parts(opf: "<package/>"), MadeEPUB.parts(opf: "<package>"),
                  MadeEPUB.parts(opf: MadeEPUB.opf.replacing("<itemref idref=\"c1\"/>", with: "").replacing("<itemref idref=\"c2\"/>", with: ""))] {
      #expect(throws: EPUBFile.Refused.unreadable) { try MadeEPUB.file(parts) }
    }
  }

  func declaring(_ decl: String) -> [MadeZip.Part] {
    MadeEPUB.parts(opf: MadeEPUB.opf.replacing("<package xmlns", with: "<!DOCTYPE package \(decl)><package xmlns").replacing("傘と鈴の", with: "&x;"))
  }

  @Test("XML の実体: ふくらむものは断る")
  func bomb() {
    let decl = "[<!ENTITY a \"ああああああああ\"><!ENTITY x \"&a;&a;&a;&a;\">]"
    #expect(throws: EPUBFile.Refused.unreadable) { try MadeEPUB.file(declaring(decl)) }
  }

  @Test("XML の属性の既定値: 要素ごとにふくらむので断る。ふつうの DOCTYPE は読む")
  func defaults() throws {
    let decl = "[<!ATTLIST x y CDATA \"\(String(repeating: "a", count: 100_000))\">]"
    let parts = MadeEPUB.parts(opf: MadeEPUB.opf.replacing("<package xmlns", with: "<!DOCTYPE package \(decl)><package xmlns").replacing("</package>", with: String(repeating: "<x/>", count: 20_000) + "</package>"))
    #expect(throws: EPUBFile.Refused.unreadable) { try MadeEPUB.file(parts) }
    let plain = MadeEPUB.opf.replacing("<package xmlns", with: "<!DOCTYPE package PUBLIC \"+//ISBN 0-9673008-1-9//DTD OEB 1.2 Package//EN\" \"http://openebook.org/dtds/oeb-1.2/oebpkg12.dtd\"><package xmlns")
    #expect(try MadeEPUB.file(MadeEPUB.parts(opf: plain)).chapters.count == 2)
  }

  @Test("XML の実体: 手元のファイルも外のサーバも読みに行かない")
  func outside() async throws {
    let secret = FileManager.default.temporaryDirectory.appending(path: "yomirin-\(UUID().uuidString)")
    try Data("ひみつ".utf8).write(to: secret)
    defer { try? FileManager.default.removeItem(at: secret) }
    let s = try LocalServer()
    let web = "http://127.0.0.1:\(try await s.start())"
    defer { s.stop() }
    for decl in ["[<!ENTITY x SYSTEM \"\(secret.absoluteString)\">]", "[<!ENTITY x SYSTEM \"\(web)/x\">]", "SYSTEM \"\(web)/dtd\"", "[<!ENTITY % p SYSTEM \"\(web)/p\"> %p;]"] {
      let b = try? MadeEPUB.file(declaring(decl)) // 断るか、差し込まずに読む
      #expect(b?.title?.contains("ひみつ") != true)
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(s.requests.isEmpty)
  }

  @Test("広げると大きすぎるものは、広げる前に断る。書かれた大きさ・CRC と違うものは渡さない")
  func sizes() throws {
    #expect(throws: EPUBFile.Refused.tooLarge) { try MadeEPUB.file(MadeEPUB.parts([.init(name: "big", data: Data([1]), size: Zip.itemLimit + 1)])) }
    #expect(throws: EPUBFile.Refused.tooLarge) { try MadeEPUB.file(MadeEPUB.parts((0..<17).map { .init(name: "b\($0)", data: Data([1]), size: Zip.itemLimit) })) }
    let zeros = Data(count: 100_000)
    let b = try MadeEPUB.file(MadeEPUB.parts([.init(name: "ok", data: zeros), .init(name: "less", data: zeros, size: 10), .init(name: "more", data: zeros, size: 200_000), .init(name: "crc", data: zeros, crc: 1),
                                              .init(name: "raw", data: Data([1, 2]), deflate: false, size: 1)]))
    #expect(b.find("ok")?.data == zeros)
    #expect(["less", "more", "crc", "raw"].allSatisfy { b.find($0) == nil })
  }

  @Test("束の外を指す名前・おかしな名前のものは、無いものとする。同じ名前は先のもの")
  func names() throws {
    let bad = ["../a", "/a", "b/../../a", "c\\a", "./a", "d//a"]
    let b = try MadeEPUB.file(MadeEPUB.parts(bad.map { .init(name: $0, data: Data([1])) } + [.init(name: "twice", data: Data([1])), .init(name: "twice", data: Data([2]))]))
    #expect(bad.allSatisfy { b.find($0) == nil } && b.find("a") == nil)
    #expect(b.find("twice")?.data == Data([1]))
    let r = { (h: String) in EPUBFile.resolve(h, from: "OEBPS/text") }
    #expect(r("../a%20b.css#x") == "OEBPS/a b.css" && r("a?q") == "OEBPS/text/a")
    #expect(["../../../a", "/a", "http://x/a", "file:///a", "data:,a", "#x", "", "%2e%2e/%2e%2e/%2e%2e/a", "a%00b", "a%5Cb"].allSatisfy { r($0) == nil })
  }

  @Test("要素の数が多すぎる XML は断る")
  func manyNodes() {
    let many = String(repeating: "<a/>", count: XMLTree.nodeLimit)
    #expect(XMLTree.parse(Data("<r>\(many)</r>".utf8)) == nil)
    #expect(XMLTree.parse(Data("<r>\(many.dropLast(4))</r>".utf8))?.children.first?.children.count == XMLTree.nodeLimit - 1)
  }

  @Test("束の章が、閉じた窓でそのまま開ける。様式も当たる")
  @MainActor func inPage() async throws {
    var parts = MadeEPUB.parts()
    parts[4].data = Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><link rel=\"stylesheet\" href=\"../a.css\"/></head><body><p id=\"p\">朝の駅で、古い傘をひろった。</p></body></html>".utf8)
    parts[7].data = Data("p { margin: 7px }".utf8)
    let b = try MadeEPUB.file(parts), e = try await EPUBPage.open(b.find, sizes: b.size, limit: .seconds(300))
    try await e.show(b.chapters[0])
    #expect(try await e.run("const p = document.getElementById('p'); return p.textContent + getComputedStyle(p).marginTop") as? String == "朝の駅で、古い傘をひろった。7px")
    await #expect(throws: EPUBPage.Refused.notShown) { try await e.show("OEBPS/none.xhtml") }
  }

  @Test("壊れた束でも落ちない")
  func broken() {
    let good = MadeZip(parts: MadeEPUB.parts([MadeEPUB.lock("http://www.idpf.org/2008/embedding", "OEBPS/f.otf")])).data
    var seed: UInt64 = 42
    let next = { (n: Int) -> Int in
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int(seed >> 33) % n
    }
    var opened = 0
    for i in 0..<3000 {
      var d = good
      for _ in 0...next(4) { d[next(d.count)] = [0, 0xFF, 0x7F, UInt8(next(256))][next(4)] }
      if i % 5 == 0 { d = Data(d.prefix(next(d.count))) }
      if i % 2 == 0 { for _ in 0..<2 where d.count > 400 { d[d.count - 1 - next(400)] = UInt8(next(256)) } } // 一覧の側をねらう
      guard let b = try? EPUBFile(data: d) else { continue }
      opened += 1
      for p in b.chapters + ["OEBPS/a.css", "OEBPS/b.png"] { _ = b.find(p) }
    }
    #expect(opened > 50)
  }

  @Test("CRC の決まった値")
  func crc() { #expect(Zip.crc32(Data("123456789".utf8)) == 0xCBF4_3926) }
}
