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

  nonisolated static let down = "html { writing-mode: vertical-rl }"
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
    let p = try await page("<p style=\"display:none\">あ</p><p style=\"visibility:hidden\">い</p><div style=\"opacity:0\"><p>う</p></div><p>見える。</p><script>え</script><!-- お --><p>箱の<span style=\"display:contents\">無い</span>字。<span style=\"display:contents;visibility:hidden\">か</span></p>").read()
    #expect(p.lines.map(\.text) == ["見える。", "箱の無い字。"])
  }

  @Test("空白: 全角の間の改行は詰め、英語の語の間は1つ残す。強調や上付きで行を分けない")
  func spaces() async throws {
    let p = try await page("<p>朝の\n  駅で、<b>古い</b>\n傘を<i>ひろ</i>った<sup>1</sup>。</p><p>The  old\n<em>umbrella</em> rang,\(String(repeating: " ", count: 100))x<sup>2</sup> times.</p><p>第一章　雨</p>").read()
    #expect(paragraphs(p) == ["朝の駅で、古い傘をひろった1。", "The old umbrella rang, x2 times.", "第一章 雨"])
    #expect(p.lines.count == 3)
  }

  @Test("改行だけで段落を分けた本・ブロックの入れ子・頭の1字の飾り")
  func breaks() async throws {
    let p = try await page("<div>　一つめ。<br/>　二つめ。<br/>続き。<br/><br/>三つめ。<br/>「四つめ。」<br/>――五つめ。<br/>(六つめ)</div><div>外の字。<p>中の字。</p>また外。</div><p><span style=\"float:left;font-size:60px;line-height:1\">雨</span>が降る。</p>").read()
    #expect(paragraphs(p) == ["一つめ。", "二つめ。続き。", "三つめ。", "「四つめ。」", "――五つめ。", "(六つめ)", "外の字。", "中の字。", "また外。", "雨が降る。"])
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

  @Test("要素の関数や値を、部品の名前で隠した章でも読める", arguments: ["parentElement", "closest", "checkVisibility", "textContent", "localName", "nodeType", "getBoundingClientRect", "getClientRects", "float"])
  func clobberElement(_ name: String) async throws {
    let p = try await page("<form style=\"display:inline\">字の<input name=\"\(name)\" type=\"hidden\"/>章。</form>").read()
    #expect(p.lines.map(\.text).joined() == "字の章。")
  }

  @Test("読むのに長くかかる章は、途中でやめて tooLong と答える。窓は、次のページでまた使える")
  func endless() async throws {
    let heavy = "<div style=\"display:grid\"><p style=\"grid-area:1/1;width:1px;letter-spacing:-20px;white-space:nowrap;margin:200px\">\(String(repeating: "字", count: 20_000))</p></div>"
    let e = try await page(heavy), t = Date()
    await #expect(throws: EPUBPage.Refused.tooLong) { _ = try await e.read(within: .milliseconds(300)) }
    #expect(Date().timeIntervalSince(t) < 60)
    try await e.show("a.xhtml")
    await #expect(throws: EPUBPage.Refused.tooLong) { _ = try await e.run("while (true) {}", within: .milliseconds(200)) }
  }

  @Test("頭の字の飾り(::first-letter)があっても、頭も終わりも落とさない", arguments: [true, false])
  func firstLetter(_ vertical: Bool) async throws {
    for css in ["font-weight: bold", "font-size: 2em", "float: left; font-size: 3em"] {
      for (body, text) in [("雨が降る。古い傘をひらく。", "雨が降る。古い傘をひらく。"), ("「雨だ」で終わり", "「雨だ」で終わり"), ("<b>雨</b>が降る。", "雨が降る。"), ("An old umbrella.", "An old umbrella."), ("\(Self.story[0])", Self.story[0])] {
        let p = try await page("<p>\(body)</p><p>次。</p>", "p::first-letter { \(css) } \(vertical ? Self.down : "")").read()
        #expect(paragraphs(p) == [text, "次。"], "\(css)")
      }
    }
  }

  @Test("画面に出ていない短い字(代わりの字・欄の中の字・閉じた答え)を、段落の頭の字とみない", arguments: ["", "p::first-letter, details::first-letter { font-size: 2em }"])
  func unseen(_ css: String) async throws {
    let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"20\">"
    for hidden in ["<object data=\"own.png\" type=\"image/png\" width=\"50\" height=\"50\">代わり</object>", "\(svg)<defs><text>図</text></defs></svg>", "\(svg)図</svg>", "<wbr>折</wbr>", "<audio>音声</audio>", "<video>動画</video>", "<canvas>図</canvas>", "<progress>進み</progress>", "<meter>量</meter>", "<textarea>欄</textarea>", "<object data=\"own.png\" type=\"image/png\">代わり</object>", "<object data=\"own.png\" type=\"image/png\" height=\"50\">代わり</object>", "<object data=\"own.png\" type=\"image/png\" style=\"border:1px solid\">代わり</object>", "<object data=\"own.png\" type=\"image/png\" style=\"border:1px solid;box-sizing:border-box\">代わり</object>", "<object data=\"own.png\" type=\"image/png\"><b>代</b></object>", "<span style=\"display:inline-block;width:20px;height:20px;content-visibility:hidden\">隠</span>", "<span style=\"display:inline-block;width:20px;height:20px;content-visibility:hidden\"><b>隠</b></span>"] {
      let p = try await page("<p>\(hidden)本文。</p><p>\(hidden)</p><p>次。</p>", css).read()
      #expect(paragraphs(p) == ["本文。", "次。"], "\(hidden)")
    }
    #expect(try await page("<p>問い。</p><details><summary>見る。</summary>答え</details><p>次。</p>", css).read().lines.map(\.text) == ["問い。", "見る。", "次。"])
  }

  @Test("図に入れたふつうの段落(foreignObject)も、頭の字から取る", arguments: ["", "p::first-letter { font-size: 2em }"])
  func foreign(_ css: String) async throws {
    let p = try await page("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"300\" height=\"100\"><foreignObject width=\"300\" height=\"100\"><p xmlns=\"http://www.w3.org/1999/xhtml\"><b>雨</b>が降る。</p></foreignObject></svg><p>次。</p>", css).read()
    #expect(paragraphs(p) == ["雨が降る。", "次。"])
  }

  @Test("文の途中の数式で、段落を切らない。別の行に置いた数式は分ける", arguments: [true, false])
  func math(_ vertical: Bool) async throws {
    let math = { (more: String) in "<math xmlns=\"http://www.w3.org/1998/Math/MathML\"\(more)><mi>x</mi><mo>=</mo><mn>2</mn></math>" }
    let p = try await page("<p>次の\(math(""))を解く。</p><p>\(math(""))が答え。</p><p>次の式。\(math(" display=\"block\""))を解く。</p>", vertical ? Self.down : "").read()
    #expect(paragraphs(p).map { $0.replacing(" ", with: "") } == ["次のx=2を解く。", "x=2が答え。", "次の式。", "x=2", "を解く。"])
  }

  @Test("画面に出ている代わりの字(object)は落とさない", arguments: ["", "p::first-letter { font-size: 2em }"])
  func fallback(_ css: String) async throws {
    for o in ["<object data=\"none.bin\" type=\"application/x-none\"><p><b>代</b>わりの字。</p><p>雨。</p></object>", "<object><p><b>代</b>わりの字。</p><p>雨。</p></object>", "<p><object>代<b>わ</b>りの字。</object></p><p><object>雨。</object></p>", "<p><object width=\"200\" style=\"padding:4px\">代<b>わ</b>りの字。</object></p><p><object style=\"width:30px\">雨。</object></p>"] {
      #expect(paragraphs(try await page("\(o)<p>次。</p>", css).read()) == ["代わりの字。", "雨。", "次。"], "\(o)")
    }
  }

  @Test("頭の字の飾りは、どんな見た目でも・見た目が替わらなくても・外側のブロックのものでも、頭の字と1字の段落を落とさない", arguments: ["p::first-letter { -webkit-initial-letter: 3 }", "p::first-letter { font-size: 1em }", "p::first-letter { font-weight: normal }", "p::first-letter { word-spacing: 1px }", "p::first-letter { text-emphasis: dot }", "p::first-letter { opacity: 0.9 }", "p::first-letter { box-shadow: 0 0 1px red }", "p, p::first-letter { font-weight: bold }", "b { display: contents } p::first-letter { color: red }", "p::first-letter { color: red }", "p::first-letter { margin-right: 2px }", "p::first-letter { background: red }", "div::first-letter { font-weight: bold }"])
  func firstLetterKinds(_ css: String) async throws {
    #expect(paragraphs(try await page("<div><p><b>雨</b>が降る。</p><p>雨。</p></div><p>次。</p>", css).read()) == ["雨が降る。", "雨。", "次。"])
  }

  @Test("頭の飾りの字は、段落の頭が見えている範囲の外なら、途中の行に付けない")
  func firstLetterAbove() async throws {
    let e = try await page("<p><b>雨</b>\(Self.story[0])\(Self.story[0])</p>", "p::first-letter { float: left; font-size: 3em }")
    let all = try await e.read(), third = all.lines[2]
    #expect(all.lines[0].text.hasPrefix("雨朝の駅で"))
    let rest = try await e.read(in: CGRect(x: 0, y: third.box.minY - 2, width: 800, height: 400))
    #expect(rest.lines.map(\.text) == all.lines.dropFirst(2).map(\.text))
  }

  @Test("読み上げ用に隠した字・切り取られて見えない字は入れない。切り取りの外に置いた字は入れる")
  func clipped() async throws {
    let p = try await page("""
      <p>見える。<span style="position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0,0,0,0);white-space:nowrap">読み上げ用</span></p>
      <p style="clip-path:inset(50%)">切り抜き</p><div style="height:0;overflow:hidden"><p>たたんだ字</p></div>
      <div style="height:40px;overflow:hidden"><p>入る行。<br/><br/><br/>はみ出た行。</p></div>
      <div style="height:10px;overflow:hidden"><p style="position:absolute;top:300px">外に置いた字。</p></div>
      """).read()
    #expect(p.lines.map(\.text) == ["見える。", "入る行。", "外に置いた字。"])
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
