// EPUB を、よみりんの窓で1枚ずつめくる(#75)。EPUBBook(章を画面に分けて絵にする)に、いまいる所と作り置きを足したもの。
//
// 章が何枚になるかは、開いて組むまで分からない。めくった先がまだ決まらないうちに続けてめくられたら、めくった数(owed)を覚えておき、
// 分かったところで動かす。窓の大きさが替わったら、いた所の字が見える1枚に組み直す(めくりではないので、id は替えない)。

import CoreGraphics
import Foundation

@MainActor
final class EPUBPager: WindowBook {
  let title: String
  private(set) var key: String?
  var chosen: Bool?
  var rightToLeft: Bool? { chosen ?? book.rightToLeft ?? found }
  /// 向きの決まりが書かれていない本で、縦書きの字の画面があれば true、横書きの字しかまだ出ていなければ false
  private var found: Bool?
  private let book: EPUBBook
  private let data: Data

  private struct Spot: Hashable {
    var chapter: Int
    var index: Int
  }
  private struct Base {
    var screen: EPUBBook.Screen
    var id: Int
    var form: Int
    var box: CGSize
    var scale: CGFloat
    var spot: Spot { Spot(chapter: screen.place.chapter, index: screen.index) }
  }
  /// 最後に分かった1枚
  private var base: Base?
  /// base から、あと何枚めくるか
  private var owed = 0
  /// いま窓が求めている大きさ
  private var fit: Fit?
  /// この組み方での、画面ごとの id
  private var ids: [Spot: Int] = [:]
  private var nextID = 0
  /// 作り置き(fit の大きさのものだけ)
  private var near: [EPUBBook.Target: EPUBBook.Screen] = [:]

  init(_ book: EPUBBook, title: String, data: Data) {
    (self.book, self.data) = (book, data)
    self.title = book.title.flatMap { $0.isEmpty ? nil : $0 } ?? title
  }

  /// 開く(画面の列の外で読む)。断るときは EPUBFile.Refused か EPUBPage.Refused。
  static func open(_ url: URL) async throws -> EPUBPager {
    let (data, file) = try await load(url)
    let book = EPUBBook(file)
    try await book.warm()
    return EPUBPager(book, title: url.deletingPathExtension().lastPathComponent, data: data)
  }

  @concurrent private static func load(_ url: URL) async throws -> (Data, EPUBFile) {
    let data = try EPUBFile.read(url)
    return (data, try EPUBFile(data: data))
  }

  func findKey() async { key = await BookKey.make(data) }
  func findDirection() async {}

  // MARK: いまの所

  var position: BookPosition? {
    base.map { b in .percent(b.screen.isLast ? 100 : min(99, Int(b.screen.progress * 100))) }
  }
  var isFirst: Bool { base.map { $0.spot == Spot(chapter: 0, index: 0) && owed <= 0 } ?? true }
  var here: Int? { owed == 0 ? base?.id : nil }

  func turn(_ step: Int) -> Bool {
    guard step != 0, let b = base else { return false } // 1枚目がまだ出ていない
    let to = b.screen.index + owed + step
    // 組み直しを待つ間は、何枚目かが替わるので、端かどうかは決めない(動かすときに止まる)
    if fit?.box == b.box, (b.screen.place.chapter == 0 && to < 0) || (book.isLast(chapter: b.screen.place.chapter) && to >= b.screen.count) { return false }
    owed += step
    return true
  }

  // MARK: 1枚を作る

  func ready(_ fit: Fit) -> Leaf? {
    want(fit)
    while let b = base, b.box == fit.box, b.scale == fit.scale {
      guard owed != 0 else { return leaf(b) }
      let (t, rest) = step(from: b)
      guard let t, let s = near[t] else { return nil }
      move(to: s, rest, fit)
    }
    return nil
  }

