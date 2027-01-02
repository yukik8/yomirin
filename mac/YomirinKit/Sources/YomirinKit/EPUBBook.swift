// 本人が開いた EPUB を、窓の大きさずつの画面に分けて、絵と字にする(#75)。
// 閉じた窓(EPUBPage)は画面に出さず、作った絵だけを渡す。本の中のリンク・右クリックのメニュー・ドラッグに、本人の操作が届く道を作らない。
//
// 章を段に組み、1段 = 1画面として送る。いまいる所は「章と、章の頭からの字の数」で持ち、窓の大きさを替えても同じ所に戻れるようにする。

import AppKit
import Synchronization
import WebKit

@MainActor
public final class EPUBBook {
  /// 本の中の場所。組み方(窓の大きさ・字の大きさ)に依らない
  public struct Place: Hashable, Codable, Sendable {
    public var chapter: Int
    /// 章の頭からの字の数(絵と、動画・音声の札は1つで1字)
    public var offset: Int
    /// 字の無い画面: offset の字がある画面の、何枚前か
    public var before = 0
    public init(chapter: Int, offset: Int, before: Int = 0) { (self.chapter, self.offset, self.before) = (chapter, offset, before) }
  }

  public struct Screen: Sendable {
    public internal(set) var place: Place
    /// 章の中で何枚目か(0 から)・章が何枚か
    public internal(set) var index: Int
    public let count: Int
    /// 開けない章は、絵も字も nil(白い紙として、先へ進める)
    public let image: CGImage?
    /// 見えている字。箱は、紙の左上が原点の pt
    public let page: ReadPage?
    /// 紙の大きさ(pt)
    public let size: CGSize
    public let vertical: Bool
    /// 本のどこまで読んだか(0〜1。章の大きさから見積もる)
    public let progress: Double
    /// 本の終わりの画面か(開けなかった章は、読んでいないので、終わりとしない)
    public let isLast: Bool
    var failed: Failed?
  }

  /// 開けなかった理由
  enum Failed {
    /// 中身を断った(束に無い・壊れている)。もう1度頼んでも同じ
    case refused
    /// 時間切れか、WebKit の失敗。もう1度頼めば開けるかもしれない
    case late
  }

  public enum Target: Hashable, Sendable {
    case at(Place)
    /// 章の index 枚目(nil なら最後の1枚)
    case page(chapter: Int, index: Int?)

    var chapter: Int { switch self { case .at(let p): p.chapter; case .page(let c, _): c } }
    /// 章の最後の1枚か
    var isEnd: Bool { self == .page(chapter: chapter, index: nil) }
  }

  public let title: String?
  /// 右へめくって戻る本か(決まりが書かれていなければ nil。画面の vertical で決める)
  public let rightToLeft: Bool?
  /// 字の大きさ(1 = 本が決めた大きさ。何も決めていない本では 16pt)
  public var zoom: CGFloat = 1.25
  /// 横書きの紙の広さの上限(pt。行が長すぎると読みにくい)
  static let widest: CGFloat = 720

  private nonisolated let file: EPUBFile
  /// 章の大きさを、頭から足していったもの
  private let sizes: [Int]
  /// 待つ上限(変えるのはテストだけ)
  struct Limits {
    /// 章を開き終えるまで・頼まれた1枚へ動かすまで・字を拾い終えるまで・絵を1枚作り終えるまで
    var open = Duration.seconds(20), move = Duration.seconds(10), read = Duration.seconds(3), draw = Duration.seconds(10)
  }
  var limits: Limits
  /// 絵を作っているところか(テスト用)
  private(set) var drawing = false
  /// 章を組んでいないか(テスト用)
  var isIdle: Bool { laid == nil }
  /// 章を組み終えた(テスト用)
  var onLaid: ((EPUBPage) throws -> Void)?
  /// 頼まれた1枚へ動かした(テスト用)
  var onMoved: (() throws -> Void)?
  /// XHTML としての文法が壊れていて、ふつうの HTML として開き直す章
  private let loose = Mutex<Set<String>>([])
  private(set) var window: EPUBPage?
  private struct Laid: Equatable {
    var chapter: Int
    var room: CGSize
    var zoom: CGFloat
  }
  private var laid: (key: Laid, size: CGSize, count: Int, vertical: Bool)?
  /// 最後に組めた章の枚数。そのあとの1枚だけが作れなかったとき、何枚目だったかを残すため(窓を捨てても覚えておく)
  private var counted: (key: Laid, count: Int)?
  private var last: Task<Void, Never>?
  /// 絵の広さ1つあたりの画素(picture)
  var density: CGFloat = 1

