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
