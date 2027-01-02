import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import YomirinKit

/// 2 秒おきに読んだものとして確かめる
private struct Judge {
  var identity: BookIdentity, at = Date(timeIntervalSince1970: 0)
  init(title: String) { identity = BookIdentity(title: title) }
  mutating func judge(_ info: BookBands.Info?) -> BookVerdict {
    at += 2
    return identity.judge(info, at: at)
  }
  mutating func takeDoubt() -> Bool { identity.takeDoubt() }
}

// 帯の行は、Kindle for Mac の本の窓(1111×875pt)で読めた位置と大きさを写したもの。文字は作りもの。
@Suite("Kindle の窓の帯から、本の窓か・書名を見分ける")
struct BookBandsTests {
  typealias L = BookBands.Line
  let width: CGFloat = 1111
  let titleBar = L("Kindle", CGRect(x: 233, y: 9, width: 45, height: 14.9))
  let head = L("みどりの舟", CGRect(x: 509, y: 61, width: 93, height: 11.5))
  // 縦書きの本文の上の端(大きい字が横に並んで1行に読める)
  let bodyTop = L("あいうえおかきくけこさしすせそたち", CGRect(x: 302, y: 103, width: 594, height: 17.9))
  let pages = L("23ページ中の3ページ目", CGRect(x: 144, y: 840, width: 108, height: 11.5))
  let percent = L("7%", CGRect(x: 951, y: 840, width: 18, height: 9.7))

  @Test("下にページと % があれば本の窓。書名は真ん中の小さい字の行(窓の題と本文は外す)")
  func book() {
    let info = BookBands.parse(top: [titleBar, bodyTop, head], bottom: [pages, percent], width: width)
    #expect(info.isBook)
    #expect(info.title == "みどりの舟")
    #expect(info.page == 3)
    #expect(info.total == 23)
    #expect(info.percent == 7)
  }

  @Test("ページの表示を位置や残り時間に替えても、% だけでも本の窓")
  func footers() {
    let loc = L("位置No. 105/2050", pages.box)
    #expect(BookBands.parse(top: [], bottom: [loc], width: width).isBook)
    #expect(BookBands.parse(top: [], bottom: [L("章の残り時間: 5分", pages.box)], width: width).isBook)
    #expect(BookBands.parse(top: [], bottom: [percent], width: width).isBook)
    let en = BookBands.parse(top: [], bottom: [L("Page 3 of 23", pages.box)], width: width)
    #expect(en.page == 3 && en.total == 23)
  }

  @Test("下にページも % も無ければ本ではない(書名も返さない)")
  func notBook() {
    let info = BookBands.parse(top: [titleBar, head], bottom: [L("すべて", pages.box), L("並べ替え", percent.box)], width: width)
    #expect(!info.isBook)
    #expect(info.title == nil)
    // 文の中の % は本の下の帯とみなさない
    #expect(!BookBands.parse(top: [], bottom: [L("売上 30% 増", pages.box)], width: width).isBook)
  }

  @Test("字の大きさを上げた本: 柱はページの行より大きくても書名。本文の上の端の行は書名にしない")
  func titleLarger() {
    // 字の大きさを上げた窓(1173×842pt)で読めた大きさ
    let head = L("みどりの舟", CGRect(x: 525, y: 58, width: 120, height: 13.7))
    let body = L("あいうえお", CGRect(x: 560, y: 103, width: 90, height: 13.6))
    let pages = L("23ページ中の3ページ目", CGRect(x: 144, y: 807, width: 108, height: 10.0))
    let percent = L("7%", CGRect(x: 1010, y: 807, width: 18, height: 8.5))
    #expect(BookBands.parse(top: [body, head], bottom: [pages, percent], width: 1173).title == "みどりの舟")
    #expect(BookBands.parse(top: [body], bottom: [pages, percent], width: 1173).title == nil)
  }

  @Test("真ん中に無い行・字の大きさが違う行・本文の行は書名にしない。候補が2つなら上のもの")
  func titlePick() {
    let left = L("みどりの舟", CGRect(x: 40, y: 61, width: 93, height: 11.5))
    #expect(BookBands.parse(top: [left], bottom: [pages], width: width).title == nil)
    let second = L("第一章", CGRect(x: 525, y: 70, width: 60, height: 11.5))
    #expect(BookBands.parse(top: [second, head], bottom: [pages], width: width).title == "みどりの舟")
    let big = L("みどりの舟", CGRect(x: 480, y: 40, width: 150, height: 30))
    #expect(BookBands.parse(top: [big], bottom: [pages], width: width).title == nil)
    // 上の帯だけを後から読むとき(字の高さは下の帯で読んだもの)
    #expect(BookBands.parse(top: [titleBar, head], bottom: [], width: width, chromeHeight: 11.5).title == "みどりの舟")
  }

