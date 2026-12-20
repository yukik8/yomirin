import CoreGraphics
import Testing
@testable import YomirinKit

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

  @Test("書名の読み違いは同じ本、大きく違えば別の本")
  func similar() {
    #expect(BookBands.similar("みどりの舟", "みどりの舟"))
    #expect(BookBands.similar("ローマの朝", "ロ一マの朝"))
    #expect(BookBands.similar("Moby Dick", "moby  dick"))
    #expect(!BookBands.similar("みどりの舟", "あおい鳥"))
    #expect(!BookBands.similar("", "あおい鳥"))
  }

  @Test("書名はならす: 読み違いは前のまま、帯が一時読めなくても3回までは本のまま、別の本なら替える")
  func tracker() {
    var t = BookBands.Tracker()
    let book = { (title: String?) in BookBands.Info(isBook: true, title: title) }
    #expect(t.wantsTitle(windowID: 7))
    t.update(windowID: 7, info: book("ローマの朝"))
    #expect(t.title == "ローマの朝")
    #expect(!t.wantsTitle(windowID: 7))
    t.update(windowID: 7, info: book("ロ一マの朝"))
    #expect(t.title == "ローマの朝")
    // 下の帯が隠れた(2回)→ まだ本。次は書名も読み直す
    t.update(windowID: 7, info: BookBands.Info())
    t.update(windowID: 7, info: nil)
    #expect(t.title == "ローマの朝")
    #expect(t.wantsTitle(windowID: 7))
    // 書名が読めない本の形 → 前の書名のまま
    t.update(windowID: 7, info: book(nil))
    #expect(t.title == "ローマの朝")
    // ライブラリへ戻った(3回続けて本でない)→ 本を離れた
    for _ in 0..<3 { t.update(windowID: 7, info: BookBands.Info()) }
    #expect(t.title == nil)
    // 別の本を開いた
    t.update(windowID: 7, info: book("みどりの舟"))
    #expect(t.title == "みどりの舟")
    // 別の窓は初めから
    t.update(windowID: 8, info: book(nil))
    #expect(t.title == nil)
  }
}
