import AppKit
import CoreText
import Foundation
import PDFKit
import Testing
@testable import YomirinKit

/// 試しの PDF(文は全部ここで作ったもの)。
enum MadePDF {
  static let size = CGSize(width: 400, height: 560)
  static let story = ["　朝の駅で、古い傘を一本ひろった。柄のところに小さな鈴がついていて、歩くたびに鳴る。",
                      "　駅員さんに届けると、持ち主はもう三年も来ていないという。「では、雨の日だけ借ります」とわたしは言った。",
                      "　その日から、雨が少し楽しみになった。Aの棚に12本ある。"]
  static let plain = story.map { String($0.dropFirst()) }

  static func text(_ s: String, vertical: Bool = false, size: CGFloat = 14, ruby: [(String, String)] = []) -> NSAttributedString {
    let p = NSMutableParagraphStyle()
    p.lineSpacing = size * 0.7
    var a: [NSAttributedString.Key: Any] = [.font: NSFont(name: "HiraMinProN-W3", size: size)!, .paragraphStyle: p]
    if vertical { a[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true }
    let out = NSMutableAttributedString(string: s, attributes: a)
    for (base, r) in ruby {
      let half = [kCTRubyAnnotationSizeFactorAttributeName: 0.5] as CFDictionary
      out.addAttribute(NSAttributedString.Key(kCTRubyAnnotationAttributeName as String), value: CTRubyAnnotationCreateWithAttributes(.auto, .auto, .before, r as CFString, half),
                       range: (s as NSString).range(of: base))
    }
    return out
  }

  static func put(_ c: CGContext, _ s: NSAttributedString, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, vertical: Bool = false) {
    let o = vertical ? [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary : nil
    CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(s), CFRange(), CGPath(rect: CGRect(x: x, y: size.height - y - h, width: w, height: h), transform: nil), o), c)
  }

  /// 字は無く、横の行に見える帯だけがある、好きな大きさのページ(CoreGraphics では作れない大きさも、じかに書く)
  /// words なら、ページの真ん中に字も入れる
  static func sized(_ s: CGSize, words: Bool = false) -> Data {
    let n = { (v: CGFloat) in String(format: "%.0f", v) }
    let bars = (0..<16).map { k in "\(n(s.width * 0.15)) \(n(s.height * (0.2 + 0.04 * CGFloat(k)))) \(n(s.width * 0.7)) \(n(s.height * 0.02)) re f\n" }.joined() + (words ? "BT /F 1 Tf \(n(s.height * 0.01)) 0 0 \(n(s.height * 0.01)) \(n(s.width / 2)) \(n(s.height / 2)) Tm (rain day) Tj ET\n" : "")
    let objects = ["<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>", "<</Type/Page/Parent 2 0 R/MediaBox[0 0 \(n(s.width)) \(n(s.height))]/Contents 4 0 R/Resources<</Font<</F<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>>>>>>>",
                   "<</Length \(bars.utf8.count)>>stream\n\(bars)endstream"]
    var out = "%PDF-1.7\n", at: [Int] = []
    for (i, o) in objects.enumerated() {
      at.append(out.utf8.count)
      out += "\(i + 1) 0 obj\(o)endobj\n"
    }
    let start = out.utf8.count
    out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + at.map { String(format: "%010d 00000 n \n", $0) }.joined()
    return Data((out + "trailer<</Size \(objects.count + 1)/Root 1 0 R>>\nstartxref\n\(start)\n%%EOF").utf8)
  }

  static func make(size: CGSize = size, info: [CFString: Any] = [:], _ pages: [(CGContext) -> Void]) -> Data {
    let data = NSMutableData()
    var box = CGRect(origin: .zero, size: size)
    let c = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, info as CFDictionary)!
    for draw in pages {
      c.beginPDFPage(nil)
      draw(c)
      c.endPDFPage()
    }
    c.closePDF()
    return data as Data
  }
}

@MainActor
@Suite("PDF を字のまま取る")
struct PDFTextTests {
  /// 段落ごとの字(横書き)
  func paragraphs(_ p: ReadPage) -> [String] {
    var out: [Int: String] = [:]
    for l in p.lines { out[l.paragraph ?? -1, default: ""] += l.text }
    return out.sorted { $0.key < $1.key }.map(\.value)
  }