  // 以下の位置は、1173×805pt と 900×650pt の窓(Kindle for Mac)で読めたもの
  @Test("横に注釈の欄を開いた窓: ページの行と % の並びから本文の幅を出し、その真ん中の書名を読む", arguments: [(1173, 143, 760, 452), (900, 120, 510, 314)] as [(CGFloat, CGFloat, CGFloat, CGFloat)])
  func pane(_ width: CGFloat, _ left: CGFloat, _ right: CGFloat, _ mid: CGFloat) {
    let head = L("みどりの舟", CGRect(x: mid - 48, y: 60, width: 96, height: 12)), note = L("注釈", CGRect(x: width - 148, y: 40, width: 27, height: 15.5))
    let foot = [L("23ページ中の13ページ目", CGRect(x: left, y: 600, width: 113, height: 10.3)), L("56%", CGRect(x: right - 23, y: 600, width: 23, height: 10.3))]
    let info = BookBands.parse(top: [note, head], bottom: foot, width: width)
    #expect(info.title == "みどりの舟")
    #expect(abs((info.pane ?? 0) - 270) < 4)
    // % を読み損ねても、書名の位置で分かる。狭すぎる幅は欄とみなさない
    let blind = BookBands.parse(top: [note, head], bottom: [foot[0]], width: width)
    #expect(blind.title == "みどりの舟" && abs((blind.pane ?? 0) - 270) < 4)
    let center = L("みどりの舟", CGRect(x: width / 2 - 48, y: 60, width: 96, height: 12))
    #expect(BookBands.parse(top: [center], bottom: [foot[0]], width: width).pane == 0)
    let near = L("56%", CGRect(x: width - left - 150 - 23, y: 600, width: 23, height: 10.3))
    #expect(BookBands.parse(top: [], bottom: [foot[0], near], width: width).pane == 0)
    #expect(BookBands.parse(top: [], bottom: [foot[0], L("72⅜", foot[1].box)], width: width).percent == 72)
    // 欄が無ければ 0、書名も % も読めなければ分からない
    #expect(BookBands.parse(top: [], bottom: [pages, percent], width: 1111).pane == 0)
    #expect(BookBands.parse(top: [], bottom: [pages], width: 1111).pane == nil)
  }

  @Test("本の中のページの一覧: ページの表示が下の帯より上の真ん中にある。目次で頭が隠れていても分かる。本棚の「続きを読む」とは取り違えない")
  func overviewLine() {
    let at = { (t: String, x: CGFloat, w: CGFloat) in BookBands.overviewLine([L(t, CGRect(x: x, y: 704, width: w, height: 15.5))], width: 1173) }
    #expect(at("23ページ中の14ページ目・草を読み終えるまで：1分・60%・みどりの舟", 378, 415) != nil)
    #expect(at("23ページ中の23ページ目・98%・みどりの舟", 447, 278) != nil)
    #expect(at("ージ中の12ページ目・草を読み終えるまで：1分・50％・みどりの舟", 409, 384) != nil)
    #expect(at("Page 14 of 23 · 60% · みどりの舟", 447, 278) != nil)
    #expect(at("23ページ中の13ページ目・草を読み終えるまで：1分・56％", 245, 409) != nil) // 右に注釈の欄
    #expect(at("位置No. 1200/3000・60%", 447, 278) != nil)
    #expect(at("Location 1200 of 3000 · 60%", 447, 278) != nil)
    #expect(at("みどりの舟・60%まで読んでいます", 447, 278) == nil)
    #expect(at("23ページ中の3ページ目", 144, 108) == nil)
  }

