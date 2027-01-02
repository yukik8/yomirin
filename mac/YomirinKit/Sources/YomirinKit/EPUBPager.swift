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
  /// いままでに見せた、横書きの字の1枚(id)。3枚見たあとの縦書きの1枚は、横書きの本の中の例外とみる
  private var flat: Set<Int> = []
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
  /// 組み直しのたびに増やす(Leaf.form)
  private var forms = 0
  /// いまの所の1枚(base から owed 枚めくった所)が、時間切れなどで作れなかった。白い紙を見せておき、次へを押すか、大きさが替わったら作り直す
  private struct Missed {
    var id: Int
    var form: Int
    var fit: Fit
    var note: String
    /// 本人が次へを押したので、作り直している。また駄目なら、開けない章とみる
    var retry = false
  }
  private var missed: Missed?
  /// 作り置き(fit の大きさのものだけ)
  private var near: [EPUBBook.Target: EPUBBook.Screen] = [:]

  init(_ book: EPUBBook, title: String, data: Data) {
    (self.book, self.data) = (book, data)
    self.title = book.title.map(BookTitle.clean).flatMap { $0.isEmpty ? nil : $0 } ?? BookTitle.clean(title)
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
  var here: Int? { missed?.id ?? (owed == 0 ? base?.id : nil) }

  func turn(_ step: Int) -> Bool {
    guard step != 0 else { return false }
    // 作れなかった1枚: 次へは、同じ所をもう1度作る(読んでいない字を飛ばさない)
    if missed != nil, step > 0 || base.map({ $0.box != fit?.box }) ?? false {
      missed?.retry = true
      return true
    }
    guard let b = base else { return false } // 1枚目がまだ出ていない
    let to = b.screen.index + owed + step
    // 組み直しを待つ間は、何枚目かが替わるので、端かどうかは決めない(動かすときに止まる)
    if fit?.box == b.box, (b.screen.place.chapter == 0 && to < 0) || (book.isLast(chapter: b.screen.place.chapter) && to >= b.screen.count) {
      // 2回続けて作れず、開けないとみた1枚でも、先が無いなら、次へでもう1度作る
      guard step > 0, owed == 0, b.screen.failed == .late, let fit else { return false }
      missed = Missed(id: b.id, form: b.form, fit: fit, note: Self.note(b.screen), retry: true)
      return true
    }
    missed = nil
    owed += step
    return true
  }

  // MARK: 1枚を作る

  func ready(_ fit: Fit) -> Leaf? {
    want(fit)
    if let m = missed, m.fit == fit, !m.retry { return Leaf(id: m.id, form: m.form, note: m.note, size: fit.box, isLast: false) }
    while let b = base, b.box == fit.box, b.scale == fit.scale {
      guard owed != 0 else {
        if missed?.retry == true, b.screen.failed == .late { return nil }
        missed = nil // 大きさを戻したので、元の1枚がそのままある
        return leaf(b)
      }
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
        if miss(s, fit) { continue }
        move(to: s, 0, fit)
        continue
      }
      if b.box != fit.box || b.scale != fit.scale {
        guard var s = await screen(.at(b.screen.place), fit) else { return nil }
        if miss(s, fit) { continue }
        if s.failed == .late { s.index = b.screen.index * s.count / b.screen.count } // どこに組まれたか分からないので、割合で
        if b.box != fit.box || missed != nil { forms += 1 }
        let again = Base(screen: s, id: b.id, form: b.box != fit.box || missed != nil ? forms : b.form, box: fit.box, scale: fit.scale)
        if owed == 0 { missed = nil }
        if b.box != fit.box { ids = [:] }
        ids[again.spot] = b.id
        base = again
        continue
      }
      let (t, rest) = step(from: b)
      guard let t else { owed = 0; continue } // 本の端
      guard let s = await screen(t, fit) else { return nil }
      if miss(s, fit) { continue }
      move(to: s, rest, fit)
    }
    return nil
  }

  /// 作れなかったなら、いた所を残したまま、白い紙を見せることにする。本人がもう1度頼んでも駄目だったら、開けない章として受け入れる
  private func miss(_ s: EPUBBook.Screen, _ fit: Fit) -> Bool {
    guard s.failed == .late, !(missed?.retry == true && missed?.fit == fit) else { return false }
    forms += 1
    if let m = missed {
      missed = Missed(id: m.id, form: forms, fit: fit, note: Self.note(s))
    } else if owed == 0, let b = base {
      missed = Missed(id: b.id, form: forms, fit: fit, note: Self.note(s))
    } else {
      missed = Missed(id: nextID, form: forms, fit: fit, note: Self.note(s))
      nextID += 1
    }
    return true
  }

  func prepare(_ fit: Fit) async {
    guard let b = base, owed == 0, b.box == fit.box, b.scale == fit.scale else { return }
    // 同じ章の中を先に(ほかの章を組むと、いまの章を組み直すことになる)
    let around = [book.target(after: b.screen), book.target(before: b.screen)].compactMap { $0 }
    for t in around.filter({ $0.chapter == b.screen.place.chapter }) + around.filter({ $0.chapter != b.screen.place.chapter }) where near[t] == nil {
      guard let s = await screen(t, fit) else { return }
      guard s.failed != .late else { return } // 時間切れの白い紙は取っておかず、そこへ来たらもう1度作る
      near[t] = s
      if Self.reads(s, down: true), flat.count < 3 { found = true } // 扉だけ横書きの縦書きの本で、向きを早く知る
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
    let old = base
    var s = s
    // 作れなかった1枚の字の場所は分からない。窓の大きさが替わったとき章の頭へ戻らないよう、となりの1枚の場所を使う
    if s.failed == .late, s.count > 1, let o = old?.screen, o.place.chapter == s.place.chapter { s.place = o.place }
    let spot = Spot(chapter: s.place.chapter, index: s.index)
    // 作れなかった1枚ができたなら、id はそのまま(めくりに2度数えない)で、組み方だけ替わる
    let waited = rest == 0 ? missed : nil
    if waited != nil { (missed, forms) = (nil, forms + 1) }
    let id = waited?.id ?? ids[spot] ?? nextID
    (ids[spot], nextID) = (id, max(nextID, id + 1))
    let b = Base(screen: s, id: id, form: waited != nil ? forms : old?.form ?? 0, box: fit.box, scale: fit.scale)
    (base, owed) = (b, rest)
    if Self.reads(s, down: false) {
      flat.insert(id)
      found = found ?? false
    } else if Self.reads(s, down: true), flat.count < 3 { found = true }
    // 隣だけを残す。いままでいた1枚も、隣なら残す
    let around = Set([book.target(after: s), book.target(before: s)].compactMap { $0 })
    near = near.filter { around.contains($0.key) }
    if let o = old?.screen, o.failed != .late {
      if let t = book.target(before: s), t == .page(chapter: o.place.chapter, index: o.index) || (t.isEnd && t.chapter == o.place.chapter && o.index == o.count - 1) { near[t] = o }
      if let t = book.target(after: s), t == .page(chapter: o.place.chapter, index: o.index) { near[t] = o }
    }
  }

  /// 縦書き(横書き)の字があるか
  private static func reads(_ s: EPUBBook.Screen, down: Bool) -> Bool { s.vertical == down && s.page?.lines.isEmpty == false }

  private static func note(_ s: EPUBBook.Screen) -> String { s.count > 1 ? "このページは開けませんでした" : "この章は開けませんでした" }

  private func leaf(_ b: Base) -> Leaf { Leaf(id: b.id, form: b.form, image: b.screen.image, note: b.screen.failed == nil ? nil : Self.note(b.screen), size: b.screen.size, isLast: b.screen.isLast) }
}
