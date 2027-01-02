// 本人が開いた PDF から、撮らずに字を取る(#75)。返す形は、撮って読んだページ(PageReader)と同じ ReadPage。
// 自分では何も開かず、字は呼んだ側に返すだけ(ファイルにも記録にもサーバにも出さない)。
// 字の多いページでは 0.5 秒ほどかかるので、画面の列の外(この actor の中)で動く。PDFDocument は外へ出さず、ほかと分け合わない。
//
// 横書きは PDFKit の行の順のまま。縦書きは、PDFKit が左の列から1字ずつ改行して返すので、字の枠の位置から並べ直す(PDFLayout)。
// 字の入っていないページ(スキャン)は、ページを絵にして PageReader で読む。絵はメモリの中だけ。

import CoreGraphics
import Foundation
import PDFKit

public actor PDFText {
  public enum Refused: Error, Equatable {
    /// PDF として読めない
    case unreadable
    /// 開くのに合言葉が要る
    case locked
    /// 字の写しが禁じられている(絵にして読むこともしない)
    case copyForbidden
  }

  public struct Page: Sendable {
    public enum Source: Sendable { case text, image }
    /// 何枚目か(1 から)と、全部の枚数
    public var number: Int
    public var total: Int
    /// 紙に刷られた番号(上下の端に1行だけある数字)
    public var printed: Int?
    public var source: Source
    /// 箱は、切り抜きと回転を済ませたページの中の pt(左上が原点)
    public var page: ReadPage
  }

  private let document: PDFDocument
  /// 隣のページと柱を比べるための、上下の端の字
  private var edges: [Int: [PDFLayout.Edge]] = [:]

  public init(data: Data) throws {
    document = try Self.open(data)
    count = document.pageCount
  }

  /// 開く。合言葉の要るものと、写しを禁じたものは断る。
  static func open(_ data: Data) throws -> PDFDocument {
    guard let d = PDFDocument(data: data) else { throw Refused.unreadable }
    if d.isLocked { throw Refused.locked }
    guard d.allowsCopying else { throw Refused.copyForbidden }
    return d
  }

  public nonisolated let count: Int

  /// 右へめくって戻る本(縦書き)か。右開きと書かれていればそれ。無ければ、本の真ん中に近いほうから 20 ページまで縦書きと横書きを数え、
  /// 3つ差がついたところで多いほうにする(前付けと奥付は、縦の本でも横書きが多い)。分からなければ nil。文字認識はしない。
  /// 1ページごとに、待っている頼み(いまのページの字)へ番を譲る。
  public func rightToLeft() async -> Bool? {
    if let c = document.documentRef?.catalog {
      var v: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?
      if CGPDFDictionaryGetDictionary(c, "ViewerPreferences", &v), let v, CGPDFDictionaryGetName(v, "Direction", &name), let name, String(cString: name) == "R2L" { return true }
    }
    var lead = 0
    for i in Self.samples(count) {
      guard !Task.isCancelled else { return nil }
      if let v = pdfPage(i).flatMap(Self.vertical) { lead += v ? 1 : -1 }
      if abs(lead) >= 3 { break }
      await Task.yield()
    }
    return lead == 0 ? nil : lead > 0
  }

  /// 向きを見るページ(20 枚まで)。本の全体から等しい間で選び、真ん中に近い順に並べる。
  static func samples(_ count: Int, most: Int = 20) -> [Int] {
    let n = min(count, most)
    return (0..<n).map { ($0 * 2 + 1) * count / (n * 2) }.sorted { abs($0 * 2 - count) < abs($1 * 2 - count) }
  }

  /// そのページが縦書きか。扉や題だけのページなど、分からなければ nil。
  private static func vertical(_ p: PDFPage) -> Bool? {
    let size = size(p), body = PDFLayout.body(glyphs(p), size: size, near: []).body
    if PDFLayout.isReadable(body) { return body.count >= 60 ? PDFLayout.page(body, rest: []).vertical : nil }
    guard isSane(size), let f = rough(p, size), let t = PageFrames.textRect(f, insets: BodyInsets(top: 0, bottom: 0)), t.sure else { return nil }
    return t.vertical
  }

  /// 字の向きを見るための、粗い絵
  private static func rough(_ p: PDFPage, _ size: CGSize) -> GrayFrame? {
    let scale = min(1, 600 / max(size.width, size.height))
    return image(p, size, scale: scale).flatMap { PageFrames.gray($0, scale: scale) }
  }

  /// i 枚目(0 から)を読む。範囲の外なら nil。
  public func page(_ i: Int) async throws -> Page? {
    try Task.checkCancellation() // 待っている間に、次のページへめくられた
    guard let p = pdfPage(i) else { return nil }
    let t0 = Date()
    let size = Self.size(p), all = Self.glyphs(p)
    let near = [i - 2, i - 1, i + 1, i + 2].map { edges(at: $0) }
    let (body, rest, printed) = PDFLayout.body(all, size: size, near: near)
    if PDFLayout.isReadable(body) {
      var page = PDFLayout.page(body, rest: rest)
      page.ms = Int(Date().timeIntervalSince(t0) * 1000)
      return Page(number: i + 1, total: count, printed: printed, source: .text, page: page)
    }
    try Task.checkCancellation()
    var read = try await readImage(p)
    let seen = PDFLayout.dropNumbers(&read, size: size)
    return Page(number: i + 1, total: count, printed: printed ?? seen, source: .image, page: read)
  }

  private func pdfPage(_ i: Int) -> PDFPage? { (0..<count).contains(i) ? document.page(at: i) : nil }

  private func edges(at i: Int) -> [PDFLayout.Edge] {
    if let e = edges[i] { return e }
    guard let p = pdfPage(i) else { return [] }
    let e = PDFLayout.edges(Self.glyphs(p), size: Self.size(p))
    edges[i] = e
    return e
  }

  /// 切り抜きと回転を済ませた大きさ
  static func size(_ p: PDFPage) -> CGSize { p.bounds(for: .cropBox).applying(p.transform(for: .cropBox)).size }

  /// 読む大きさか。壊れた・わざと作られた、途方もない大きさのページ(数の計算があふれる)は、空のページとする。
  /// PDF のふつうの上限は 14,400pt。大きな図面は、それを超えることがある
  static func isSane(_ s: CGSize) -> Bool { s.width >= 1 && s.height >= 1 && max(s.width, s.height) <= 1_000_000 }

  /// 字と、その枠。PDFKit が補った改行は、行の番号を進めるだけ。
  /// characterBounds(at:) は補った改行を数えず、番号が字とずれるので使わない。
  static func glyphs(_ p: PDFPage) -> [PDFLayout.Glyph] {
    let size = size(p)
    guard isSane(size), let s = p.string as NSString? else { return [] }
    let t = p.transform(for: .cropBox), page = CGRect(origin: .zero, size: size)
    var out: [PDFLayout.Glyph] = []
    var line = 0
    var i = 0
    while i < s.length {
      let r = s.rangeOfComposedCharacterSequence(at: i) // サロゲートの組・結合文字を割らない
      i = r.upperBound
      let c = s.substring(with: r)
      if c.allSatisfy(\.isNewline) {
        line += 1
      } else if c.allSatisfy(\.isWhitespace) {
        if let last = out.indices.last, out[last].line == line { out[last].space = c == "\u{3000}" ? .wide : .narrow }
      } else if let b = p.selection(for: r)?.bounds(for: p).applying(t), b.width > 0, b.height > 0 {
        let box = CGRect(x: b.minX, y: size.height - b.maxY, width: b.width, height: b.height)
        if page.contains(CGPoint(x: box.midX, y: box.midY)) { out.append(.init(text: c, box: box, line: line)) } // 切り抜きの外の字は見えていない
      }
    }
    return PDFLayout.dropDoubles(out)
  }

  /// ページの絵の、画素の数と長い辺の上限。1600 万画素で、絵1枚が 64MB
  static let pixelLimit: CGFloat = 16_000_000
  static let sideLimit: CGFloat = 16_000

  /// ページを絵にするときの倍率(px/pt)。文字認識に要る細かさにし、大きいページは上限に収まるまで下げる。
  static func imageScale(_ size: CGSize) -> CGFloat {
    let long = max(size.width, size.height)
    return min(4, max(Shot.readable, 2400 / long), sideLimit / long, (pixelLimit / (size.width * size.height)).squareRoot())
  }

  /// ページを絵にして、いまの読み取りで読む。
  private func readImage(_ p: PDFPage) async throws -> ReadPage {
    let size = Self.size(p), long = max(size.width, size.height)
    guard Self.isSane(size) else { return ReadPage(vertical: false, lines: []) }
    let scale = Self.imageScale(size)
    // 上限で粗くなった絵を、そのまま渡すと読む前に広げ直される(Shot.enlarged)。k 倍に縮めた紙のページとして読み、箱だけを戻す
    let k = min(1, scale / Shot.readable), paper = CGSize(width: size.width * k, height: size.height * k)
    // 本文の枠と書き方は、撮ったコマと同じくらいの粗さで見る(列の間の数え方がそれに合わせてある)
    let rough = min(1, 600 / long)
    guard let small = Self.image(p, size, scale: rough), let f = PageFrames.gray(small, scale: rough / k),
          let text = PageFrames.textRect(f, insets: BodyInsets(top: 0, bottom: 0)) else { return ReadPage(vertical: false, lines: []) }
    guard let big = Self.image(p, size, scale: scale) else { return ReadPage(vertical: text.vertical, lines: []) }
    var page = try await PageReader.read(Shot(image: big, window: paper, rect: CGRect(origin: .zero, size: paper), scale: scale / k), text: text)
    if k < 1 {
      for i in page.lines.indices {
        let b = page.lines[i].box
        page.lines[i].box = CGRect(x: b.minX / k, y: b.minY / k, width: b.width / k, height: b.height / k)
      }
    }
    return page
  }

  /// notes: 注釈(線・書き込み)も描くか
  static func image(_ p: PDFPage, _ size: CGSize, scale: CGFloat, notes: Bool = false) -> CGImage? {
    let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
    guard let c = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.interpolationQuality = .high
    c.scaleBy(x: scale, y: scale)
    p.displaysAnnotations = notes // 字を読むときは、本人やほかの人が書き足した注釈の字を入れない
    p.draw(with: .cropBox, to: c)
    return c.makeImage()
  }
}

