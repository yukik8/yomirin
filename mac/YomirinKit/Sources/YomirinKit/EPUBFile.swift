// 本人が開いた EPUB(zip の束)の、読む順と中身を取る(#75)。ディスクには広げず、頼まれたものだけをメモリの中で広げる。
// 鍵のかかったものは断り、鍵には触らない。

import Compression
import Foundation
import UniformTypeIdentifiers

public struct EPUBFile: Sendable {
  public enum Refused: Error, Equatable {
    /// zip か EPUB として読めない
    case unreadable
    /// 中身に鍵がかかっている
    case locked
    /// 大きすぎる(広げると極端に大きいものも)
    case tooLarge
  }

  public let title: String?
  public let language: String?
  /// 右から左へめくる本か(決まりが書かれていなければ nil)
  public let rightToLeft: Bool?
  /// 読む順の、束の中の道
  public let chapters: [String]

  private let zip: Zip
  /// 道 → 種類(OPF に書かれたもの)
  private let types: [String: String]
  /// 難読化された書体(元に戻さず、無いものとする)
  private let obfuscated: Set<String>

  public init(url: URL) throws { try self.init(data: Self.read(url)) }

  /// 大きすぎなければ、中身を開く(写さない)
  static func read(_ url: URL) throws -> Data {
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw Refused.unreadable }
    guard size <= Zip.fileLimit else { throw Refused.tooLarge }
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Refused.unreadable }
    return data
  }

  public init(data: Data) throws {
    let zip = try Zip(data)
    // 鍵: 書体の難読化のほかに何か暗号になっていれば断る。読めない encryption.xml も、鍵とみる
    guard !["META-INF/rights.xml", "META-INF/sinf.xml", "META-INF/license.lcpl"].contains(where: zip.has) else { throw Refused.locked }
    var obfuscated: Set<String> = []
    if zip.has("META-INF/encryption.xml") {
      guard let d = zip.read("META-INF/encryption.xml"), let root = XMLTree.parse(d) else { throw Refused.locked }
      for e in root.all("EncryptedData") {
        guard let how = e.first("EncryptionMethod")?.attributes["Algorithm"], Self.fontOnly.contains(how),
              let uri = e.first("CipherReference")?.attributes["URI"], let path = Self.resolve(String(uri.drop { $0 == "/" }), from: "") else { throw Refused.locked }
        obfuscated.insert(path)
      }
    }
    guard let c = zip.read("META-INF/container.xml").flatMap(XMLTree.parse),
          let full = c.all("rootfile").first(where: { ($0.attributes["media-type"] ?? Self.package) == Self.package })?.attributes["full-path"],
          let opf = Self.resolve(full, from: "", encoded: false), let package = zip.read(opf).flatMap(XMLTree.parse) else { throw Refused.unreadable }

    let base = opf.split(separator: "/").dropLast().joined(separator: "/")
    var types: [String: String] = [:], byID: [String: String] = [:]
    for i in package.first("manifest")?.all("item") ?? [] {
      guard let id = i.attributes["id"], let path = i.attributes["href"].flatMap({ Self.resolve($0, from: base) }) else { continue } // 外に置いたものは無いものとする
      byID[id] = path
      // 種類の書き漏らしは名前で補う。古い種類(OEB 1)は、中身がふつうの HTML
      let type = i.attributes["media-type"] ?? ""
      types[path] = type.isEmpty ? Self.mime(path) : type == "text/x-oeb1-document" ? "text/html" : type
    }
    let spine = package.first("spine")
    let chapters = (spine?.all("itemref") ?? []).filter { $0.attributes["linear"] != "no" }
      .compactMap { $0.attributes["idref"].flatMap { byID[$0] } }
      .filter { zip.has($0) && ["application/xhtml+xml", "text/html", "image/svg+xml"].contains(types[$0] ?? "") }
    guard !chapters.isEmpty else { throw Refused.unreadable }
    guard obfuscated.isDisjoint(with: chapters) else { throw Refused.locked }

    self.zip = zip
    self.chapters = chapters
    self.types = types
    self.obfuscated = obfuscated
    rightToLeft = switch spine?.attributes["page-progression-direction"] { case "rtl": true; case "ltr": false; default: nil }
    let meta = package.first("metadata")
    // 題が2つ以上ある本では、main と書かれたもの。無ければ最初
    let titles = (meta?.all("title") ?? []).filter { !$0.words.isEmpty }
    let main = (meta?.all("meta") ?? []).first { $0.attributes["property"] == "title-type" && $0.words == "main" }?.attributes["refines"]
    title = (titles.first { t in t.attributes["id"].map { "#" + $0 == main } ?? false } ?? titles.first)?.words
    language = meta?.first("language").map(\.words).flatMap { $0.isEmpty ? nil : $0 }
  }

  /// 束の中の道から、中身と種類を返す(閉じた窓 EPUBPage に、そのまま渡せる)。無いもの・壊れたものは nil。
  public func find(_ path: String) -> EPUBPage.Resource? {
    guard !obfuscated.contains(path), let data = zip.read(path) else { return nil }
    return .init(data: data, mime: types[path] ?? Self.mime(path))
  }

  /// 音か動画か(広げずに、書かれた種類と名前だけで決める)
  public func isMedia(_ path: String) -> Bool { ["audio", "video"].contains { (types[path] ?? Self.mime(path)).hasPrefix($0 + "/") } }

  /// 広げた大きさ(束の一覧に書かれたもの。違っていれば find が nil を返す)。無ければ nil。
  public func size(_ path: String) -> Int? { obfuscated.contains(path) ? nil : zip.size(path) }

  private static let package = "application/oebps-package+xml"
  /// 書体の難読化(IDPF・Adobe)。本の中身の鍵ではない
  private static let fontOnly: Set<String> = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]

  private static func mime(_ path: String) -> String {
    switch URL(filePath: "/" + path).pathExtension.lowercased() {
    case "xhtml", "xht": "application/xhtml+xml"
    case "html", "htm": "text/html"
    case let e: UTType(filenameExtension: e)?.preferredMIMEType ?? "application/octet-stream"
    }
  }

  /// 束の中の相対の道を、束の根からの道にする。束の外を指すもの・別の場所(http など)は nil。
  static func resolve(_ href: String, from base: String, encoded: Bool = true) -> String? {
    let bare = encoded ? String(href.prefix { $0 != "#" && $0 != "?" }) : href
    guard let path = encoded ? bare.removingPercentEncoding : bare, !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
          bare.wholeMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:.*/) == nil else { return nil }
    var out = base.split(separator: "/").map(String.init)
    for part in path.split(separator: "/") where part != "." {
      if part == ".." {
        guard out.popLast() != nil else { return nil }
      } else {
        out.append(String(part))
      }
    }
    return out.isEmpty ? nil : out.joined(separator: "/")
  }
}

