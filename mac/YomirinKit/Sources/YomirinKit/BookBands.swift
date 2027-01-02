// 窓の題に書名を出さない本のアプリ(Kindle。窓の題はいつも「Kindle」)で、本を開いているか・書名は何かを、
// 窓の上と下の細い帯だけを撮って、端末の中の文字認識(Vision)で読む(#74)。
// 撮るのは、本人が「読む」を押してから計測が終わるまでだけ(CaptureGate)。撮った絵と読んだ文字は、その場で捨てる
// (残すのは本の窓かどうかと書名だけ。帯にかかった本文の切れ端は使わない)。
//
// 本の窓の形(2026-12-20 に Kindle for Mac で見たもの。1111×875pt の窓):
//   - 上: 窓の題「Kindle」(上から 9pt)。その下の真ん中に柱の書名(上から 61pt・字の高さ 11.5pt)。本文は 103pt から
//   - 下: 左に「23ページ中の3ページ目」、右に「7%」(下から 35pt・字の高さ 11.5pt。柱と同じ小さい字)
//   - 横に注釈の欄を開いたとき: 本文は残りの幅に組み直され、柱・ページ・% もその幅の中で同じ並びになる(欄は 270pt ほど)
//   - 本の中のページの一覧(本文の真ん中を押すと出る): 下の帯には何も無く、その上(下から 95pt ほど)の真ん中に
//     「23ページ中の14ページ目 · 章を読み終えるまで…」。上の真ん中に同じ書名。注釈の欄も開いていれば、どちらも本文側の真ん中へ寄る
//   - 本の中の検索: 窓いっぱいが暗い地に替わり、上の左端に検索の欄、右端に「Cancel」。書名もページも出ない
// 見分け方: 下の帯にページか位置か % があれば本の窓。書名は、上の帯で窓の真ん中にあり、下の帯と同じ小さい字の行のうち、
// いちばん上のもの(本文の字は大きく、窓の題は「Kindle」なので外れる)。

import CoreGraphics
import Foundation
import Vision

public enum BookBands {
  /// 読んだ1行(窓の座標・pt・左上が原点)。
  public struct Line: Equatable, Sendable {
    public var text: String
    public var box: CGRect
    public init(_ text: String, _ box: CGRect) {
      self.text = text
      self.box = box
    }
  }

  public struct Info: Equatable, Sendable {
    /// 下の帯にページ・位置・% があった(本を開いている)
    public var isBook = false
    public var title: String?
    /// 本の中のページの一覧(isBook は false のまま。書名が始めた本と同じかは、呼ぶ側が確かめる)
    public var isOverview = false
    /// 本の中の検索らしい画面(書名は出ないので、どの本かはこれだけでは分からない)
    public var isSearch = false
    public var page: Int?
    public var total: Int?
    public var percent: Int?
    /// 始めた本でも本棚でもなく、字のほとんど無い画面(検索などが開く途中)
    public var isBlank = false
    /// 横に開いた欄(注釈)の幅(pt。無ければ 0)。書名の位置か、ページの行と % の並びから分かる。どちらも読めなければ nil
    public var pane: CGFloat?
    /// ページや % の字の高さ(pt)。柱の書名も同じ小さい字
    public var chromeHeight: CGFloat?
    /// そのうち小さいほう(% の枠だけ大きく読まれることがある)
    var chromeLow: CGFloat?
  }

  /// 撮る帯の高さ(pt)。上は窓の題と柱、下はページと %(本文の下の端にかからない高さ)。
  static let topHeight: CGFloat = 120
  /// 柱(書名)が出る帯の下の端(pt)。ここより下は本文(ReadingApps の本文の上の余白と同じ)
  static let headerBottom: CGFloat = 90
  static let bottomHeight: CGFloat = 50
  /// 横の欄とみなす幅の下限(pt。本物の注釈の欄は 270 ほど)と、窓の幅に対する上限
  static let paneMin: CGFloat = 200
  static let paneMax: CGFloat = 0.55
  /// 計測中に下の帯が本の形でなかったときだけ、ページの一覧かを見るために撮る帯の高さ
  static let overviewHeight: CGFloat = 130