/// 字の枠の並びから、読む順と段落を決める(PDFKit に触らない)。
enum PDFLayout {
  enum Space { case none, narrow, wide }

  struct Glyph: Equatable {
    var text: String
    /// 字の枠(pt・左上が原点)。形の外枠ではなく、字の送りの分
    var box: CGRect
    /// PDFKit の行の番号
    var line: Int
    /// うしろの空白
    var space = Space.none
  }

  /// 上下の端に離れてある1行の字(ページの番号か柱かもしれない)
  struct Edge: Equatable {
    var text: String
    var y: CGFloat
  }

  /// ページの上下の、番号や柱のありうる範囲(ページの高さに対する割合)
  static let margin: CGFloat = 0.12
  /// 読めない字がこれより多ければ、字の対応表が壊れている
  static let brokenShare = 0.2
  /// ふりがなとみなす字の大きさ(本文の字に対する割合)
  static let rubySize: CGFloat = 0.7

  static func median(_ xs: [CGFloat]) -> CGFloat { CGFloat(PageReader.median(xs.map(Double.init))) }

  /// 字が入っていて、読めるか。
  static func isReadable(_ gs: [Glyph]) -> Bool {
    guard !gs.isEmpty else { return false }
    let broken = gs.count { g in
      g.text.unicodeScalars.contains { $0 == "\u{FFFD}" || [.privateUse, .control, .unassigned, .surrogate].contains($0.properties.generalCategory) }
    }
    return Double(broken) <= Double(gs.count) * brokenShare
  }