/// zip を読む(無圧縮と deflate だけ)。数と位置はどれも、ファイルの中に収まるかを確かめてから使う。
struct Zip: Sendable {
  static let fileLimit = 1 << 30
  /// 1つを広げた大きさ・全部を広げた大きさ・数の上限
  static let itemLimit = 128 << 20
  static let totalLimit = 2 << 30
  static let countLimit = 20_000

  private struct Entry {
    var method: Int
    var crc: UInt32
    var packed: Int
    var size: Int
    var offset: Int
  }

  private let data: Data
  private let entries: [String: Entry]

  init(_ d: Data) throws {
    data = d.startIndex == 0 ? d : Data(d)
    guard data.count <= Self.fileLimit else { throw EPUBFile.Refused.tooLarge }
    guard data.count >= 22, let end = Self.end(data), let count = Self.u16(data, end + 10), let size = Self.u32(data, end + 12), let start = Self.u32(data, end + 16),
          start + size <= end else { throw EPUBFile.Refused.unreadable } // zip64 もここで断る
    guard count <= Self.countLimit else { throw EPUBFile.Refused.tooLarge }
    var found: [String: Entry] = [:]
    var at = start, total = 0
    for _ in 0..<count {
      guard at + 46 <= end, Self.u32(data, at) == 0x0201_4B50, let flags = Self.u16(data, at + 8), let method = Self.u16(data, at + 10),
            let crc = Self.u32(data, at + 16), let packed = Self.u32(data, at + 20), let full = Self.u32(data, at + 24),
            let n = Self.u16(data, at + 28), let extra = Self.u16(data, at + 30), let note = Self.u16(data, at + 32), let offset = Self.u32(data, at + 42),
            at + 46 + n <= end else { throw EPUBFile.Refused.unreadable }
      guard flags & 1 == 0 else { throw EPUBFile.Refused.locked } // 合言葉のかかった zip
      total += full
      guard full <= Self.itemLimit, total <= Self.totalLimit else { throw EPUBFile.Refused.tooLarge }
      // 名前が道として読めないもの・束の外を指すものは、無いものとする。同じ名前は先のものを使う
      if let name = String(data: data[(at + 46)..<(at + 46 + n)], encoding: .utf8), !name.hasSuffix("/"),
         EPUBFile.resolve(name, from: "", encoded: false) == name, found[name] == nil {
        found[name] = Entry(method: method, crc: UInt32(crc), packed: packed, size: full, offset: offset)
      }
      at += 46 + n + extra + note
    }
    entries = found
  }

  func has(_ name: String) -> Bool { entries[name] != nil }
  func size(_ name: String) -> Int? { entries[name]?.size }