  public convenience init(_ file: EPUBFile) { self.init(file, limits: Limits()) }

  init(_ file: EPUBFile, limits: Limits) {
    self.file = file
    self.limits = limits
    (title, rightToLeft) = (file.title, file.rightToLeft)
    var sum = 0
    sizes = [0] + file.chapters.map { sum += max(1, file.size($0) ?? 1); return sum }
  }

  func isLast(chapter c: Int) -> Bool { c == file.chapters.count - 1 }

  /// 閉じた窓を先に作っておく。止める決まりを組めなければ投げる
  func warm() async throws { _ = try await opened() }

  /// s の次(前)の画面。本の端なら nil。
  public func target(after s: Screen) -> Target? {
    s.index + 1 < s.count ? .page(chapter: s.place.chapter, index: s.index + 1) : isLast(chapter: s.place.chapter) ? nil : .page(chapter: s.place.chapter + 1, index: 0)
  }
  public func target(before s: Screen) -> Target? {
    s.index > 0 ? .page(chapter: s.place.chapter, index: s.index - 1) : s.place.chapter > 0 ? .page(chapter: s.place.chapter - 1, index: nil) : nil
  }

  /// 画面を1枚作る(頼まれた順に1枚ずつ)。room: 紙を置ける広さ(pt)、scale: 1pt あたりの画素。
  /// 取り消したときと、止める決まりを組めないときは投げる。
  public func screen(_ t: Target, in room: CGSize, scale: CGFloat) async throws -> Screen {
    let before = last
    let work = Task { () throws -> Screen in
      await before?.value
      try Task.checkCancellation()
      return try await make(t, room, scale)
    }
    last = Task { _ = await work.result }
    return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
  }

  /// again: WebKit の側の失敗で、もう一度やり直しているところか
  private func make(_ t: Target, _ room: CGSize, _ scale: CGFloat, again: Bool = false) async throws -> Screen {
    let c = t.chapter
    precondition(file.chapters.indices.contains(c))
    do {
      return try await draw(t, c, room, scale)
    } catch let e as EPUBPage.Refused where e == .noRules {
      throw e
    } catch {
      try Task.checkCancellation()
      (window, laid) = (nil, nil) // 固まっているかもしれないので、次は新しい窓で開く
      // 中身を断ったのでも時間切れでもなければ、WebKit の側の失敗(子のプロセスが片付けられた・理由の無いエラー)。章のせいと決めず、1回だけやり直す
      if !again, !(error is EPUBPage.Refused), !(error is TimedOut) {
        AppModel.debug("EPUB: WebKit の失敗。開き直す(\(error))")
        try await Task.sleep(for: .milliseconds(300)) // 機械が重いときに、すぐ頼み直さない
        return try await make(t, room, scale, again: true)
      }
      AppModel.debug("EPUB: 章を開けない(\(error))")
      // いた所は残す(字の大きさや窓の大きさを替えたときの失敗で、章の頭へ戻さない)
      let place = if case .at(let p) = t { p } else { Place(chapter: c, offset: 0) }
      // 章は組めて、この1枚だけが作れなかったなら、何枚目かを残す(次へで、章の残りを飛ばさない)
      let n = counted.flatMap { $0.key == Laid(chapter: c, room: room, zoom: zoom) ? $0.count : nil } ?? 1
      let i = if case .page(_, let i) = t { min(i ?? .max, n - 1) } else { 0 }
      return Screen(
        place: place, index: i, count: n, image: nil, page: nil, size: room, vertical: rightToLeft ?? false,
        progress: progress(c, Double(i + 1) / Double(n)), isLast: false, failed: error as? EPUBPage.Refused == .notShown ? .refused : .late
      )
    }
  }