  /// 太字に見せるために、少しずらして重ねて描いた字を、1つにする。
  /// PDFKit は、重ねた2回目の書き出しの字だけ、枠をおかしく返す(幅がほぼ 0・前の字から引き延ばした幅)。
  /// そこで、枠の重なりで見つけた並びを、同じ間隔で字が同じところまで、頭へさかのぼる。
  static func dropDoubles(_ gs: [Glyph]) -> [Glyph] {
    struct Cell: Hashable { var text: String, x: Int, y: Int } // ページ全部と比べないよう、4pt のます目に分けて持つ
    var cells: [Cell: [Int]] = [:]
    var twin = [Int?](repeating: nil, count: gs.count)
    for (n, g) in gs.enumerated() {
      let b = g.box, x = Int(b.midX / 4), y = Int(b.midY / 4)
      // 続けて並ぶ同じ字(「ああ」「ll」)は、ほぼ1字分離れている。縦書きで横に寝た英字は、細い字でも枠が全角の大きさで返るので、縦は狭く見る
      let dx = min(4, b.width * 0.35), dy = min(4, b.height * 0.15)
      find: for i in x - 1...x + 1 {
        for j in y - 1...y + 1 {
          twin[n] = cells[Cell(text: g.text, x: i, y: j)]?.first { abs(gs[$0].box.midX - b.midX) < dx && abs(gs[$0].box.midY - b.midY) < dy }
          if twin[n] != nil { break find }
        }
      }
      if twin[n] == nil { cells[Cell(text: g.text, x: x, y: y), default: []].append(n) }
    }
    var drop = Set<Int>()
    var i = 0
    while i < gs.count {
      guard let t = twin[i] else {
        i += 1
        continue
      }
      let apart = i - t
      var start = i, end = i + 1
      while end < gs.count, twin[end] == end - apart { end += 1 }
      // 1回目の並びより長くはさかのぼらない
      while start > apart, end - start < apart, gs[start - 1].line == gs[i].line, gs[start - 1].text == gs[start - 1 - apart].text { start -= 1 }
      drop.formUnion(start..<end)
      i = end
    }
    return gs.indices.filter { !drop.contains($0) }.map { gs[$0] }
  }

