import Foundation
import Testing
@testable import YomirinKit

@MainActor
@Suite("EPUB の字を取る", .serialized)
struct EPUBTextTests {
  /// 本文(文は全部ここで作ったもの)を閉じた窓で開く。
  func page(_ body: String, _ css: String = "") async throws -> EPUBPage {
    let d = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>題</title><style>body { margin: 20px; font: 20px/1.8 'Hiragino Mincho ProN' } p { margin: 0; text-indent: 1em } \(css)</style></head><body>\(body)</body></html>".utf8)
    let e = try await opened { $0 == "a.xhtml" ? .init(data: d, mime: "application/xhtml+xml") : nil }
    try await e.show("a.xhtml")
    return e
  }
  /// 段落ごとの字
  func paragraphs(_ p: ReadPage) -> [String] {
    var out: [(Int?, String)] = []
    for l in p.lines { if let last = out.last, last.0 == l.paragraph { out[out.count - 1].1 += l.text } else { out.append((l.paragraph, l.text)) } }
    return out.map(\.1)
  }

  static let down = "html { writing-mode: vertical-rl }"
  static let story = ["朝の駅で、古い傘を一本ひろった。柄のところに小さな鈴がついていて、歩くたびに鳴る。駅員さんに届けると、持ち主はもう三年も来ていないという。", "「では、雨の日だけ借ります」とわたしは言った。"]
  static let body = "<h2>雨の駅</h2><p>\(story[0].replacing("古い傘", with: "古い<ruby>傘<rp>(</rp><rt>かさ</rt><rp>)</rp></ruby>"))</p>\n<p>\(story[1])</p>"

  @Test("段落ごとに、見出しも本文も順に取る。ふりがなは外す。行は重ならず、行の向きに並ぶ", arguments: [true, false])
  func story(_ vertical: Bool) async throws {
    let p = try await page(Self.body, vertical ? Self.down : "").read()
    #expect(p.vertical == vertical && p.ruby == 2)
    #expect(paragraphs(p) == ["雨の駅"] + Self.story)
    #expect(p.lines.count >= 4 && p.columns == (vertical ? p.lines.count : 0))
    for (a, b) in zip(p.lines, p.lines.dropFirst()) { #expect(vertical ? b.box.maxX <= a.box.minX + 1 : b.box.minY >= a.box.maxY - 1, "\(a) \(b)") }
    let size = { (l: ReadLine) in vertical ? l.box.width : l.box.height }
    #expect(size(p.lines[0]) > size(p.lines[2]) * 1.3) // 見出しの字は大きい
    #expect(p.lines.allSatisfy { CGRect(x: 0, y: 0, width: 800, height: 600).contains($0.box) })
    let head = vertical ? p.lines[1].box.minY - p.lines[2].box.minY : p.lines[1].box.minX - p.lines[2].box.minX
    #expect(abs(head - 20) < 2) // 字下げが、行の頭に出る
  }

  @Test("見えている範囲の字だけを返す。段落の途中からでも", arguments: [true, false])
  func part(_ vertical: Bool) async throws {
    let e = try await page(Self.body + String(repeating: "<p>鈴の音がした。</p>", count: 200), vertical ? Self.down : "")
    let all = try await e.read()
    #expect(all.lines.count < 40)
    let third = all.lines[3].box, half = try await e.read(in: vertical ? CGRect(x: 0, y: 0, width: third.maxX + 2, height: 600) : CGRect(x: 0, y: third.minY - 2, width: 800, height: 600 - third.minY))
    #expect(half.lines.map(\.text) == all.lines.dropFirst(3).map(\.text))
    _ = try await e.run(vertical ? "scrollTo(-2000, 0)" : "scrollTo(0, 2000)")
    let next = try await e.read()
    #expect(!next.lines.isEmpty && next.lines.allSatisfy { $0.text == "鈴の音がした。" })
    #expect(try await e.read(in: CGRect(x: -5000, y: -5000, width: 10, height: 10)).lines.isEmpty)
  }

  @Test("見えていない字は入れない")
  func hidden() async throws {
    let p = try await page("<p style=\"display:none\">あ</p><p style=\"visibility:hidden\">い</p><div style=\"opacity:0\"><p>う</p></div><p>見える。</p><script>え</script><!-- お -->").read()
    #expect(p.lines.map(\.text) == ["見える。"])
  }

  @Test("空白: 全角の間の改行は詰め、英語の語の間は1つ残す。強調や上付きで行を分けない")
  func spaces() async throws {
    let p = try await page("<p>朝の\n  駅で、<b>古い</b>\n傘を<i>ひろ</i>った<sup>1</sup>。</p><p>The  old\n<em>umbrella</em> rang,\(String(repeating: " ", count: 100))x<sup>2</sup> times.</p><p>第一章　雨</p>").read()
    #expect(paragraphs(p) == ["朝の駅で、古い傘をひろった1。", "The old umbrella rang, x2 times.", "第一章 雨"])
    #expect(p.lines.count == 3)
  }

  @Test("改行だけで段落を分けた本・ブロックの入れ子・頭の1字の飾り")
  func breaks() async throws {
    let p = try await page("<div>　一つめ。<br/>　二つめ。<br/>続き。<br/><br/>三つめ。<br/>「四つめ。」</div><div>外の字。<p>中の字。</p>また外。</div><p><span style=\"float:left;font-size:60px;line-height:1\">雨</span>が降る。</p>").read()
    #expect(paragraphs(p) == ["一つめ。", "二つめ。続き。", "三つめ。", "「四つめ。」", "外の字。", "中の字。", "また外。", "雨が降る。"])
    let last = try #require(p.lines.last)
    #expect(last.box.height < 40)
  }

  @Test("段組・縦中横・漢字の組(サロゲート・異体字)")
  func columns() async throws {
    let p = try await page("<p>左の段の字。</p><p>左の二行め。</p><p style=\"break-before: column\">右の段の字。</p>", "body { columns: 2; height: 200px; column-fill: auto }").read()
    #expect(paragraphs(p) == ["左の段の字。", "左の二行め。", "右の段の字。"])
    let v = try await page("<p>棚に<span style=\"text-combine-upright: all\">12</span>本の傘。</p><p>𠮷野と葛\u{E0100}の字。</p>", Self.down).read()
    #expect(v.lines.map(\.text) == ["棚に12本の傘。", "𠮷野と葛\u{E0100}の字。"])
  }

  @Test("名前を付けた要素で document の関数を隠しても読める")
  func clobber() async throws {
    let p = try await page("<p>読める。</p><img name=\"createTreeWalker\" alt=\"\"/><form name=\"body\"></form><img name=\"createRange\" alt=\"\"/>").read()
    #expect(p.lines.map(\.text) == ["読める。"])
  }

  @Test("字の無いページは空。長い章でも、見えている分だけなので遅くない")
  func long() async throws {
    #expect(try await page("<div></div>").read().lines.isEmpty)
    let e = try await page(String(repeating: "<p>\(Self.story[0])</p>", count: 3000), Self.down)
    let p = try await e.read()
    #expect(!p.lines.isEmpty && p.lines.count < 40)
    let one = try await page("<p>" + String(repeating: Self.story[0], count: 1500) + "</p>", Self.down).read()
    #expect(!one.lines.isEmpty && one.lines.count < 40)
    #expect(String(repeating: Self.story[0], count: 20).hasPrefix(one.lines.map(\.text).joined()))
  }
}
