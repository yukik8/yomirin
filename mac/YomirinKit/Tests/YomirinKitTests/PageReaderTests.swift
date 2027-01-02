import AppKit
import Testing
@testable import YomirinKit

// 縦書きの列とふりがなの見分け(tools/ocr-bench/bench.py・Android と同じ決まり)。山の幅と位置は作りもの(px)か、自作の文を組んだ絵で、字の誤り率は確かめない。
@Suite("撮った本文から、列とふりがなを見分け、読んだ行を列に振り分ける")
struct PageReaderTests {
  @Test("太い山は列、列の右脇の細い山はふりがな、隣の列から1列分離れた細めの山は短い列")
  func columns() {
    // 列: 幅 30・間隔 50(右から左へ)。ふりがな: 列の右脇の幅 8。短い列: 字の少ない列(幅 14)が1列分離れて
    var bands: [Range<Int>] = []
    for x in stride(from: 500, through: 200, by: -50) { bands.append(x..<(x + 30)) }
    bands.append(431..<439) // 400..<430 の列のすぐ右(ふりがな)
    bands.append(158..<172) // 200..<230 の列から1列分左(短い列)
    bands.append(0..<120) // 挿絵(太すぎる)
    let c = PageReader.columns(bands)
    #expect(c.cols.count == 8)
    #expect(c.cols.contains(158..<172))
    #expect(c.ruby == [431..<439])
    #expect(!c.cols.contains(0..<120))
    #expect(c.pitch == 50)
  }

  @Test("二、三字だけの短い列を、ふりがなと見なして塗らない(Android と同じ絵・同じ答え)")
  func shortColumns() throws {
    // 「い」だけの列は左右の線に割れ、左の線はふりがなほどの細さになる(#116)
    let file = PageGoldenTests.dir.appending(path: "../ocr/short.png").standardized
    let image = try #require(NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let f = try #require(PageFrames.gray(image, scale: 2.625))
    let c = PageReader.columns(PageReader.bands(f, background: PageReader.background(f)))
    #expect(c.cols == [73..<131, 160..<221, 255..<315, 351..<401, 440..<483, 519..<580, 607..<669, 698..<754, 785..<845, 873..<934])
    #expect(c.ruby == [225..<250, 853..<869, 939..<961, 962..<963])
  }

  @Test("本文も、1倍の画面の絵は 2px/pt に広げてから読む。箱の元になる位置は窓の pt のまま", arguments: [1, 2, 3] as [CGFloat])
  func enlarged(_ scale: CGFloat) throws {
    let text = TextRect(left: 40, top: 100, right: 340, bottom: 220, vertical: true)
    let part = try #require(PageReader.body(BookBandsTests.shot(0.1, .whole(pxPerPt: nil), scale: scale), text: text))
    #expect(part.rect == CGRect(x: 28, y: 88, width: 324, height: 144))
    #expect(part.scale == max(2, scale))
    #expect(part.image.width == Int(324 * part.scale) && part.image.height == Int(144 * part.scale))
  }

  @Test("山が無ければ列も無い")
  func empty() {
    #expect(PageReader.columns([]).cols.isEmpty)
    #expect(PageReader.columns([0..<3, 10..<12]).cols.isEmpty)
  }

  @Test("縦長の行は中心の入る列へ。横長の行と、どの列にも入らない行は外す")
  func assign() {
    let cols = [100..<130, 150..<180]
    let seen: [PageReader.Seen] = [
      .init(text: "あ", box: CGRect(x: 104, y: 10, width: 22, height: 200), paragraph: 0),
      .init(text: "い", box: CGRect(x: 152, y: 10, width: 24, height: 120), paragraph: 0),
      .init(text: "う", box: CGRect(x: 150, y: 140, width: 26, height: 60), paragraph: 0),
      .init(text: "横", box: CGRect(x: 100, y: 300, width: 200, height: 20), paragraph: 1),
      .init(text: "外", box: CGRect(x: 300, y: 10, width: 24, height: 200), paragraph: 1),
    ]
    let (got, missed) = PageReader.assign(seen, to: cols, median: 30)
    #expect(got.map { $0.map(\.text) } == [["あ"], ["い", "う"]])
    #expect(missed == 1)
  }
}