  /// 絵の中の文字を読む(テストでは作りものに替える)。
  public typealias Recognize = @MainActor (_ image: CGImage, _ rect: CGRect) async throws -> [Line]

  /// 計測中の本の窓の帯を読む。撮るのは必ず入口(CaptureGate)から。文字認識は重い(帯1本で 0.2 秒ほど)ので、
  /// 始めた本だと確かめられたときの柱の絵を1組だけ覚え、柱が同じ絵の間は、その書名のままとする(ページをめくっても柱の絵は
  /// 替わらない)。読めなかった・違う・似ているだけの結果は覚えず、次に見たときに必ず読み直す。計測が終わったら forget で捨てる。
  @MainActor
  public final class Reader {
    private let gate: CaptureGate
    private let recognize: Recognize
    /// 帯1本の文字認識を待つ長さ(ふつうは 0.2 秒ほど。初めの1回は読み込みで遅い)
    var limit: Duration = .seconds(10)
    private var known: (pass: CaptureGate.Pass, size: CGSize, top: Data, bottom: Data, info: Info)?
    /// 始めた本の一覧・検索だと読めた画面。同じ絵の間は読み直さない
    private var aside: (pass: CaptureGate.Pass, size: CGSize, top: Data, bottom: Data, info: Info)?

    public init(gate: CaptureGate, recognize: @escaping Recognize = { try await BookBands.band($0, $1) }) {
      self.gate = gate
      self.recognize = recognize
    }

    public func forget() { (known, aside) = (nil, nil) }

    /// 下の帯で本の窓かを、上の帯で書名を読む。書名は毎回確かめる(同じ窓で本が替わったのを見落とさない)。
    /// book は始めた本の書名。nil なら、ここで読めた書名が始めた本になる(「読む」を押したとき)。
    public func read(_ pass: CaptureGate.Pass, book: String? = nil) async throws -> Info {
      let bottom = try await gate.shoot(pass, .bottom(bottomHeight))
      let top = try await gate.shoot(pass, .top(topHeight))
      return try await read(pass, top: top, bottom: bottom, book: book) { [gate] in try await gate.shoot(pass, .bottom(overviewHeight)) }
    }

    /// 窓全体を撮った1枚から読む。本文と書名が同じ瞬間の絵なので、「この本文はこの本のもの」と言える。
    func read(_ pass: CaptureGate.Pass, whole: Shot, book: String?) async throws -> Info {
      guard let top = whole.crop(.top(topHeight)), let bottom = whole.crop(.bottom(bottomHeight)) else { return Info() }
      return try await read(pass, top: top, bottom: bottom, book: book) { whole.crop(.bottom(overviewHeight)) }
    }

    private func seen(_ band: Shot) async throws -> [Line] {
      let recognize = self.recognize, image = band.enlarged().image
      return try await within(limit) { try await recognize(image, band.rect) }
    }

    /// lower は、下の帯が本の形でなかったときに、一覧かを見る高い帯を撮る(計測中だけ。一覧や検索の画面からは始めない)。
    func read(
      _ pass: CaptureGate.Pass, top: Shot, bottom: Shot, book: String?, lower: @MainActor () async throws -> Shot? = { nil }
    ) async throws -> Info {
      let size = bottom.window
      let tp = BookBands.pixels(top.image, rows: Int(headerBottom * top.scale)), bp = BookBands.pixels(bottom.image)
      let same = known.flatMap { $0.pass == pass && $0.size == size && $0.top == tp ? $0 : nil }
      if let same, same.bottom == bp { return same.info }
      if let a = aside, book != nil, a.pass == pass, a.size == size, a.top == tp, a.bottom == bp { return a.info }
      let foot = try await seen(bottom)
      var info = parse(top: [], bottom: foot, width: size.width)
      if info.isBook {
        if let same {
          info.title = same.info.title
          info.pane = same.info.pane ?? info.pane // 柱の絵が同じなら、欄の幅も同じ
        } else {
          let lines = try await seen(top)
          let head = parse(top: lines, bottom: [], width: size.width, chromeHeight: info.chromeHeight, chromeLow: info.chromeLow, pane: info.pane, book: book)
          (info.title, info.pane) = (head.title, head.pane ?? info.pane)
        }
      }
      if !info.isBook, book != nil {
        let head = try await seen(top)
        info.isSearch = BookBands.hasCancel(head, width: size.width)
        if !info.isSearch, let band = try await lower(), let line = BookBands.overviewLine(try await seen(band), width: size.width) {
          info.isOverview = true
          // 広い窓では、上の書名を文字認識が見落とすことがある。同じ書名が行の終わりにも出ているので、そちらも見る
          let titles = [parse(top: head, bottom: [], width: size.width, chromeHeight: line.box.height).title, BookBands.titleInOverview(line.text)].compactMap { $0 }
          info.title = titles.first { t in book.map { BookIdentity.mayBeOverview(of: $0, t) } ?? false } ?? titles.first
        }
        info.isBlank = !info.isSearch && !info.isOverview && BookBands.isBlank(top: head, bottom: foot)
      }
      // 読んでいる間に終わっていたら、何も残さず、結果も渡さない
      guard gate.isOpen(pass) else { throw CaptureGate.Refused.closed }
      if info.isBook, let t = info.title, book.map({ BookIdentity.sameBook($0, t) }) ?? true { known = (pass, size, tp, bp, info) }
      if let book, info.isSearch || BookIdentity.isOverview(of: book, info) { aside = (pass, size, tp, bp, info) }
      return info
    }
  }