  // MARK: 端の番号と柱

  /// 上下の端の、本文から1字分より離れた1行を、広い空きで分けたもの。
  private static func edgeRuns(_ gs: [Glyph], size: CGSize) -> [[Int]] {
    guard gs.count > 0 else { return [] }
    let em = median(gs.map { min($0.box.width, $0.box.height) })
    let order = gs.indices.sorted { gs[$0].box.minY < gs[$1].box.minY }
    var rows: [(ids: [Int], top: CGFloat, bottom: CGFloat)] = []
    for i in order {
      let b = gs[i].box
      if let last = rows.last, b.minY < last.bottom + em * 0.2 {
        rows[rows.count - 1] = (last.ids + [i], last.top, max(last.bottom, b.maxY))
      } else {
        rows.append(([i], b.minY, b.maxY))
      }
    }
    var found: [[Int]] = []
    let take = { (r: Int, next: Int?) in
      let row = rows[r]
      let tall = row.ids.map { gs[$0].box.height }.max() ?? 0
      guard row.bottom - row.top <= tall * 1.6 else { return }
      if let next { // となりの行からはっきり離れている
        let gap = next > r ? rows[next].top - row.bottom : row.top - rows[next].bottom
        guard gap >= em else { return }
      }
      var run: [Int] = []
      for i in row.ids.sorted(by: { gs[$0].box.minX < gs[$1].box.minX }) {
        if let l = run.last, gs[i].box.minX - gs[l].box.maxX > em * 2 {
          found.append(run)
          run = []
        }
        run.append(i)
      }
      if !run.isEmpty { found.append(run) }
    }
    if let first = rows.first, first.bottom <= size.height * margin { take(0, rows.count > 1 ? 1 : nil) }
    if let last = rows.last, last.top >= size.height * (1 - margin) { take(rows.count - 1, rows.count > 1 ? rows.count - 2 : nil) }
    return found
  }

