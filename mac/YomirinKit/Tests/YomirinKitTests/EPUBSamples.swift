import Foundation
import Testing
@testable import YomirinKit

/// 本物の画面で窓を見るための、自作の EPUB(本物の本の文は入れない)。書き出し先を渡したときだけ、ファイルにする:
///   cd mac/YomirinKit && YOMIRIN_EPUB_OUT=<フォルダ> swift test --filter EPUBSamples
@MainActor
@Suite("試し用の EPUB", .serialized)
struct EPUBSamples {
  struct Sample {
    var name: String
    var bodies: [String]
    var css = ""
    var direction = ""
    var more: [MadeZip.Part] = []
  }

  static let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 600 400\"><rect width=\"600\" height=\"400\" fill=\"#cfe3ee\"/><circle cx=\"300\" cy=\"200\" r=\"120\" fill=\"#e58b7b\"/></svg>"
  static let rtl = " page-progression-direction=\"rtl\""
  static var all: [Sample] {
    let long = EPUBBookTests.body(25), short = EPUBBookTests.body(6, "号")
    let media = short + "<video src=\"a.mp4\" controls=\"\"></video><p>動画のあとの字。</p><p><audio src=\"a.mp3\" controls=\"\"></audio></p>" + short
    // 1章め: 折り返しの要るコードと長い語。2章め: 段をまたぐ見出し。3章め: 途中で改ページする章題。4章め: 字の無い画面が続く
    let code = (1...12).map { "let line\($0) = \"" + (1...30).map { "part\($0)" }.joined(separator: "_") + "\" // \($0) 行め" }.joined(separator: "\n")
    let hard = [
      "<p>長いコード。</p><pre><code>\(code)</code></pre><p>長い語: \((1...90).map { "word\($0)" }.joined())。ここまで。</p>",
      long + EPUBBookTests.body(12, "号"),
      "<h2>一つめの節</h2><p>この節は短い。</p><h2>二つめの節</h2><p>新しい1枚から始まる。</p>",
      "<p>このあと、白い紙が続く。</p><div style=\"block-size: 2400px\"></div><p>白い紙のあと。</p>",
    ]
    let hardCSS = "h1 { column-span: all } h2 { break-before: page }"
    return [
      .init(name: "縦書き", bodies: [long, "<p>短い章。</p>", short], css: EPUBTextTests.down, direction: rtl),
      .init(name: "横書き", bodies: [long, "<p>短い章。</p>", short]),
      // 2章めは文法の壊れた XHTML、3章めは束の中で壊れていて開けない(白い紙になる)
      .init(name: "壊れた章", bodies: [short, "<p>雨の&nbsp;駅。<br>傘の章。</p>", "壊", "<p>壊れた章のあと。</p>" + short]),
      .init(name: "大きい本", bodies: (0..<30).map { _ in EPUBBookTests.body(600) }, css: EPUBTextTests.down, direction: rtl),
      .init(name: "動画と音声の札(縦)", bodies: [media], css: EPUBTextTests.down, direction: rtl),
      .init(name: "動画と音声の札(横)", bodies: [media]),
      .init(name: "絵", bodies: ["<img src=\"a.svg\"/>", short + "<p><img src=\"a.svg\" width=\"300\"/></p>" + short], more: [.init(name: "OEBPS/a.svg", data: Data(svg.utf8))]),
      .init(name: "リンク", bodies: ["<p><a href=\"https://example.com/\">外へのリンク</a>(押しても何も起きない)</p><p><a href=\"c1.xhtml\">次の章へのリンク</a></p>" + short, short]),
      .init(name: "はみ出しやすい形(横)", bodies: hard, css: hardCSS),
      .init(name: "はみ出しやすい形(縦)", bodies: hard, css: hardCSS + EPUBTextTests.down, direction: rtl),
    ]
  }

  @Test("どれも開けて、先へ進める。書き出し先があれば、ファイルにする")
  func write() async throws {
    let out = ProcessInfo.processInfo.environment["YOMIRIN_EPUB_OUT"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    for s in Self.all {
      let data = MadeZip(parts: EPUBBookTests().parts(s.bodies, s.css, direction: s.direction, more: s.more, title: s.name)).data
      let p = EPUBPager(EPUBBook(try EPUBFile(data: data)), title: "", data: data)
      let first = try #require(await p.make(EPUBPagerTests.fit))
      #expect(p.title == s.name && first.image != nil && p.turn(1) && !first.isLast, "\(s.name)")
      if let out {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try data.write(to: out.appending(path: "\(s.name).epub"))
      }
    }
  }
}