  /// 絵の上から rows 行の画素(比べるためだけ)。
  static func pixels(_ image: CGImage, rows: Int? = nil) -> Data {
    let w = image.width, h = min(image.height, max(1, rows ?? image.height))
    var out = Data(count: w * h * 4)
    out.withUnsafeMutableBytes { buf in
      guard let ctx = CGContext(
        data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return }
      ctx.draw(image, in: CGRect(x: 0, y: h - image.height, width: w, height: image.height))
    }
    return out
  }

  /// 帯の行から、本の窓か・書名・ページを取り出す。
  public static func parse(top: [Line], bottom: [Line], width: CGFloat, chromeHeight: CGFloat? = nil, chromeLow: CGFloat? = nil, pane: CGFloat? = nil, book: String? = nil) -> Info {
    var info = Info()
    var left: CGFloat?, right: CGFloat?
    var chrome: [CGFloat] = [] // ページや % の行の字の高さ(柱も同じ小さい字)
    for line in bottom {
      var hit = false
      if let m = line.text.firstMatch(of: /(\d+)\s*ページ中の\s*(\d+)\s*ページ目/) {
        info.total = Int(m.1)
        info.page = Int(m.2)
        hit = true
      } else if let m = line.text.firstMatch(of: /(?i)page\s*(\d+)\s*of\s*(\d+)/) {
        info.page = Int(m.1)
        info.total = Int(m.2)
        hit = true
      } else if line.text.contains(/位置\s*No|(?i)\blocation\s*\d|(?i)\bloc\s*\d|残り|(?i)\bleft in\b/) {
        hit = true
      }
      if let m = line.text.firstMatch(of: /^\s*(\d{1,3})\s*[%％⅜]\s*$/), let p = Int(m.1), p <= 100 {
        info.percent = p
        hit = true
      }
      if hit {
        chrome.append(line.box.height)
        if info.percent != nil, right == nil { right = line.box.maxX } else if left == nil { left = line.box.minX }
      }
    }
    info.isBook = !chrome.isEmpty
    if info.isBook { (info.chromeHeight, info.chromeLow) = (chrome.reduce(0, +) / CGFloat(chrome.count), chrome.min()) }
    // ページの行は左、% は右に、同じ余白で並ぶ。両端の和が本文側の幅
    if let l = left, let r = right {
      let rest = width - l - r
      info.pane = rest >= paneMin ? rest : 0
    }
    guard let h = info.chromeHeight ?? chromeHeight else { return info }
    let low = info.chromeLow ?? chromeLow ?? h
    // 書名(柱)は、本文より上の帯(headerBottom まで)の真ん中の行。字はページの行より少し大きいことがある
    // (字の大きさの設定で 1.2〜1.5 倍)。大きすぎる行(章の見出し)と小さすぎる行(ふりがな)は外す
    let fits = { (l: Line) in l.box.height >= low * 0.7 && l.box.height <= h * 2 }
    let header = top.filter { line in
      let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
      return !t.isEmpty && t.lowercased() != "kindle" && line.box.maxY <= headerBottom
    }
    let small = joined(header, height: low).filter(fits)
    // 書名は本文側の真ん中にある。% は読み損ねやすい(1倍の画面で「72⅜」など)ので、欄の幅は書名の位置で決める:
    // ページの行と % から出た幅の真ん中 → 窓の真ん中(欄は無い)→ 左へ寄った行(右に欄がある)の順に探す
    let near = min(width * 0.06, 60) // 欄があれば真ん中は 135pt ずれるので、広い窓でもそれより十分に狭く
    let centered = { (p: CGFloat) in
      small.filter { abs($0.box.midX - (width - p) / 2) <= near }.min { $0.box.minY < $1.box.minY }.map { ($0, p) }
    }
    let shifted = {
      small.map { ($0, width - 2 * $0.box.midX) }.filter { $0.1 >= paneMin && $0.1 <= width * paneMax }.min { $0.0.box.minY < $1.0.box.minY }
    }
    if var (line, p) = (pane ?? info.pane).flatMap(centered) ?? centered(0) ?? shifted() {
      // 書名のすぐ横の印や見出しまでつないだなら、真ん中からずれている。つなぐ前のほうが真ん中にあれば、そちらが書名
      // (欄が開いていると本当の真ん中が数 pt しか合わないので、欄の無いときだけ)
      let off = { (l: Line) in abs(l.box.midX - width / 2) }
      if p == 0, let part = header.filter({ fits($0) && line.box.contains($0.box) }).min(by: { off($0) < off($1) }), off(line) - off(part) > low * 0.6 { line = part }
      // 欄が開いていると真ん中では決められない。つないだ書名が始めた本と違い、つなぐ前の、より真ん中に近い行が始めた本と同じなら、
      // そちらが書名(「こころ」を読んでいて「こころ 続編」に替えたときは、つないだほうが真ん中にあるので、取り違えない)
      if let book, p > 0, !BookIdentity.sameBook(book, line.text) {
        let mid = (pane ?? info.pane).flatMap { $0 > 0 ? (width - $0) / 2 : nil }
        let away = { (l: Line) in mid.map { abs(l.box.midX - $0) } }
        if let part = header.first(where: { fits($0) && line.box.contains($0.box) && BookIdentity.sameBook(book, $0.text) }),
           let a = away(part), let b = away(line), b - a > low * 0.6 {
          line = part
          p = width - 2 * part.box.midX
        }
      }
      info.title = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
      info.pane = p
    }
    return info
  }