  static func edges(_ gs: [Glyph], size: CGSize) -> [Edge] {
    edgeRuns(gs, size: size).map { run in Edge(text: run.map { gs[$0].text }.joined(), y: gs[run[0]].box.minY) }
  }

  /// 絵から読んだページの、上下の端の番号だけの行を外し、その番号を返す。
  static func dropNumbers(_ page: inout ReadPage, size: CGSize) -> Int? {
    var found: Int?
    page.lines.removeAll { l in
      guard l.box.maxY <= size.height * margin || l.box.minY >= size.height * (1 - margin), let n = number(l.text) else { return false }
      found = n
      return true
    }
    return found
  }

  /// 「12」「- 12 -」「12 / 300」
  static func number(_ s: String) -> Int? {
    let t = s.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
    guard let m = t.wholeMatch(of: /[-–—―・.]*([0-9]{1,4})(?:\/[0-9]{1,4})?[-–—―・.]*/) else { return nil }
    return Int(m.1)
  }

  /// 本文の字と、刷られた番号。near は前後のページの端の字。
  /// rest は、外さずに残した端の行(縦書きのページでは、横に組まれたこの行を列に混ぜないために要る)。
  static func body(_ gs: [Glyph], size: CGSize, near: [[Edge]]) -> (body: [Glyph], rest: [[Glyph]], printed: Int?) {
    var drop = Set<Int>()
    var rest: [[Glyph]] = []
    var printed: Int?
    for run in edgeRuns(gs, size: size) {
      let text = run.map { gs[$0].text }.joined(), y = gs[run[0]].box.minY
      if let n = number(text) {
        printed = n
        drop.formUnion(run)
      } else if near.contains(where: { $0.contains { $0.text == text && abs($0.y - y) <= 4 } }) {
        drop.formUnion(run)
      } else {
        rest.append(run.map { gs[$0] })
      }
    }
    return (gs.indices.filter { !drop.contains($0) }.map { gs[$0] }, rest, printed)
  }

  // MARK: 並び順

  static func page(_ gs: [Glyph], rest: [[Glyph]] = []) -> ReadPage {
    let vertical = isVertical(gs)
    let aside = vertical ? rest.filter { $0.count > 1 && !isVertical($0) } : []
    let (body, ruby) = dropRuby(aside.isEmpty ? gs : gs.filter { g in !aside.contains { $0.contains(g) } }, vertical: vertical)
    var page = ReadPage(vertical: vertical, lines: vertical ? columns(body) : rows(body))
    page.columns = vertical ? page.lines.count : 0
    let middle = page.lines.isEmpty ? 0 : median(page.lines.map(\.box.midY))
    for run in aside { // 上の端の行は先頭、下の端の行は末尾に、1行のまま
      let line = ReadLine(text: join(run), box: run.dropFirst().reduce(run[0].box) { $0.union($1.box) })
      page.lines.insert(line, at: line.box.midY < middle ? 0 : page.lines.count)
    }
    page.ruby = ruby
    return page
  }

  /// 隣り合う2字が、下に並ぶか、右に並ぶかの多いほう。
  static func isVertical(_ gs: [Glyph]) -> Bool {
    var down = 0, right = 0
    for (a, b) in zip(gs, gs.dropFirst()) {
      let w = max(a.box.width, b.box.width), h = max(a.box.height, b.box.height)
      let dx = b.box.midX - a.box.midX, dy = b.box.midY - a.box.midY
      if abs(dx) < w * 0.3, dy > h * 0.2, dy < h * 2 { down += 1 }
      if abs(dy) < h * 0.3, dx > w * 0.2, dx < w * 2 { right += 1 }
    }
    return down > right
  }