  private func draw(_ t: Target, _ c: Int, _ room: CGSize, _ scale: CGFloat) async throws -> Screen {
    let w = try await opened(), l = try await lay(w, Laid(chapter: c, room: room, zoom: zoom))
    let wanted: [String: Any] = switch t {
    case .at(let p): ["offset": p.offset, "before": p.before, "index": NSNull()]
    case .page(_, let i): ["index": min(i ?? .max, l.count - 1), "offset": NSNull(), "before": 0]
    }
    guard let at = try await w.run(Self.moving, wanted.merging(["count": l.count]) { $1 }, within: limits.move) as? [Int], at.count == 3 else { throw EPUBPage.Refused.notShown }
    try onMoved?()
    var page: ReadPage?
    do {
      let css = CGRect(x: 0, y: 0, width: l.size.width / l.key.zoom, height: l.size.height / l.key.zoom)
      page = try await w.read(in: css, within: limits.read)
      for i in page!.lines.indices { page!.lines[i].box = page!.lines[i].box.applying(CGAffineTransform(scaleX: l.key.zoom, y: l.key.zoom)) }
    } catch EPUBPage.Refused.tooLong {} // 字だけ読めない。絵は出す
    let image = try await picture(w, l.size.width, scale)
    return Screen(
      place: Place(chapter: c, offset: at[1], before: at[2]), index: at[0], count: l.count, image: image, page: page, size: l.size, vertical: l.vertical,
      progress: progress(c, Double(at[0] + 1) / Double(l.count)), isLast: c == file.chapters.count - 1 && at[0] == l.count - 1
    )
  }

  /// 画面に出していない窓では、1pt が何画素になるか(1か2か)が決まらない。できた絵が頼んだ広さと違えば、合わせて作り直す。
  private func picture(_ w: EPUBPage, _ width: CGFloat, _ scale: CGFloat) async throws -> CGImage? {
    let want = (width * scale).rounded()
    var image: CGImage?
    drawing = true
    defer { drawing = false }
    for _ in 0..<2 {
      let s = WKSnapshotConfiguration()
      s.afterScreenUpdates = true
      s.snapshotWidth = NSNumber(value: Double(want / density))
      do {
        image = try await within(limits.draw, cancelled: .milliseconds(500), halt: w.halt) { try await w.view.takeSnapshot(configuration: s).cgImage(forProposedRect: nil, context: nil, hints: nil) }
      } catch {
        (window, laid) = (nil, nil) // WebKit の描くのは止められない。窓ごと捨て、次は新しい窓で開く
        throw error
      }
      guard let image, abs(CGFloat(image.width) - want) > 1 else { break }
      density *= CGFloat(image.width) / want
    }
    return image
  }

  private func progress(_ c: Int, _ part: Double) -> Double { (Double(sizes[c]) + Double(sizes[c + 1] - sizes[c]) * part) / Double(sizes[sizes.count - 1]) }