  /// 同じ高さに並ぶ、すき間の狭い行をつなぐ(書名の中の2つ続きの空白や全角の空白で、2行に割れて読まれることがある)。
  /// 欄の見出し(注釈)や道具の印は、字 4 つ分より離れているのでつながない。
  static func joined(_ lines: [Line], height: CGFloat) -> [Line] {
    var out: [Line] = []
    for line in lines.sorted(by: { $0.box.minX < $1.box.minX }) {
      if let i = out.lastIndex(where: {
        abs($0.box.midY - line.box.midY) <= height * 0.5 && line.box.minX - $0.box.maxX <= height * 4 && line.box.minX >= $0.box.midX
      }) {
        out[i] = Line(out[i].text + " " + line.text, out[i].box.union(line.box))
      } else {
        out.append(line)
      }
    }
    return out
  }

  /// 上の帯の右端に、検索をやめるボタンがあるか(語を入れると欄の案内の字は消えるので、ボタンで見分ける)。
  /// 開く途中は、帯の下のほうから上がってくる。
  static func hasCancel(_ lines: [Line], width: CGFloat) -> Bool {
    lines.contains { $0.box.minX > width * 0.85 && $0.text.contains(/^\s*(?i)(cancel|キャンセル)\s*$/) }
  }

  /// 字のほとんど無い画面か(画面が替わる途中)。本棚なら、上に見出しと検索の欄、下に本の名が並ぶ。
  static func isBlank(top: [Line], bottom: [Line]) -> Bool {
    let words = { (lines: [Line]) in
      lines.count { let t = $0.text.trimmingCharacters(in: .whitespacesAndNewlines); return t.count > 2 && t.lowercased() != "kindle" }
    }
    return words(bottom) == 0 && words(top) <= 1
  }