  /// ふりがなを外す: 本文の字よりはっきり小さく、本文の字のすぐ脇(縦書きは右・横書きは上)にある字。
  /// 列の中に組まれた小さい数字(縦中横)や、離れて並ぶ注は外さない。
  static func dropRuby(_ gs: [Glyph], vertical: Bool) -> (body: [Glyph], ruby: Int) {
    let side = { (g: Glyph) in min(g.box.width, g.box.height) }
    // 本文の字の大きさ。数ではなく、占める広さで決める(総ルビでは、ふりがなのほうが字の数が多い)
    let em = byArea(gs.filter { isWide($0.text) }.map(side))
    guard em > 0 else { return (gs, 0) }
    let big = gs.filter { side($0) >= em * rubySize }.sorted { $0.box.minY < $1.box.minY }
    var body: [Glyph] = []
    for g in gs {
      guard side(g) < em * rubySize, isWide(g.text) else {
        body.append(g)
        continue
      }
      let beside = big.contains { b in
        let d = vertical ? g.box.midX - b.box.midX : b.box.midY - g.box.midY // ふりがなは、縦書きでは右・横書きでは上
        // 長いふりがなは、親の字の前後に1字分までかかる
        let along = vertical ? g.box.midY > b.box.minY - em && g.box.midY < b.box.maxY + em : g.box.midX > b.box.minX - em && g.box.midX < b.box.maxX + em
        return along && d > em * 0.55 && d <= em * 0.95
      }
      if !beside { body.append(g) }
    }
    return (body, gs.count - body.count)
  }

  /// 大きさの、広さで重みを付けた中央値
  private static func byArea(_ sides: [CGFloat]) -> CGFloat {
    let sorted = sides.sorted(), half = sorted.reduce(0) { $0 + $1 * $1 } / 2
    var sum: CGFloat = 0
    return sorted.first { sum += $0 * $0; return sum >= half } ?? 0
  }

  /// 仮名・漢字などの、幅の広い字か
  static func isWide(_ s: String) -> Bool { s.unicodeScalars.first.map { $0.value >= 0x2E80 } ?? false }

  /// 縦書き: 段に分け、列にまとめ、右から左へ。
  static func columns(_ gs: [Glyph]) -> [ReadLine] {
    guard !gs.isEmpty else { return [] }
    let em = median(gs.map(\.box.width))
    return tiers(gs, em: em).flatMap { tier in
      cluster(tier, em: em).map { col in
        ReadLine(text: join(downward(col, em: em)), box: col.dropFirst().reduce(col[0].box) { $0.union($1.box) })
      }
    }
  }

  /// 列にまとめる(右から)。
  private static func cluster(_ gs: [Glyph], em: CGFloat) -> [[Glyph]] {
    var out: [(center: CGFloat, width: CGFloat, glyphs: [Glyph])] = []
    for g in gs.sorted(by: { $0.box.width > $1.box.width }) { // 大きい字から。縦中横の細い字を、列の真ん中にしない
      if let i = out.indices.min(by: { abs(out[$0].center - g.box.midX) < abs(out[$1].center - g.box.midX) }),
         abs(out[i].center - g.box.midX) < max(out[i].width, em) * 0.55 {
        out[i].glyphs.append(g)
      } else {
        out.append((g.box.midX, g.box.width, [g]))
      }
    }
    return out.sorted { $0.center > $1.center }.map(\.glyphs)
  }

  /// 列の中を上から下へ。同じ高さに並ぶ字(縦中横)は左から右へ。
  private static func downward(_ col: [Glyph], em: CGFloat) -> [Glyph] {
    var rows: [[Glyph]] = []
    for g in col.sorted(by: { $0.box.minY < $1.box.minY }) {
      if let f = rows.last?.last, abs(f.box.minY - g.box.minY) < em * 0.15, abs(f.box.midX - g.box.midX) > em * 0.15 {
        rows[rows.count - 1].append(g)
      } else {
        rows.append([g])
      }
    }
    return rows.flatMap { $0.sorted { $0.box.minX < $1.box.minX } }
  }