  func make(_ fit: Fit) async -> Leaf? {
    want(fit)
    while !Task.isCancelled {
      if let l = ready(fit) { return l }
      guard let b = base else {
        guard let s = await screen(.at(EPUBBook.Place(chapter: 0, offset: 0)), fit) else { return nil }
        move(to: s, 0, fit)
        continue
      }
      if b.box != fit.box || b.scale != fit.scale {
        guard let s = await screen(.at(b.screen.place), fit) else { return nil }
        let again = Base(screen: s, id: b.id, form: b.box == fit.box ? b.form : b.form + 1, box: fit.box, scale: fit.scale)
        if b.box != fit.box { ids = [:] }
        ids[again.spot] = b.id
        base = again
        continue
      }
      let (t, rest) = step(from: b)
      guard let t else { owed = 0; continue } // 本の端
      guard let s = await screen(t, fit) else { return nil }
      move(to: s, rest, fit)
    }
    return nil
  }

  func prepare(_ fit: Fit) async {
    guard let b = base, owed == 0, b.box == fit.box, b.scale == fit.scale else { return }
    // 同じ章の中を先に(ほかの章を組むと、いまの章を組み直すことになる)
    let around = [book.target(after: b.screen), book.target(before: b.screen)].compactMap { $0 }
    for t in around.filter({ $0.chapter == b.screen.place.chapter }) + around.filter({ $0.chapter != b.screen.place.chapter }) where near[t] == nil {
      guard let s = await screen(t, fit) else { return }
      near[t] = s
      if Self.reads(s, down: true) { found = true } // 扉だけ横書きの縦書きの本で、向きを早く知る
    }
  }

  func read(_ leaf: Leaf) async throws -> ReadPage? { base?.id == leaf.id && base?.form == leaf.form ? base?.screen.page : nil }

  /// 取り消されたか、求める大きさが替わったら nil
  private func screen(_ t: EPUBBook.Target, _ fit: Fit) async -> EPUBBook.Screen? {
    let s = try? await book.screen(t, in: fit.box, scale: fit.scale)
    return Task.isCancelled || self.fit != fit ? nil : s
  }

  private func want(_ fit: Fit) {
    guard self.fit != fit else { return }
    self.fit = fit
    near = [:]
  }

  /// 次に開く1枚と、そこから先にめくる数。章の中なら一度に進み、章を越えるなら隣の章の端まで。動けなければ nil
  private func step(from b: Base) -> (EPUBBook.Target?, Int) {
    let c = b.screen.place.chapter, to = b.screen.index + owed
    if (0..<b.screen.count).contains(to) { return (.page(chapter: c, index: to), 0) }
    if to < 0 { return c > 0 ? (.page(chapter: c - 1, index: nil), to + 1) : b.screen.index == 0 ? (nil, 0) : (.page(chapter: 0, index: 0), 0) }
    if book.isLast(chapter: c) { return b.screen.index == b.screen.count - 1 ? (nil, 0) : (.page(chapter: c, index: nil), 0) }
    return (.page(chapter: c + 1, index: 0), to - b.screen.count)
  }

  private func move(to s: EPUBBook.Screen, _ rest: Int, _ fit: Fit) {
    let old = base, spot = Spot(chapter: s.place.chapter, index: s.index)
    let id = ids[spot] ?? nextID
    if ids[spot] == nil { (ids[spot], nextID) = (id, nextID + 1) }
    let b = Base(screen: s, id: id, form: old?.form ?? 0, box: fit.box, scale: fit.scale)
    (base, owed) = (b, rest)
    if Self.reads(s, down: true) { found = true } else if found == nil, Self.reads(s, down: false) { found = false }
    // 隣だけを残す。いままでいた1枚も、隣なら残す
    let around = Set([book.target(after: s), book.target(before: s)].compactMap { $0 })
    near = near.filter { around.contains($0.key) }
    if let o = old?.screen {
      if let t = book.target(before: s), t == .page(chapter: o.place.chapter, index: o.index) || (t.isEnd && t.chapter == o.place.chapter && o.index == o.count - 1) { near[t] = o }
      if let t = book.target(after: s), t == .page(chapter: o.place.chapter, index: o.index) { near[t] = o }
    }
  }

  /// 縦書き(横書き)の字があるか
  private static func reads(_ s: EPUBBook.Screen, down: Bool) -> Bool { s.vertical == down && s.page?.lines.isEmpty == false }

  private func leaf(_ b: Base) -> Leaf { Leaf(id: b.id, form: b.form, image: b.screen.image, note: b.screen.image == nil ? "この章は開けませんでした" : nil, size: b.screen.size, isLast: b.screen.isLast) }
}