  /// 一覧の行の終わりの書名(「23ページ中の14ページ目・…・60%・みどりの舟」)。% のあとに何も無ければ nil。
  static func titleInOverview(_ text: String) -> String? {
    text.firstMatch(of: /\d\s*[%％⅜]\s*[・·•.．]\s*(\S.*)$/).map { String($0.1).trimmingCharacters(in: .whitespacesAndNewlines) }
  }

  /// ページの一覧の、ページ(位置)の表示の行。無ければ nil。行は本文側の真ん中にあり、右に注釈の欄があれば左へ寄り、
  /// 左から目次がかぶさると頭が隠れる。本棚の「続きを読む」(書名・60%まで読んでいます)は、ページの表示が無いので当たらない。
  static func overviewLine(_ lines: [Line], width: CGFloat) -> Line? {
    lines.first {
      $0.box.minX < width / 2 && $0.box.maxX > width * 0.42
        && $0.text.contains(/中の\s*\d+\s*ページ目|(?i)page\s*\d+\s*of\s*\d+|位置\s*No|(?i)\blocation\s*\d|(?i)\bloc\s*\d/)
    }
  }

  /// 2つの書名が読み違いの範囲か(正規化して、編集距離が長いほうの 1/4 以下)。
  public static func similar(_ a: String, _ b: String) -> Bool {
    let x = Array(ReadingApps.normalize(a)), y = Array(ReadingApps.normalize(b))
    if x == y { return true }
    guard !x.isEmpty, !y.isEmpty else { return false }
    var row = Array(0...y.count)
    for i in 1...x.count {
      var prev = row[0]
      row[0] = i
      for j in 1...y.count {
        let cur = row[j]
        row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1))
        prev = cur
      }
    }
    return row[y.count] * 4 <= max(x.count, y.count)
  }

  /// 帯を分ける幅と、隣と重ねる幅(pt)。短い書名の読み落としを、幅 900〜2560pt の作った絵 176 枚で比べて決めた
  /// (分けない 56・1200pt ずつ 21・1000pt ずつ 1)。重なりより長い行は、どの切れ端でも切れることがある
  static let tile: CGFloat = 1000
  static let tileOverlap: CGFloat = 500

  /// 窓の帯を読む。
  public static func band(_ image: CGImage, _ rect: CGRect) async throws -> [Line] {
    try await lines(in: image, rect: rect, until: rect.minY == 0 ? headerBottom : .infinity)
  }

  /// 帯の絵の中の文字の行(窓の座標に直す)。横に細長い絵は、文字認識が縮めて小さい字を落とすので、横に分けて縦に積んだ1枚に
  /// してから読む(時間は丸ごと読むのとほぼ同じ)。長くてどの切れ端でも切れた行は、その行の所だけ切り出して読み直す。
  /// until より下の行は、切れていても読み直さない(上の帯の、柱より下の本文。書名には使わない)。
  public static func lines(in image: CGImage, rect: CGRect, until: CGFloat = .infinity) async throws -> [Line] {
    let xs = tiles(rect.width), scale = CGFloat(image.width) / rect.width
    guard xs.count > 1, let sheet = stacked(image, xs, scale: scale) else { return try await recognized(in: image, rect: rect) }
    let h = rect.height
    let got = try await recognized(in: sheet, rect: CGRect(x: 0, y: 0, width: tile, height: h * CGFloat(xs.count)))
    var (whole, cut) = sorted(got.map { l in
      let i = min(xs.count - 1, max(0, Int(l.box.midY / h)))
      let edge = l.box.height * 1.5 // 切れ目にかかった字は、読まれずに落ちることがある
      return Piece(
        line: Line(l.text, l.box.offsetBy(dx: rect.minX + xs[i], dy: rect.minY - CGFloat(i) * h)),
        openLeft: i > 0 && l.box.minX < edge, openRight: i < xs.count - 1 && l.box.maxX > tile - edge)
    })
    for span in cut where span.maxY <= until {
      let part = span.insetBy(dx: -20, dy: 0).intersection(rect)
      let px = CGRect(x: ((part.minX - rect.minX) * scale).rounded(), y: 0, width: (part.width * scale).rounded(), height: CGFloat(image.height))
      guard let strip = image.cropping(to: px) else { continue }
      let again = try await recognized(in: strip, rect: CGRect(x: part.minX, y: rect.minY, width: part.width, height: h))
      whole = merged(whole + again.filter { abs($0.box.midY - span.midY) <= span.height / 2 })
    }
    return whole
  }

  /// 分けた切れ端の左端(pt)。狭い帯は分けない。
  static func tiles(_ width: CGFloat) -> [CGFloat] {
    guard width > tile else { return [0] }
    let n = Int(((width - tileOverlap) / (tile - tileOverlap)).rounded(.up))
    return (0..<n).map { ((width - tile) * CGFloat($0) / CGFloat(n - 1)).rounded() }
  }

  private static func stacked(_ image: CGImage, _ xs: [CGFloat], scale: CGFloat) -> CGImage? {
    let w = Int(tile * scale), h = image.height
    guard let ctx = CGContext(
      data: nil, width: w, height: h * xs.count, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    for (i, x) in xs.enumerated() {
      guard let part = image.cropping(to: CGRect(x: Int(x * scale), y: 0, width: w, height: h)) else { return nil }
      ctx.draw(part, in: CGRect(x: 0, y: h * (xs.count - 1 - i), width: part.width, height: h))
    }
    return ctx.makeImage()
  }

  /// 切れ端で読んだ1行と、その端が切れ目にかかっているか
  struct Piece {
    var line: Line
    var openLeft = false
    var openRight = false
  }

  /// 丸ごと読めた行(重ねた所で2度読んだものは1つに)と、どの切れ端でも切れていた行の範囲。
  static func sorted(_ pieces: [Piece]) -> (whole: [Line], cut: [CGRect]) {
    let whole = merged(pieces.filter { !$0.openLeft && !$0.openRight }.map(\.line))
    var cut: [CGRect] = []
    for p in pieces.sorted(by: { $0.line.box.minX < $1.line.box.minX }) where p.openLeft || p.openRight {
      if whole.contains(where: { same($0.box, p.line.box) }) { continue }
      // 隣の切れ端で読み落とされていても、続きまで入るように広げる
      var b = p.line.box
      if p.openLeft { b = b.union(b.offsetBy(dx: -40, dy: 0)) }
      if p.openRight { b = b.union(b.offsetBy(dx: 40, dy: 0)) }
      if let i = cut.firstIndex(where: { abs($0.midY - b.midY) <= max($0.height, b.height) / 2 && $0.maxX > b.minX }) { cut[i] = cut[i].union(b) } else { cut.append(b) }
    }
    return (whole, cut)
  }

  /// 重ねた所で2度読んだ行は、長く読めたほう1つにする。
  static func merged(_ lines: [Line]) -> [Line] {
    lines.sorted { $0.box.width > $1.box.width }.reduce(into: []) { out, line in
      if !out.contains(where: { same($0.box, line.box) }) { out.append(line) }
    }
  }

  private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.midY - b.midY) <= max(a.height, b.height) / 2 && min(a.maxX, b.maxX) - max(a.minX, b.minX) > min(a.width, b.width) / 2
  }

  private static func recognized(in image: CGImage, rect: CGRect) async throws -> [Line] {
    var request = RecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = [Locale.Language(identifier: "ja-JP"), Locale.Language(identifier: "en-US")]
    request.usesLanguageCorrection = false
    let observations = try await TextRecognition.shared.run { [request] in try await request.perform(on: image, orientation: nil) }
    return observations.compactMap { o in
      guard let text = o.topCandidates(1).first?.string else { return nil }
      let b = o.boundingBox // 0〜1・左下が原点
      let box = CGRect(
        x: rect.minX + b.origin.x * rect.width,
        y: rect.minY + (1 - b.origin.y - b.height) * rect.height,
        width: b.width * rect.width,
        height: b.height * rect.height
      )
      return Line(text, box)
    }
  }
}