  /// 閉じた窓に渡すもの。音と動画は再生しないので、広げもしない
  nonisolated func find(_ path: String) -> EPUBPage.Resource? {
    guard !file.isMedia(path), var r = file.find(path) else { return nil }
    if loose.withLock({ $0.contains(path) }) {
      // 字の種類は XML の決まりどおり、頭に書かれたもの。無ければ UTF-8
      let head = String(decoding: r.data.prefix(200), as: UTF8.self)
      r.mime = "text/html; charset=" + (head.firstMatch(of: /^<\?xml[^>]*encoding\s*=\s*["']([A-Za-z0-9._\-]+)["']/).map { String($0.1) } ?? "utf-8")
    }
    return r
  }

  private func opened() async throws -> EPUBPage {
    if let window { return window }
    let w = try await EPUBPage.open({ [weak self] in self?.find($0) }, sizes: { [file] in file.size($0) }, limit: limits.open)
    window = w
    return w
  }

  /// 章を開いて、段に組む。同じ章・同じ広さなら、組んだまま。
  private func lay(_ w: EPUBPage, _ key: Laid) async throws -> (key: Laid, size: CGSize, count: Int, vertical: Bool) {
    if let laid, laid.key == key { return laid }
    laid = nil
    w.view.frame = CGRect(origin: .zero, size: key.room)
    w.view.pageZoom = key.zoom
    let path = file.chapters[key.chapter]
    try await w.show(path)
    // 文法の壊れた XHTML は、途中までの字と英語の知らせになる。それを本文として見せず、ふつうの HTML として開き直す
    if !loose.withLock({ $0.contains(path) }), try await w.run("return Document.prototype.getElementsByTagNameNS.call(document, '*', 'parsererror').length > 0", within: limits.open) as? Bool == true {
      loose.withLock { _ = $0.insert(path) }
      try await w.show(path)
    }
    guard let down = try await w.run("return \(Self.down)", within: limits.open) as? Bool else { throw EPUBPage.Refused.notShown }
    let size = CGSize(width: down ? key.room.width : min(key.room.width, Self.widest), height: key.room.height)
    w.view.frame.size = size
    guard let n = try await w.run(Self.laying, ["width": Double(size.width / key.zoom), "height": Double(size.height / key.zoom)], within: limits.open) as? Int else { throw EPUBPage.Refused.notShown }
    let l = (key: key, size: size, count: max(1, n), vertical: down)
    laid = l
    try onLaid?(w)
    counted = (key, l.count)
    return l
  }

  // MARK: 自分のスクリプト(ページからは見えない世界で動く)。document の値は名前を付けた部品に隠されることがあるので、元の形から呼ぶ

  private static let root = "Object.getOwnPropertyDescriptor(Document.prototype, 'documentElement').get.call(document)"
  private static let body = "(Object.getOwnPropertyDescriptor(Document.prototype, 'body').get.call(document) ?? \(root))"
  private static let down = "getComputedStyle(\(body)).writingMode !== 'horizontal-tb'"

  /// 段に組み、枚数を返す
  private static let laying = #"""
    const root = \#(root), body = \#(body), down = \#(down)
    const set = (el, o) => { for (const k in o) CSSStyleDeclaration.prototype.setProperty.call(Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'style').get.call(el), k, o[k], 'important') }
    if (!(root instanceof HTMLElement) || body === root) return 1 // 絵だけの章(SVG)
    const m = Math.round(Math.min(56, Math.min(width, height) * 0.08)), long = (down ? height : width) - 2 * m, across = (down ? width : height) - 2 * m
    const style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style')
    // 章の全部にかける決まり(@layer の中の !important は、本の様式の !important に勝つ)。段をまたぐ見出しは、あとの段組みを崩す。長い語は折り返す
    style.textContent = `@layer yomirin { * { column-span: none !important } * { overflow-wrap: anywhere !important } }`
    style.textContent += `img, svg, video, canvas, object { max-width: ${width - 2 * m}px !important; max-height: ${height - 2 * m - 32}px !important; object-fit: contain; break-inside: avoid }`
    // 動画と音声は再生できない(絵にするだけなので)。空白にせず、あることが分かる札を置く。字は様式で出し、本文として拾わない
    const tag = (kind) => `content: '${kind}'; display: flex; align-items: center; justify-content: center; box-sizing: border-box; writing-mode: horizontal-tb; width: min(13em, ${width - 2 * m}px); height: 4em; margin: 1em auto; border: 1px solid #4f3a2c; border-radius: 6px; color: #4f3a2c; background: #fdfaf3; font: 14px/1.4 "Hiragino Maru Gothic ProN", -apple-system, sans-serif; text-indent: 0; letter-spacing: 0; break-inside: avoid`
    style.textContent += ` video, audio { display: none !important } yomirin-video, yomirin-audio { display: block; break-inside: avoid } yomirin-video::before { ${tag('ここに動画があります')} } yomirin-audio::before { ${tag('ここに音声があります')} }`
    for (const el of Document.prototype.querySelectorAll.call(document, 'video, audio')) {
      if (el instanceof HTMLAudioElement && !el.hasAttribute('controls')) continue // もともと見えない音
      el.before(document.createElementNS('http://www.w3.org/1999/xhtml', el instanceof HTMLVideoElement ? 'yomirin-video' : 'yomirin-audio'))
    }
    Element.prototype.append.call(root, style)
    // 本の様式で決まる見た目を見て替えるもの(見てから、まとめて替える)。改ページは、段の区切りにしないと効かない。
    // 前の区切りから中身が無い所では区切らない(章の頭や、入れ子の区切りで、白い紙ができる)
    const page = /^(page|left|right|recto|verso|always|all|column)$/, fixes = [], open = []
    const walk = Document.prototype.createTreeWalker.call(document, body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, (n) => n instanceof HTMLElement && getComputedStyle(n).display === 'none' ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT)
    let filled = false
    const cut = () => { const was = filled; filled = false; return was ? 'column' : 'auto' }
    const close = (next) => {
      while (open.length && !(next && Node.prototype.contains.call(open.at(-1).el, next))) { const { o } = open.pop(); if (o['break-after']) o['break-after'] = cut() }
    }
    for (let n = walk.nextNode(); n; n = walk.nextNode()) {
      close(n)
      if (n instanceof Text) { if (/\S/.test(n.data)) filled = true; continue }
      if (!(n instanceof HTMLElement)) { filled = true; continue }
      const s = getComputedStyle(n), o = {}
      if (s.whiteSpace === 'pre') o['white-space'] = 'pre-wrap'
      if (page.test(s.breakBefore)) o['break-before'] = cut()
      if (page.test(s.breakAfter)) { o['break-after'] = 'auto'; open.push({ el: n, o }) }
      if (/^(img|video|canvas|object|hr|yomirin-video|yomirin-audio)$/.test(Object.getOwnPropertyDescriptor(Element.prototype, 'localName').get.call(n))) filled = true
      for (const _ in o) { fixes.push([n, o]); break }
    }
    close(null)
    for (const [el, o] of fixes) set(el, o)
    const plain = { zoom: '1', contain: 'none', 'clip-path': 'none' }
    if (down) plain.direction = 'ltr'
    set(root, plain)
    set(body, plain)
    set(root, { margin: '0', padding: '0', border: '0', width: width + 'px', height: height + 'px', 'min-width': '0', 'min-height': '0', 'max-width': 'none', 'max-height': 'none', overflow: 'hidden', position: 'static', columns: 'auto', transform: 'none' })
    set(body, {
      margin: '0', border: '0', 'box-sizing': 'border-box', width: width + 'px', height: height + 'px', 'min-width': '0', 'min-height': '0', 'max-width': 'none', 'max-height': 'none',
      padding: m + 'px', 'column-width': long + 'px', 'column-count': 'auto', 'column-gap': 2 * m + 'px', 'column-rule': 'none', 'column-fill': 'auto', overflow: 'visible', position: 'static', float: 'none', display: 'block', transform: 'none',
    })
    const whole = down ? body.scrollHeight : body.scrollWidth
    return Math.max(1, Math.ceil((whole - 1) / (down ? height : width)))
    """#

  /// 頼まれた1枚へ動かし、[何枚目か, 章の頭からの字の数, その字の画面の何枚前か] を返す
  private static let moving = #"""
    const root = \#(root), body = \#(body), down = \#(down)
    if (!(root instanceof HTMLElement) || body === root) return [0, 0, 0]
    const style = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'style').get.call(body)
    const back = getComputedStyle(body).direction === 'rtl' && !down // 段が左へ並ぶ
    const long = down ? innerHeight : innerWidth
    const go = (k) => CSSStyleDeclaration.prototype.setProperty.call(style, 'transform', k ? `translate${down ? 'Y' : 'X'}(${(back ? 1 : -1) * k * long}px)` : 'none', 'important')
    go(0)
    // 枠が何枚目から何枚目にかかるか
    const span = (r) => { const a = down ? r.top : back ? long - r.right : r.left, b = down ? r.bottom : back ? long - r.left : r.right; return [Math.floor((a + 0.5) / long), Math.floor((b - 0.5) / long)] }
    const walk = Document.prototype.createTreeWalker.call(document, body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT)
    const nameOf = Object.getOwnPropertyDescriptor(Element.prototype, 'localName').get
    const range = new Range()
    let sum = 0
    // 字と絵を頭から順に。hit(枠を返す関数, 長さ) が数を返したら、それが答え
    const each = (hit) => {
      for (let n = walk.nextNode(); n; n = walk.nextNode()) {
        let size = 0, box = null
        if (n instanceof Text) {
          size = n.data.length
          box = (a, b) => { range.setStart(n, a); range.setEnd(n, b); return range.getBoundingClientRect() }
        } else if (/^(img|svg|canvas|object|yomirin-video|yomirin-audio)$/.test(nameOf.call(n))) {
          size = 1
          box = () => Element.prototype.getBoundingClientRect.call(n)
        } else continue
        const r = hit(box, size)
        if (r != null) return r
        sum += size
      }
      return null
    }
    const real = (r) => r.width > 0 || r.height > 0
    let k = 0
    if (typeof offset === 'number') {
      // その字(大きさが無ければ、次にある字)が入る1枚
      k = each((box, size) => {
        if (sum + size <= offset) return null
        for (let i = Math.max(0, offset - sum); i < size; i += 1) { const r = box(i, i + 1); if (real(r)) return span(r)[1] } // 行の頭の字の枠は、前の行の終わり(前の枚のことがある)も含む
        return null
      }) ?? (offset > 0 ? count - 1 : 0)
      k = Math.min(Math.max(k - before, 0), count - 1)
      go(k)
      return [k, offset, before]
    }
    // その1枚の、最初の字
    k = index
    let found = count - 1 // その字がある画面(字が無ければ、章の終わり)
    const at = each((box, size) => {
      const all = box(0, size)
      if (!real(all) || span(all)[1] < k) return null
      let a = 0, b = size // 前の枚にある字と、k 枚目から先にある字の境
      while (b - a > 1) { const m = (a + b) >> 1, r = box(a, m); if (real(r) && span(r)[1] >= k) b = m; else a = m }
      found = span(box(a, a + 1))[1]
      return sum + a
    }) ?? sum
    go(k)
    return k === 0 && found === 0 ? [0, 0, 0] : [k, at, Math.max(0, found - k)]
    """#
}