  func read(_ data: Data, _ i: Int = 0) async throws -> PDFText.Page { try #require(try await PDFText(data: data).page(i)) }

  @Test("横書き: 段落を字下げで分け、箱は左上が原点の pt")
  func horizontal() async throws {
    let p = try await read(MadePDF.make([{ MadePDF.put($0, MadePDF.text(MadePDF.story.joined(separator: "\n")), 40, 60, 320, 440) }]))
    #expect(p.source == .text && p.number == 1 && p.total == 1 && p.printed == nil)
    #expect(!p.page.vertical)
    #expect(paragraphs(p.page) == MadePDF.plain)
    let first = try #require(p.page.lines.first)
    #expect(abs(first.box.minX - 54) < 1 && first.box.minY > 55 && first.box.minY < 75 && abs(first.box.height - 14) < 1)
  }

  @Test("横書きの英語: 単語の間を残し、段落を、短く終わった行で分ける")
  func english() async throws {
    let a = "The lamp by the window kept its own hours. Nobody had wound the clock since spring, and still the kettle seemed to know when to sing. It sang twice."
    let b = "On the third evening a letter came. It had no stamp, only a pressed leaf and the word soon."
    let p = try await read(MadePDF.make([{ MadePDF.put($0, MadePDF.text(a + "\n" + b), 40, 60, 320, 440) }]))
    var got: [Int: [String]] = [:]
    for l in p.page.lines { got[l.paragraph!, default: []].append(l.text) }
    #expect(got.sorted { $0.key < $1.key }.map { $0.value.joined(separator: " ") } == [a, b])
  }

  @Test("横書きの2段組: 見出し → 左の段 → 右の段。段をまたぐ段落は切らない")
  func twoColumns() async throws {
    let all = MadePDF.story.joined(separator: "\n") as NSString
    let p = try await read(MadePDF.make([{ c in
      MadePDF.put(c, MadePDF.text("雨の日の傘について", size: 20), 40, 40, 330, 40)
      MadePDF.put(c, MadePDF.text(all.substring(from: 70)), 215, 110, 150, 400) // 右の段を先に描く
      MadePDF.put(c, MadePDF.text(all.substring(to: 70)), 40, 110, 150, 400)
    }]))
    #expect(paragraphs(p.page) == ["雨の日の傘について"] + MadePDF.plain)
  }

  @Test("縦書き: 列を右から左に並べ直し、ふりがなを外す。字下げが列の上の端に出る")
  func vertical() async throws {
    let s = MadePDF.text(MadePDF.story.joined(separator: "\n"), vertical: true, ruby: [("傘", "かさ"), ("駅員", "えきいん"), ("鳴", "な")])
    let p = try await read(MadePDF.make([{ MadePDF.put($0, s, 40, 60, 320, 440, vertical: true) }]))
    #expect(p.page.vertical)
    #expect(p.page.lines.map(\.text).joined() == MadePDF.plain.joined())
    #expect(p.page.ruby == 7)
    #expect(zip(p.page.lines, p.page.lines.dropFirst()).allSatisfy { $0.box.midX > $1.box.midX })
    let top = p.page.lines.map(\.box.minY).min()!
    #expect(p.page.lines.count { $0.box.minY - top > 14 * 0.6 } == 3)
  }

  @Test("縦書きの上下2段: 上の段を右から左、次に下の段")
  func tiers() async throws {
    let all = MadePDF.story.joined(separator: "\n") as NSString
    let p = try await read(MadePDF.make([{ c in
      MadePDF.put(c, MadePDF.text(all.substring(from: 62), vertical: true), 40, 300, 320, 200, vertical: true)
      MadePDF.put(c, MadePDF.text(all.substring(to: 62), vertical: true), 40, 60, 320, 200, vertical: true)
    }]))
    #expect(p.page.vertical)
    #expect(p.page.lines.map(\.text).joined() == MadePDF.plain.joined())
  }

  @Test("縦中横の数字は左から右に、列の中に残す")
  func sideBySide() {
    let g = { (t: String, x: CGFloat, y: CGFloat, w: CGFloat) in PDFLayout.Glyph(text: t, box: CGRect(x: x, y: y, width: w, height: 14), line: 0) }
    let gs = [g("第", 100, 0, 14), g("2", 107, 14, 7), g("1", 100, 14, 7), g("回", 100, 28, 14), g("の", 100, 42, 14), g("会", 100, 56, 14)]
    #expect(PDFLayout.page(gs).lines.map(\.text) == ["第12回の会"])
  }

  @Test("空白: 単語の間と全角の空白は残し、全角の字の間に補われた半角の空白は外す")
  func spaces() {
    let line = { (parts: [(String, PDFLayout.Space)]) in
      PDFLayout.page(parts.enumerated().map { i, p in PDFLayout.Glyph(text: p.0, box: CGRect(x: i * 16, y: 0, width: 14, height: 14), line: 0, space: p.1) }).lines.map(\.text)
    }
    #expect(line([("う", .none), ("。", .narrow), ("「", .none), ("で", .none)]) == ["う。「で"])
    #expect(line([("え", .none), ("！", .wide), ("と", .none)]) == ["え！ と"])
    #expect(line([("a", .narrow), ("b", .narrow), ("字", .none)]) == ["a b 字"])
  }

  @Test("上下の端の番号と、前後のページと同じ柱を、本文から外す。1ページにしか無い端の行は残す")
  func edges() async throws {
    for vertical in [false, true] {
      let draw = { (n: Int) in { (c: CGContext) in
        MadePDF.put(c, MadePDF.text("傘と鈴のはなし", size: 9), 40, 24, 200, 20)
        MadePDF.put(c, MadePDF.text(MadePDF.story[n], vertical: vertical), 40, 90, 320, 380, vertical: vertical)
        MadePDF.put(c, MadePDF.text("\(n + 41)", size: 9), 190, 530, 40, 20)
      } }
      let data = MadePDF.make([draw(0), draw(1), draw(2)])
      for i in 0..<3 {
        let p = try await read(data, i)
        #expect(p.printed == i + 41)
        #expect(p.page.lines.map(\.text).joined() == MadePDF.plain[i], "\(vertical) \(i)")
      }
      let one = try await read(MadePDF.make([draw(0)]))
      #expect(one.page.lines.map(\.text).joined().contains("傘と鈴のはなし"))
    }
  }

  @Test("回転と切り抜き: 見えている向きの座標で返し、切り抜きの外の字は返さない")
  func rotatedAndCropped() async throws {
    let data = MadePDF.make([{ c in
      MadePDF.put(c, MadePDF.text("外の字"), 40, 10, 200, 24)
      MadePDF.put(c, MadePDF.text("中の字をここに置いた"), 60, 100, 300, 24)
    }])
    let d = try #require(PDFDocument(data: data))
    let page = try #require(d.page(at: 0))
    page.setBounds(CGRect(x: 50, y: 0, width: 350, height: 500), for: .cropBox) // 上の 60pt と左の 50pt を切る
    let p = try await read(try #require(d.dataRepresentation()))
    #expect(p.page.lines.map(\.text) == ["中の字をここに置いた"])
    let b = try #require(p.page.lines.first).box
    #expect(abs(b.minX - 10) < 1 && b.minY < 40 && b.maxY > 54) // 100pt から始まる 14pt の字。上を 60pt 切った
    page.rotation = 180
    let turned = try await read(try #require(d.dataRepresentation()))
    let r = try #require(turned.page.lines.first?.box)
    #expect(abs(r.maxX - 340) < 1 && abs(r.maxY - (500 - b.minY)) < 1)
  }

  /// 字の代わりに絵だけを貼ったページ
  static func scan(_ draw: @escaping (CGContext) -> Void, number: String? = nil, page sheet: CGSize = MadePDF.size) -> Data {
    let page = PDFDocument(data: MadePDF.make([draw]))!
    let w = 1200, h = 1680
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    c.setFillColor(gray: 1, alpha: 1)
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.scaleBy(x: 3, y: 3)
    page.page(at: 0)!.draw(with: .mediaBox, to: c)
    let image = c.makeImage()!
    return MadePDF.make(size: sheet, [{ c in
      c.draw(image, in: CGRect(origin: .zero, size: sheet))
      if let number { MadePDF.put(c, MadePDF.text(number, size: 9), 190, 530, 40, 20) }
    }])
  }

  @Test("字の入っていないページは、絵にして読む(縦書き・横書き)。番号だけ字で入っていても同じ", arguments: [true, false])
  func scanned(_ vertical: Bool) async throws {
    let data = Self.scan({ MadePDF.put($0, MadePDF.text(MadePDF.story.joined(separator: "\n"), vertical: vertical, size: 16), 40, 60, 320, 440, vertical: vertical) }, number: "7")
    let p = try await read(data)
    #expect(p.source == .image && p.printed == 7)
    #expect(p.page.vertical == vertical)
    let got = p.page.lines.map(\.text).joined()
    #expect(got.contains("古い傘を一本ひろった") && got.contains("雨が少し楽しみになった"), "\(got)")
    let box = p.page.lines.dropFirst().reduce(p.page.lines[0].box) { $0.union($1.box) }
    #expect(CGRect(x: 30, y: 50, width: 340, height: 460).contains(box), "\(box)")
  }

  @Test("絵に刷られた番号も、本文に入れない")
  func scannedNumber() async throws {
    let p = try await read(Self.scan({
      MadePDF.put($0, MadePDF.text(MadePDF.story.joined(separator: "\n"), size: 16), 40, 60, 320, 440)
      MadePDF.put($0, MadePDF.text("128", size: 12), 185, 525, 60, 24)
    }))
    #expect(p.source == .image && p.printed == 128)
    #expect(p.page.lines.allSatisfy { PDFLayout.number($0.text) == nil })
    #expect(p.page.lines.map(\.text).joined().contains("雨が少し楽しみになった"))
  }

  @Test("途方もない大きさのページは空で返す。落ちない", arguments: [2e6, 1e20, 1e300] as [CGFloat])
  func absurd(_ side: CGFloat) async throws {
    for box in [CGSize(width: side, height: side), CGSize(width: 100, height: side), CGSize(width: side, height: 100)] {
      for words in [false, true] {
        let p = try await read(MadePDF.sized(box, words: words))
        #expect(p.page.lines.isEmpty)
      }
    }
  }

  @Test("大きいページを絵にするときも、画素の数に上限がある")
  func bigPages() {
    for (w, h) in [(400, 560), (3370, 2384), (10_000, 10_000), (14_400, 14_400), (14_400, 20), (200_000, 50)] as [(CGFloat, CGFloat)] {
      let s = PDFText.imageScale(CGSize(width: w, height: h))
      #expect(w * s * h * s <= PDFText.pixelLimit * 1.01 && max(w, h) * s <= PDFText.sideLimit + 1, "\(w)×\(h)")
      #expect(s > 0 && s <= 4)
    }
    #expect(PDFText.imageScale(CGSize(width: 400, height: 560)) == 4) // ふつうのページは、今までどおり
    #expect(PDFText.imageScale(CGSize(width: 842, height: 1191)) == CGFloat(2400) / 1191)
  }

  @Test("大きいスキャンのページ(10,000pt 四方)も読める")
  func bigScan() async throws {
    let p = try await read(Self.scan({ MadePDF.put($0, MadePDF.text(MadePDF.story.joined(separator: "\n"), size: 16), 40, 60, 320, 440) }, page: CGSize(width: 10_000, height: 14_000)))
    #expect(p.source == .image)
    #expect(p.page.lines.map(\.text).joined().contains("雨が少し楽しみになった"))
    #expect(p.page.lines.allSatisfy { CGRect(x: 0, y: 0, width: 10_000, height: 14_000).contains($0.box) })
    // 箱は、縮めて読んだ絵の中ではなく、元のページの中の位置
    let one = try await read(Self.scan({ MadePDF.put($0, MadePDF.text(MadePDF.story.joined(separator: "\n"), size: 16), 40, 60, 320, 440) }))
    let a = p.page.lines[0].box, b = one.page.lines[0].box
    #expect(abs(a.minX / 25 - b.minX) < 16 && abs(a.minY / 25 - b.minY) < 8 && abs(a.width / 25 - b.width) < 16) // 粗い絵では、枠が1字の中で揺れる
  }

  @Test("総ルビ: ふりがなの字数が本文より多くても、外すのはふりがな", arguments: [true, false])
  func allRuby(_ vertical: Bool) async throws {
    let s = MadePDF.text("朝霧山道古傘\n旅人静寂夕暮", vertical: vertical, size: 20, ruby: [("朝霧", "あさぎり"), ("山道", "やまみち"), ("古傘", "ふるがさ"), ("旅人", "たびびと"), ("静寂", "せいじゃく"), ("夕暮", "ゆうぐれ")])
    let p = try await read(MadePDF.make([{ c in MadePDF.put(c, s, 40, 80, 320, 400, vertical: vertical) }]))
    #expect(p.page.lines.map(\.text) == ["朝霧山道古傘", "旅人静寂夕暮"])
    #expect(p.page.ruby == 25)
  }

  @Test("大きい題の下の小さい字は、ふりがなではない")
  func underTitle() async throws {
    let p = try await read(MadePDF.make([{ c in
      MadePDF.put(c, MadePDF.text("雨の日の駅で", size: 32), 60, 150, 300, 60)
      MadePDF.put(c, MadePDF.text("古い傘を一本ひろった朝", size: 14), 60, 200, 300, 40)
    }]))
    #expect(p.page.lines.map(\.text) == ["雨の日の駅で", "古い傘を一本ひろった朝"])
    for gap in stride(from: 0.0, through: 12, by: 1.5) { // 題のすぐ下まで寄せても
      let p = try await read(MadePDF.make([{ c in
        MadePDF.put(c, MadePDF.text("雨の日の駅で", size: 32), 60, 150, 300, 60)
        MadePDF.put(c, MadePDF.text("古い傘を一本ひろった朝", size: 16), 60, 182 + gap, 300, 40)
      }]))
      #expect(p.page.lines.map(\.text) == ["雨の日の駅で", "古い傘を一本ひろった朝"], "\(gap)")
    }
  }

  @Test("絵にして読むページでも、注釈の字は本文に入れない")
  func note() async throws {
    let d = PDFDocument(data: Self.scan { MadePDF.put($0, MadePDF.text(MadePDF.story.joined(separator: "\n"), size: 16), 40, 60, 320, 300) })!
    let a = PDFAnnotation(bounds: CGRect(x: 40, y: 60, width: 320, height: 40), forType: .freeText, withProperties: nil)
    a.contents = "これは注釈です"
    a.font = NSFont(name: "HiraMinProN-W3", size: 20)
    a.fontColor = .black
    a.color = .clear
    d.page(at: 0)!.addAnnotation(a)
    let p = try await read(d.dataRepresentation()!)
    #expect(p.source == .image)
    let all = p.page.lines.map(\.text).joined()
    #expect(all.contains("雨が少し楽しみになった") && !all.contains("注釈"))
  }

  @Test("少しずらして二重に描いた太字は、1回だけ返す。同じ字が続く言葉は削らない", arguments: [true, false])
  func bold(_ vertical: Bool) async throws {
    let line = "「ああ、ささやかな、いいい声」とくくくと笑う"
    for dx in [0, 0.3, 0.8] as [CGFloat] {
      let p = try await read(MadePDF.make([{ c in
        for k in 0..<2 { MadePDF.put(c, MadePDF.text(line, vertical: vertical), 40 + CGFloat(k) * dx, 60, 320, 440, vertical: vertical) }
      }]))
      #expect(p.page.lines.map(\.text).joined() == line, "\(dx)")
    }
    let e = try await read(MadePDF.make([{ c in for k in 0..<2 { MadePDF.put(c, MadePDF.text("all tall bells will ring"), 40 + CGFloat(k) * 0.3, 60, 320, 440) } }]))
    #expect(e.page.lines.map(\.text) == ["all tall bells will ring"])
  }

  @Test("行の途中だけの太字・何行にもわたる太字も、1回だけ", arguments: [true, false])
  func boldParts(_ vertical: Bool) async throws {
    let (x, y) = vertical ? (300.0, 60.0) : (40.0, 60.0)
    let p = try await read(MadePDF.make([{ c in
      for (t, n, twice) in [("朝の駅で、", 0, false), ("古い傘の傘", 5, true), ("をひろった傘", 10, false)] {
        for k in 0..<(twice ? 2 : 1) {
          let at = CGFloat(n) * 14, dx = CGFloat(k) * 0.3
          MadePDF.put(c, MadePDF.text(t, vertical: vertical), vertical ? x + dx : x + at + dx, vertical ? y + at : y, vertical ? 30 : 200, vertical ? 200 : 30, vertical: vertical)
        }
      }
    }]))
    #expect(p.page.lines.map(\.text).joined() == "朝の駅で、古い傘の傘をひろった傘")
    let s = MadePDF.text(MadePDF.story.joined(separator: "\n"), vertical: vertical)
    let once = try await read(MadePDF.make([{ c in MadePDF.put(c, s, 40, 60, 320, 440, vertical: vertical) }]))
    let twice = try await read(MadePDF.make([{ c in for k in 0..<2 { MadePDF.put(c, s, 40 + CGFloat(k) * 0.3, 60, 320, 440, vertical: vertical) } }]))
    #expect(twice.page.lines.map(\.text) == once.page.lines.map(\.text))
    #expect(twice.page.lines.map(\.paragraph) == once.page.lines.map(\.paragraph))
  }

  @Test("縦書きの英語: 続く細い字を、二重の太字とみて削らない。二重に描いたものは1回だけ", arguments: ["HiraMinProN-W3", "HiraginoSans-W3"], [9, 14] as [CGFloat])
  func boldSideways(_ font: String, _ size: CGFloat) async throws {
    for line in ["Hello", "Twitter", "https", "illustration", "Wait......", "雨の日のHelloとTwitter"] {
      let s = NSMutableAttributedString(attributedString: MadePDF.text(line, vertical: true, size: size))
      s.addAttribute(.font, value: NSFont(name: font, size: size)!, range: NSRange(location: 0, length: s.length))
      for times in 1...2 {
        let p = try await read(MadePDF.make([{ c in for k in 0..<times { MadePDF.put(c, s, 40 + CGFloat(k) * 0.3, 60, 320, 440, vertical: true) } }]))
        #expect(p.page.lines.map(\.text).joined().filter { $0 != " " } == line, "\(times)")
      }
    }
  }

  @Test("何も無いページは空。範囲の外は nil")
  func blank() async throws {
    let t = try PDFText(data: MadePDF.make([{ _ in }]))
    let p = try #require(try await t.page(0))
    #expect(p.page.lines.isEmpty)
    let after = try await t.page(1), before = try await t.page(-1)
    #expect(after == nil && before == nil)
  }

  @Test("読めない字が2割を超えたら、字として使わない")
  func broken() {
    let g = { (t: String) in PDFLayout.Glyph(text: t, box: CGRect(x: 0, y: 0, width: 10, height: 10), line: 0) }
    #expect(PDFLayout.isReadable("読めるページ".map { g(String($0)) }))
    #expect(!PDFLayout.isReadable(["\u{FFFD}", "\u{E001}", "あ", "い"].map(g)))
    #expect(PDFLayout.isReadable(["\u{E001}", "あ", "い", "う", "え"].map(g)))
    #expect(!PDFLayout.isReadable([]))
  }

  @Test("合言葉の要る PDF・写しを禁じた PDF・PDF でないものは、理由を返して断る")
  func refused() {
    let draw: (CGContext) -> Void = { MadePDF.put($0, MadePDF.text("字"), 40, 60, 320, 440) }
    #expect(throws: PDFText.Refused.locked) { try PDFText(data: MadePDF.make(info: [kCGPDFContextUserPassword: "a", kCGPDFContextOwnerPassword: "b"], [draw])) }
    #expect(throws: PDFText.Refused.copyForbidden) { try PDFText(data: MadePDF.make(info: [kCGPDFContextOwnerPassword: "b", kCGPDFContextAllowsCopying: false], [draw])) }
    #expect(throws: PDFText.Refused.unreadable) { try PDFText(data: Data("字".utf8)) }
  }

  @Test("端の番号の形")
  func numbers() {
    #expect(["12", "- 12 -", "１２", "12 / 300", "―12―"].map(PDFLayout.number) == [12, 12, 12, 12, 12])
    #expect(["第12回", "12月", "2027年", "12345", "", "-"].allSatisfy { PDFLayout.number($0) == nil })
  }
}
