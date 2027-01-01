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

  @Test("計測中の本を確かめる: 読み違いは同じ本、1回読めないだけなら待つ、3回続けて本でなければ離れた")
  func identity() {
    var t = BookIdentity(title: "ローマの朝")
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

  @Test("似ているだけの書名は、同じ本とも別の本とも決めない。空白と「一」「ー」の揺れだけは同じ本")
  func lookalike() {
    // 空白が落ちるのは、窓の幅・字の大きさが替わると実際によく起きる(作りものの帯を Vision で読んで確かめた)
    for (a, b) in [("作りものの図書室 上", "作りものの図書室上"), ("作りものの手帖 2", "作りものの手帖2"), ("一二三番地の猫", "ー二三番地の猫")] {
      var t = BookIdentity(title: a)
      #expect(t.judge(.init(isBook: true, title: b)) == .same, "\(a) と \(b)")
      let doubt = t.takeDoubt()
      #expect(!doubt)
    }
    for (a, b) in [("作りものの英文法 基礎編", "作りものの英文法 応用編"), ("The Synthetic Saga Volume One", "The Synthetic Saga Volume Two"), ("作りものの本A", "作りものの本B"), ("作りものの朝", "作りもの朝")] {
      var t = BookIdentity(title: a)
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