  @Test("広い帯は、どの 500pt の行も切れ端のどれかに丸ごと入るように分ける。狭い帯は分けない", arguments: [900, 1001, 1173, 1400, 1900, 2560, 3440] as [CGFloat])
  func tiles(_ width: CGFloat) {
    let xs = BookBands.tiles(width)
    #expect(xs.first == 0 && (xs.count == 1) == (width <= 1000))
    guard xs.count > 1 else { return }
    #expect(xs.last == width - 1000)
    for x in stride(from: CGFloat(0), through: width - 500, by: 10) { #expect(xs.contains { x >= $0 && x + 499 <= $0 + 1000 }) }
  }

  @Test("重ねた所で2度読んだ行は1つにし、切れた行より丸ごと読めた行を採る。どこでも切れた行は、範囲をつなぐ。別の行は残す")
  func merged() {
    let box = { (x: CGFloat, w: CGFloat) in CGRect(x: x, y: 20, width: w, height: 10) }
    let full = L("23ページ中の11ページ目", box(1_050, 113)), other = L("44%", box(1_735, 23)), below = L("本文", CGRect(x: 1_050, y: 50, width: 40, height: 10))
    let got = BookBands.sorted([
      .init(line: L("23ページ中の11ペー", box(1_050, 90)), openRight: true), .init(line: L("23ページ中の1ページ目", box(1_051, 112))), .init(line: full), .init(line: other), .init(line: below),
      .init(line: L("とても長い書名の", box(300, 300)), openRight: true), .init(line: L("長い書名の終わり", box(400, 500)), openLeft: true),
    ])
    #expect(Set(got.whole.map(\.text)) == [full.text, other.text, below.text])
    #expect(got.cut == [box(300, 600)])
  }

  @Test("書名のすぐ横の印や見出しは、書名に付けない。真ん中からずれていない割れた書名は、つないだまま")
  func neighbour() {
    let read = { (lines: [BookBands.Line]) in BookBands.parse(top: lines, bottom: [], width: 1_000, chromeHeight: 10).title }
    let long = L("長い書名の本", CGRect(x: 350, y: 60, width: 300, height: 11))
    #expect(read([long, L("Aa", CGRect(x: 680, y: 60, width: 16, height: 11))]) == "長い書名の本")
    #expect(read([L("目次", CGRect(x: 300, y: 60, width: 22, height: 11)), long]) == "長い書名の本")
    #expect(read([L("長い書名", CGRect(x: 420, y: 60, width: 60, height: 11)), L("上", CGRect(x: 510, y: 60, width: 11, height: 11)), L("改訂版の本", CGRect(x: 540, y: 60, width: 40, height: 11))]) == "長い書名 上 改訂版の本")
  }

  @Test("欄が開いていて、書名のすぐ横に印があっても、始めた本なら書名に付けない。続きの字のある別の本は、始めた本とみなさない")
  func neighbourWithPane() {
    // 幅 1000・欄 268(本文側の真ん中は 366)
    let read = { (lines: [BookBands.Line], book: String?) in BookBands.parse(top: lines, bottom: [], width: 1_000, chromeHeight: 10, pane: 268, book: book) }
    let title = L("こころ", CGRect(x: 349, y: 60, width: 34, height: 11)), mark = L("Aa", CGRect(x: 405, y: 60, width: 16, height: 11))
    let got = read([title, mark], "こころ")
    #expect(got.title == "こころ" && abs((got.pane ?? 0) - 268) < 4)
    #expect(read([title, mark], "別の本").title == "こころ Aa")
    let other = [L("こころ", CGRect(x: 322, y: 60, width: 34, height: 11)), L("続編の話", CGRect(x: 366, y: 60, width: 44, height: 11))]
    #expect(read(other, "こころ").title == "こころ 続編の話")
  }

  @Test("上の帯の、柱より下にある本文の切れた行は読み直さない(柱の切れた行は読み直す)")
  func bodyInTopBand() async throws {
    let w = 1_900, long = String(repeating: "山の上の小さな図書館で見つけた古い手紙", count: 5)
    let image = band(w, [(long, CGFloat(w) / 2)])
    let rect = CGRect(x: 0, y: 0, width: w, height: 120) // 字は上から 65pt 前後
    #expect(try await BookBands.lines(in: image, rect: rect, until: 40).isEmpty)
    #expect(try await BookBands.lines(in: image, rect: rect, until: 90).count == 1)
  }

  /// 字の小さい帯(2px/pt)を描く。x は行の真ん中
  private func band(_ w: Int, _ items: [(text: String, x: CGFloat)]) -> CGImage {
    let ctx = CGContext(data: nil, width: w * 2, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w * 2, height: 240))
    for (text, x) in items {
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("HiraginoSans-W3" as CFString, 24, nil),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.95, alpha: 1),
      ]))
      ctx.textPosition = CGPoint(x: x * 2 - CTLineGetTypographicBounds(line, nil, nil, nil) / 2, y: 110)
      CTLineDraw(line, ctx)
    }
    return ctx.makeImage()!
  }

  @Test("とても広い帯でも、小さい字の書名と端の行を、正しい位置で読める(本物の文字認識)", arguments: [1900, 2560, 3440])
  func wideBand(_ w: Int) async throws {
    let got = try await BookBands.lines(in: band(w, [("みどりの舟", CGFloat(w) / 2), ("23ページ中の14ページ目", 203)]), rect: CGRect(x: 0, y: 1_000, width: w, height: 120))
    let title = try #require(got.first { $0.text == "みどりの舟" })
    #expect(abs(title.box.midX - CGFloat(w) / 2) < 6 && abs(title.box.midY - 1_060) < 10)
    #expect(got.filter { $0.text.contains("ページ目") }.count == 1 && got.count == 2)
  }

  @Test("短い書名も読める(本物の文字認識)", arguments: [1100, 1173, 1210, 1400, 1700], ["草枕", "道草", "こころ"])
  func shortTitle(_ w: Int, _ title: String) async throws {
    let got = try await BookBands.lines(in: band(w, [(title, CGFloat(w) / 2), ("Kindle", 255)]), rect: CGRect(x: 0, y: 0, width: w, height: 120))
    #expect(got.contains { $0.text == title })
  }

  @Test("重なりより長い書名と一覧の行も、切れずに1行で読める(本物の文字認識)", arguments: [1210, 1400, 1600, 1700, 1800, 1900, 2560], [40, 55, 75])
  func longLine(_ w: Int, _ n: Int) async throws {
    let title = String("山の上の小さな図書館で見つけた古い手紙と海の町へ向かう長い旅の記録そして雨の夜に聞いた歌の続きを探しに行くふたりの子どもと青い鳥の物語をもう一度はじめから".prefix(n))
    let rect = CGRect(x: 0, y: 0, width: w, height: 120)
    let head = try await BookBands.lines(in: band(w, [(title, CGFloat(w) / 2)]), rect: rect)
    #expect(head.count == 1 && BookBands.similar(head[0].text, title) && head[0].text.count == n && abs(head[0].box.midX - CGFloat(w) / 2) < 8)
    let low = try await BookBands.lines(in: band(w, [("23ページ中の14ページ目・60%・" + title, CGFloat(w) / 2)]), rect: rect)
    let line = try #require(BookBands.overviewLine(low, width: CGFloat(w)))
    #expect(low.count == 1 && BookBands.titleInOverview(line.text).map { BookBands.similar($0, title) && $0.count == n } == true)
  }

  @Test("一覧の行の終わりから書名を取り出す")
  func overviewTail() {
    #expect(BookBands.titleInOverview("23ページ中の11ページ目・章を読み終えるまで：1分・44％・みどりの舟・上") == "みどりの舟・上")
    #expect(BookBands.titleInOverview("Page 14 of 23 · 60% · みどりの舟") == "みどりの舟")
    #expect(BookBands.titleInOverview("23ページ中の14ページ目・60%") == nil)
  }

  @Test("とても広い窓で % を読み損ねても、注釈の欄を見落とさない")
  func wide() {
    let w: CGFloat = 2560, head = L("みどりの舟", CGRect(x: (w - 270) / 2 - 48, y: 60, width: 96, height: 12))
    let info = BookBands.parse(top: [head], bottom: [L("23ページ中の13ページ目", CGRect(x: 300, y: 1_300, width: 113, height: 10.3))], width: w)
    #expect(info.title == "みどりの舟" && abs((info.pane ?? 0) - 270) < 4)
  }

  @Test("空白で2つに割れて読まれた書名は、つないで1つにする。欄の見出しや離れた行とはつながない", arguments: [0, 270] as [CGFloat])
  func split(_ pane: CGFloat) {
    let w: CGFloat = 1173, mid = (w - pane) / 2
    let foot = [L("23ページ中の13ページ目", CGRect(x: 143, y: 770, width: 113, height: 10.3))]
    let a = L("みどりの舟", CGRect(x: mid - 90, y: 60, width: 60, height: 12)), b = L("川をくだる日", CGRect(x: mid - 2, y: 61, width: 92, height: 11.5))
    let note = L("注釈", CGRect(x: w - 148, y: 58, width: 27, height: 15.5)), far = L("別の行", CGRect(x: mid + 200, y: 60, width: 40, height: 12))
    let info = BookBands.parse(top: [b, note, a, far], bottom: foot, width: w)
    #expect(info.title == "みどりの舟 川をくだる日")
    #expect(abs((info.pane ?? -1) - pane) < 4)
  }

  @Test("% の枠だけ大きく読まれても、書名を小さすぎるとみなさない")
  func tallPercent() {
    let foot = [L("23ページ中の13ページ目", CGRect(x: 143, y: 770, width: 113, height: 10)), L("56%", CGRect(x: 1_007, y: 760, width: 23, height: 30))]
    #expect(BookBands.parse(top: [L("みどりの舟", CGRect(x: 538, y: 60, width: 96, height: 12))], bottom: foot, width: 1173).title == "みどりの舟")
  }

  @Test("検索の Cancel は、開く途中の低い位置でも分かる")
  func cancel() {
    #expect(BookBands.hasCancel([L("Cancel", CGRect(x: 1126, y: 108, width: 33, height: 10))], width: 1173))
    #expect(!BookBands.hasCancel([L("Cancel", CGRect(x: 500, y: 60, width: 33, height: 10))], width: 1173))
  }

  @Test("一覧の書名は1字読み違えることがある。似ていれば待ち、似ていなければ離脱へ数える")
  func overviewIdentity() {
    let list = { (t: String?) in BookBands.Info(title: t, isOverview: true) }
    var t = Judge(title: "セロのひきかた入門")
    #expect((0..<5).allSatisfy { _ in t.judge(list("セロのびきかた入門")) == .unsure })
    #expect([nil, "まったく別の話", nil].map { t.judge(list($0)) } == [.unsure, .unsure, .away])
  }

  @Test("書名の読み違いは同じ本、大きく違えば別の本")
  func similar() {
    #expect(BookBands.similar("みどりの舟", "みどりの舟"))
    #expect(BookBands.similar("ローマの朝", "ロ一マの朝"))
    #expect(BookBands.similar("Moby Dick", "moby  dick"))
    #expect(!BookBands.similar("みどりの舟", "あおい鳥"))
    #expect(!BookBands.similar("", "あおい鳥"))
  }

  @Test("計測中の本を確かめる: 読み違いは同じ本、1回読めないだけなら待つ、3回続けて本でなければ離れた")
  func identity() {
    var t = Judge(title: "ローマの朝")
    let book = { (title: String?) in BookBands.Info(isBook: true, title: title) }
    #expect(t.judge(book("ローマの朝")) == .same)
    #expect(t.judge(book("ロ一マの朝")) == .same)
    #expect(t.judge(book(nil)) == .unsure) // 書名の無いページ。前の書名のままとは決めつけない
    #expect(t.judge(BookBands.Info()) == .unsure)
    #expect(t.judge(BookBands.Info()) == .unsure)
    #expect(t.judge(book("ローマの朝")) == .same)
    #expect([BookBands.Info(), .init(), .init()].map { t.judge($0) } == [.unsure, .unsure, .away])
    // 撮れないのは、離れた証拠にしない
    #expect((0..<5).allSatisfy { _ in t.judge(nil) == .unsure })
    // 違う書名は1回目は待ち、続けて読めたら別の本
    #expect(t.judge(book("みどりの舟")) == .unsure)
    #expect(t.judge(book("ローマの朝")) == .same)
    #expect([book("みどりの舟"), book("みどりの舟")].map { t.judge($0) } == [.unsure, .different])
  }

  /// 1色の絵(帯の絵が同じか違うかだけを決める)
  static func shot(_ color: CGFloat, _ area: ShotArea, scale: CGFloat = 1) -> Shot {
    let window = CGSize(width: 400, height: 300), r = area.rect(in: window)
    let ctx = CGContext(data: nil, width: Int(r.width * scale), height: Int(r.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [color, 0, 0, 1])!)
    ctx.fill(CGRect(origin: .zero, size: r.size))
    return Shot(image: ctx.makeImage()!, window: window, rect: r, scale: scale)
  }

  @Test("読み損ねた結果は、めくっても引き継がない。確かめた柱と同じ絵の間は、読み直さずその書名のまま", arguments: [nil, "作りものの図書舘", "まったく別の話"])
  @MainActor func misreadNotCarried(_ wrong: String?) async throws {
    let gate = CaptureGate(source: FakeScreen())
    let pass = gate.open(windowID: 7)
    var title: String? = "作りものの図書館", page = 3, tops = 0
    let reader = BookBands.Reader(gate: gate) { _, rect in
      if rect.minY > 0 { return [L("23ページ中の\(page)ページ目", CGRect(x: 20, y: 265, width: 108, height: page == 5 ? 9 : 11))] }
      tops += 1
      return title.map { [L($0, CGRect(x: 150, y: 61, width: 100, height: 11))] } ?? []
    }
    let read = { (head: CGFloat, foot: CGFloat, book: String?) in
      try await reader.read(pass, top: Self.shot(head, .top(120)), bottom: Self.shot(foot, .bottom(50)), book: book)
    }
    let book = "作りものの図書館"
    #expect(try await read(0.1, 0.1, nil).title == book)
    // 同じ柱のままめくる: 読み取りが外れる日でも、字の高さの測りが揺れても、柱の絵が同じなら同じ本
    title = wrong
    page = 5
    let turned = try await read(0.1, 0.2, book)
    #expect(turned.title == book && turned.page == 5 && tops == 1)
    // 柱の絵が替わった(窓の幅を変えたなど)ところで読み損ねる
    #expect(try await read(0.5, 0.3, book).title == wrong)
    // 読み取りが正しく戻ったら、めくっても・同じ絵のままでも、読み損ねた結果を使い回さない
    title = book
    #expect(try await read(0.5, 0.4, book).title == book)
    #expect(tops == 3)
    title = wrong
    #expect(try await read(0.6, 0.4, book).title == wrong)
    title = book
    #expect(try await read(0.6, 0.4, book).title == book)
  }

  @Test("1倍の画面の絵は 2px/pt に広げてから文字認識にかける。Retina の絵はそのまま", arguments: [1, 1.5, 2, 3] as [CGFloat])
  @MainActor func enlarge(_ scale: CGFloat) async throws {
    let gate = CaptureGate(source: FakeScreen())
    let pass = gate.open(windowID: 7)
    var seen: [CGFloat] = []
    let reader = BookBands.Reader(gate: gate) { image, rect in
      seen += [CGFloat(image.width) / rect.width, CGFloat(image.height) / rect.height]
      return rect.minY > 0 ? [L("7%", CGRect(x: 20, y: 265, width: 20, height: 11))] : []
    }
    _ = try await reader.read(pass, top: Self.shot(0.1, .top(120), scale: scale), bottom: Self.shot(0.1, .bottom(50), scale: scale), book: nil)
    #expect(seen == Array(repeating: max(2, scale), count: 4))
    let shot = Self.shot(0.1, .top(120), scale: scale), big = shot.enlarged()
    #expect(big.rect == shot.rect && big.window == shot.window && big.scale == max(2, scale))
    #expect(scale < 2 || big.image === shot.image)
  }

  @Test("似ているだけの書名は、同じ本とも別の本とも決めない。空白と「一」「ー」の揺れだけは同じ本")
  func lookalike() {
    // 空白が落ちるのは、窓の幅・字の大きさが替わると実際によく起きる(作りものの帯を Vision で読んで確かめた)
    for (a, b) in [("作りものの図書室 上", "作りものの図書室上"), ("作りものの手帖 2", "作りものの手帖2"), ("一二三番地の猫", "ー二三番地の猫")] {
      var t = Judge(title: a)
      #expect(t.judge(.init(isBook: true, title: b)) == .same, "\(a) と \(b)")
      let doubt = t.takeDoubt()
      #expect(!doubt)
    }
    for (a, b) in [("作りものの英文法 基礎編", "作りものの英文法 応用編"), ("The Synthetic Saga Volume One", "The Synthetic Saga Volume Two"), ("作りものの本A", "作りものの本B"), ("作りものの朝", "作りもの朝")] {
      var t = Judge(title: a)
      for _ in 0..<5 { #expect(t.judge(.init(isBook: true, title: b)) == .unsure, "\(a) と \(b)") }
      #expect(t.judge(.init(isBook: true, title: a)) == .same)
      let doubts = [t.takeDoubt(), t.takeDoubt()]
      #expect(doubts == [true, false], "違う書名を見たことを1回だけ伝える")
    }
  }

  @Test("巻だけが違う書名は、読み違いの範囲でも別の本")
  func volumes() {
    for (a, b) in [("作りものの物語 上", "作りものの物語 下"), ("作りものの物語1", "作りものの物語 2"), ("作りものの物語 第一巻", "作りものの物語 第二巻"), ("作りものの物語 10", "作りものの物語 11")] {
      #expect(BookBands.similar(a, b))
      #expect(!BookIdentity.sameBook(a, b), "\(a) と \(b)")
      #expect(BookIdentity.sameBook(a, a))
    }
    #expect(BookIdentity.sameBook("第一巻の朝と夜", "第ー巻の朝と夜")) // 一 と ー の読み違い
  }
}