  /// 上下の段に分ける: ページを横切る 1.2 字より広い空きの、上にも下にも3列以上あるとき。
  private static func tiers(_ gs: [Glyph], em: CGFloat) -> [[Glyph]] {
    let sorted = gs.sorted { $0.box.minY < $1.box.minY }
    var out: [[Glyph]] = []
    var cur: [Glyph] = []
    var bottom = -CGFloat.infinity
    for (i, g) in sorted.enumerated() {
      if g.box.minY - bottom > em * 1.2, cluster(cur, em: em).count >= 3, cluster(Array(sorted[i...]), em: em).count >= 3 {
        out.append(cur)
        cur = []
      }
      cur.append(g)
      bottom = max(bottom, g.box.maxY)
    }
    return out + [cur]
  }

  /// 横書き: PDFKit の行のまま、段落の番号を付ける。
  static func rows(_ gs: [Glyph]) -> [ReadLine] {
    var lines: [[Glyph]] = []
    for g in gs {
      // ふりがなで切れた行は、同じ高さに続いていればつなぐ
      if let l = lines.last?.last, l.line == g.line || (abs(l.box.midY - g.box.midY) < l.box.height * 0.3 && g.box.minX >= l.box.maxX - 1 && g.box.minX - l.box.maxX < l.box.height) {
        lines[lines.count - 1].append(g)
      } else {
        lines.append([g])
      }
    }
    let boxes = lines.map { l in l.dropFirst().reduce(l[0].box) { $0.union($1.box) } }
    guard !lines.isEmpty else { return [] }
    let em = median(boxes.map(\.height))
    // 段(上へ戻ったら次の段)ごとの左右の端。大きい字の行(見出し)では決めない
    var block = [Int](repeating: 0, count: lines.count)
    for i in lines.indices.dropFirst() { block[i] = block[i - 1] + (boxes[i].midY < boxes[i - 1].minY ? 1 : 0) }
    var ends: [Int: (left: CGFloat, right: CGFloat)] = [:]
    for i in lines.indices where boxes[i].height < em * 1.3 {
      let e = ends[block[i]] ?? (.infinity, -.infinity)
      ends[block[i]] = (min(e.left, boxes[i].minX), max(e.right, boxes[i].maxX))
    }
    let pitch = median(lines.indices.dropFirst().filter { block[$0] == block[$0 - 1] }.map { boxes[$0].minY - boxes[$0 - 1].minY })
    let indented = { (i: Int) in boxes[i].minX - (ends[block[i]]?.left ?? boxes[i].minX) >= em * 0.6 }
    var out: [ReadLine] = []
    var p = 0
    for i in lines.indices {
      if i > 0 {
        let a = boxes[i - 1], b = boxes[i]
        let room = (ends[block[i - 1]]?.right ?? a.maxX) - a.maxX
        let ended = lines[i - 1].last.map { "。．.!?！？」』）)”\"…".contains($0.text) } ?? false
        // 前の行に次の行の頭が入ったのに入れていない = そこで段落が終わった
        let fits = isWide(lines[i][0].text) ? room >= em * (ended ? 2 : 4) : ended && room >= firstWord(lines[i]) + em * 0.5
        let sized = max(a.height, b.height) >= min(a.height, b.height) * 1.3
        let apart = block[i] == block[i - 1] && pitch > 0 && b.minY - a.minY > pitch * 1.5
        if sized || apart || fits || (indented(i) && !indented(i - 1)) { p += 1 }
      }
      out.append(ReadLine(text: join(lines[i]), box: boxes[i], paragraph: p))
    }
    return out
  }

  private static func firstWord(_ l: [Glyph]) -> CGFloat {
    var w: CGFloat = 0
    for g in l {
      w = g.box.maxX - l[0].box.minX
      if g.space != .none { break }
    }
    return w
  }

  private static func join(_ gs: [Glyph]) -> String {
    var s = ""
    for (i, g) in gs.enumerated() {
      s += g.text
      guard g.space != .none, i < gs.count - 1 else { continue }
      // 全角の字の間の半角の空白は、詰めて組んだ約物(。「 など)の間に PDFKit が補ったもの
      if g.space == .narrow, isWide(g.text), isWide(gs[i + 1].text) { continue }
      s += " "
    }
    return s
  }
}