  /// 広げた中身。書かれた大きさ・CRC と合わなければ nil。
  func read(_ name: String) -> Data? {
    guard let e = entries[name], Self.u32(data, e.offset) == 0x0403_4B50, let n = Self.u16(data, e.offset + 26), let extra = Self.u16(data, e.offset + 28) else { return nil }
    let start = e.offset + 30 + n + extra
    guard start + e.packed <= data.count else { return nil }
    let packed = data[start..<(start + e.packed)]
    let out: Data
    switch e.method {
    case 0:
      guard e.packed == e.size else { return nil }
      out = Data(packed)
    case 8:
      guard let d = Self.inflate(packed, e.size) else { return nil }
      out = d
    default: return nil
    }
    return Self.crc32(out) == e.crc ? out : nil
  }

  private static func inflate(_ packed: Data, _ size: Int) -> Data? {
    guard size > 0 else { return Data() }
    guard !packed.isEmpty else { return nil }
    var out = Data(count: size + 1) // 1つ多く取り、書かれた大きさより長いものを見分ける
    let n = out.withUnsafeMutableBytes { o in
      packed.withUnsafeBytes { p in
        compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, size + 1, p.bindMemory(to: UInt8.self).baseAddress!, p.count, nil, COMPRESSION_ZLIB)
      }
    }
    guard n == size else { return nil }
    out.removeLast()
    return out
  }

  /// 終わりの印の位置(うしろから探す。後ろに注が付くことがある)
  private static func end(_ d: Data) -> Int? {
    var at = d.count - 22
    let low = max(0, at - 65_535)
    while at >= low {
      if d[at] == 0x50, u32(d, at) == 0x0605_4B50, let note = u16(d, at + 20), at + 22 + note <= d.count { return at }
      at -= 1
    }
    return nil
  }

  private static func u16(_ d: Data, _ i: Int) -> Int? { i >= 0 && i + 2 <= d.count ? Int(d[i]) | Int(d[i + 1]) << 8 : nil }
  private static func u32(_ d: Data, _ i: Int) -> Int? {
    guard let a = u16(d, i), let b = u16(d, i + 2) else { return nil }
    return a | b << 16
  }

  private static let table: [UInt32] = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }
  static func crc32(_ d: Data) -> UInt32 {
    d.withUnsafeBytes { p in ~p.reduce(~UInt32(0)) { c, b in table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) } }
  }
}

/// 小さな XML の木(container.xml・OPF・encryption.xml)。名前は接頭辞を外したもの。
/// 中で決めた実体や、属性の既定値があるもの(ふくらむ束)は断る。外を指す実体は読みに行かず、無いものとする。
final class XMLTree: NSObject, XMLParserDelegate {
  final class Node {
    let name: String
    let attributes: [String: String]
    var children: [Node] = []
    var text = ""
    init(_ name: String, _ attributes: [String: String]) {
      self.name = name
      self.attributes = attributes
    }
    /// 中の字(空白をつめたもの)
    var words: String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    func all(_ n: String) -> [Node] { children.flatMap { ($0.name == n ? [$0] : []) + $0.all(n) } }
    func first(_ n: String) -> Node? { all(n).first }
  }

  private static let sizeLimit = 16 << 20
  private static let depthLimit = 64
  /// 要素の数の上限(1つの要素は、書かれた字の何十倍もメモリを使う)
  static let nodeLimit = 200_000
  private var count = 0
  private let top = Node("", [:])
  private var open: [Node] = []

  static func parse(_ data: Data) -> Node? {
    guard data.count <= sizeLimit else { return nil }
    // 厳しすぎて読めなくなるものだけ直す: <?xml の前の印(BOM)と空行・決まりに無い &nbsp;(ただの空白にする)
    var data = Data((data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data).drop { [0x20, 0x09, 0x0A, 0x0D].contains($0) })
    if data.range(of: Data("&nbsp;".utf8)) != nil, let s = String(data: data, encoding: .utf8) { data = Data(s.replacing("&nbsp;", with: " ").utf8) }
    let p = XMLParser(data: data), t = XMLTree()
    p.shouldProcessNamespaces = true
    p.shouldResolveExternalEntities = false
    p.externalEntityResolvingPolicy = .never
    p.delegate = t
    t.open = [t.top]
    return p.parse() && t.open.count == 1 ? t.top : nil
  }

  func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
    count += 1
    guard open.count <= Self.depthLimit, count <= Self.nodeLimit else { return p.abortParsing() }
    let n = Node(name, attributes)
    open.last?.children.append(n)
    open.append(n)
  }
  func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { if open.count > 1 { open.removeLast() } }
  func parser(_ p: XMLParser, foundCharacters s: String) { open.last?.text += s }
  func parser(_ p: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { p.abortParsing() }
  func parser(_ p: XMLParser, foundAttributeDeclarationWithName name: String, forElement: String, type: String?, defaultValue: String?) { p.abortParsing() }
  func parser(_ p: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { p.abortParsing() }
}
