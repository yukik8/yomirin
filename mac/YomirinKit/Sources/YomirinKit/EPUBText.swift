// 閉じた窓(EPUBPage)で開いた章から、見えている範囲の字を取る(#75)。返す形は、撮って読んだページ(PageReader)と同じ ReadPage。
// 字は呼んだ側に返すだけ(ファイルにも記録にもサーバにも出さない)。

import CoreGraphics
import Foundation

extension EPUBPage {
  /// いま開いているページの、area(窓の左上が原点の pt。無ければ窓に見えている所)に真ん中が入る字を、行と段落にして返す。
  /// ふりがなと、見えていない字は入れない。段落の番号は、縦書きにも付ける。
  /// わざと重く作った章では、途中でやめて tooLong を投げる。
  public func read(in area: CGRect? = nil) async throws -> ReadPage { try await read(in: area, within: .seconds(3)) }

  /// limit: 組み終わってから、字を拾うのにかける上限(変えるのはテストだけ)
  func read(in area: CGRect? = nil, within limit: Duration) async throws -> ReadPage {
    let t0 = Date()
    let a = area ?? CGRect(origin: .zero, size: view.bounds.size)
    // スクリプトの中の時計が効かないとき(組むだけで長くかかるとき)のために、待つ側にも上限を置く
    let out = try await run(Self.reading, ["left": Double(a.minX), "top": Double(a.minY), "right": Double(a.maxX), "bottom": Double(a.maxY), "limit": limit / .milliseconds(1)], within: limit + .seconds(12)) as? [String: Any] ?? [:]
    if out["late"] != nil { throw Refused.tooLong }
    let lines = (out["lines"] as? [[String: Any]] ?? []).compactMap { l -> ReadLine? in
      guard let t = l["t"] as? String, let b = l["b"] as? [Double], b.count == 4 else { return nil }
      return ReadLine(text: t, box: CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]), paragraph: l["p"] as? Int)
    }
    let vertical = out["vertical"] as? Bool ?? false
    return ReadPage(vertical: vertical, lines: lines, columns: vertical ? lines.count : 0, ruby: out["ruby"] as? Int ?? 0, ms: Int(Date().timeIntervalSince(t0) * 1000))
  }

  /// 自分のスクリプトを動かし、limit までに答えが無ければ tooLong を投げる。動いているスクリプトは止められないので、その窓は開き直す。
  func run(_ script: String, _ arguments: [String: Any] = [:], within limit: Duration) async throws -> Any? {
    var waiting: CheckedContinuation<Void, any Error>?
    var answer: Any?
    try await withCheckedThrowingContinuation { k in
      waiting = k
      let timer = Task {
        try await Task.sleep(for: limit)
        waiting?.resume(throwing: Refused.tooLong)
        waiting = nil
      }
      Task {
        do {
          answer = try await run(script, arguments)
          waiting?.resume()
        } catch { waiting?.resume(throwing: error) }
        waiting = nil
        timer.cancel()
      }
    }
    return answer
  }

  /// 字を1つずつ、組まれた位置と一緒に拾い、行にまとめる。
  /// document と要素の関数や値は、名前を付けた部品(name="createTreeWalker"・name="parentElement" など)で隠されることがあるので、元の形から呼ぶ。
  private static let reading = #"""
    const inside = (r) => { const x = (r.left + r.right) / 2, y = (r.top + r.bottom) / 2; return x >= left && x < right && y >= top && y < bottom }
    const wide = (c) => c.codePointAt(0) >= 0x2e80
    const middle = (xs) => xs.sort((a, b) => a - b)[xs.length >> 1]
    const get = (type, key) => { const f = Object.getOwnPropertyDescriptor(type.prototype, key).get; return (o) => f.call(o) }
    const call = (type, key) => { const f = type.prototype[key]; return (o, ...a) => f.apply(o, a) }
    const parentOf = get(Node, 'parentElement'), textOf = get(Node, 'textContent'), typeOf = get(Node, 'nodeType'), nameOf = get(Element, 'localName'), spaceOf = get(Element, 'namespaceURI'), innerOf = get(Element, 'clientWidth')
    const closest = call(Element, 'closest'), visible = call(Element, 'checkVisibility'), boxOf = call(Element, 'getBoundingClientRect')
    const segments = new Intl.Segmenter('ja', { granularity: 'grapheme' })
    const styles = new Map()
    const styleOf = (el) => { let s = styles.get(el); if (!s) styles.set(el, s = getComputedStyle(el)); return s }
    // 文の途中の数式とその部品(部品の display は、どれもブロックの形で返る)。別の行に置く数式(display="block")は段落を分ける
    const inMath = (e) => spaceOf(e) === 'http://www.w3.org/1998/Math/MathML' && !(nameOf(e) === 'math' && /block/.test(styleOf(e).display))
    // 段落 = 字を入れている、いちばん内側のブロック。頭の1字だけを浮かせた飾りは、段落を分けない
    const blockOf = (el) => {
      for (let e = el; parentOf(e); e = parentOf(e)) {
        const s = styleOf(e)
        if (inMath(e) || /^(inline|ruby|contents)/.test(s.display) || (s.float !== 'none' && textOf(e).trim().length <= 3)) continue
        return e
      }
      return el
    }
    // 箱を持つ要素(display: contents の要素は箱が無く、checkVisibility は「見えない」と答える)
    const boxed = (el) => { while (parentOf(el) && styleOf(el).display === 'contents') el = parentOf(el); return el }
    const shown = (el) => visible(boxed(el), seen) && styleOf(el).visibility === 'visible'
    // 枠の無い字のうち、画面に出ていないもの(代わりの字・欄の中の字・閉じた答え・図の部品・大きさの無い要素の字)。頭の字の飾りになった字は、入れている要素に大きさがある。
    // object の代わりの字は画面に出ることがあり、そのときの object はふつうの行の中の要素(中の幅が 0 で、様式の幅は auto で返る)。幅の無い絵の object は、様式の幅が 0 か、枠線の分だけ(box-sizing: border-box)
    const noWidth = (s) => parseFloat(s.width) <= parseFloat(s.borderLeftWidth) + parseFloat(s.borderRightWidth) // auto なら false
    const unseen = (el) => {
      if (spaceOf(el) !== 'http://www.w3.org/1999/xhtml' || (nameOf(el) === 'object' && (innerOf(el) > 0 || noWidth(styleOf(el)))) || closest(el, 'audio, video, canvas, iframe, progress, meter, textarea, select') || (closest(el, 'details:not([open])') && !closest(el, 'summary'))) return true
      const b = boxOf(boxed(el))
      if (!(b.width > 0 || b.height > 0)) return true
      for (let e = el; e; e = parentOf(e)) if (styleOf(e).contentVisibility === 'hidden' && styleOf(e).display !== 'inline') return true
      return false
    }
    // 切り取りの枠(overflow・clip)。読み上げ用に隠した字や、はみ出て見えない字を外す。html と body のものは、窓の切り取り
    const everywhere = { left: -Infinity, top: -Infinity, right: Infinity, bottom: Infinity }, nowhere = { left: 0, top: 0, right: 0, bottom: 0 }
    const clips = new Map()
    const clipOf = (el) => {
      const path = []
      let e = el, clip = everywhere
      for (; e; e = parentOf(e)) {
        if (clips.has(e)) { clip = clips.get(e); break }
        path.push(e)
      }
      for (const e of path.reverse()) {
        const s = styleOf(e), up = parentOf(e)
        // 位置を自分で決めた箱は、位置の決まっていない親には切り取られない
        if (s.position === 'fixed') clip = everywhere
        else if (s.position === 'absolute') { let p = up; while (p && styleOf(p).position === 'static') p = parentOf(p); clip = p ? clips.get(p) : everywhere }
        else clip = up ? clips.get(up) : everywhere
        if (/^rect\(0(px)?,? 0(px)?,? 0(px)?,? 0(px)?\)/.test(s.clip) || /^inset\((50|100)%/.test(s.clipPath)) clip = nowhere
        else if (s.overflow !== 'visible' && !['html', 'body'].includes(nameOf(e)) && !/^(inline|contents)$/.test(s.display)) {
          const b = boxOf(e)
          clip = { left: Math.max(clip.left, b.left), top: Math.max(clip.top, b.top), right: Math.min(clip.right, b.right), bottom: Math.min(clip.bottom, b.bottom) }
        }
        clips.set(e, clip)
      }
      return clip
    }
    const seen = { opacityProperty: true, visibilityProperty: true }
    const lines = []
    let line = null, block = null, paragraph = -1, breaks = 0, space = '', head = '', late = false, ruby = 0, upright = 0, sideways = 0
    // 段落が丸ごと頭の字の飾りになったとき(「次。」など)は、段落の箱に置く
    const flush = () => {
      if (head) {
        const b = boxOf(block), em = parseFloat(styleOf(block).fontSize), down = styleOf(block).writingMode !== 'horizontal-tb'
        const r = { left: b.left, top: b.top, right: b.left + Math.max(down ? b.width : Math.min(b.width, em * head.length), em), bottom: b.top + Math.max(down ? Math.min(b.height, em * head.length) : b.height, em) }
        if (inside(r)) {
          const g = down ? { start: r.top, to: r.bottom, lo: r.left, hi: r.right } : { start: r.left, to: r.right, lo: r.top, hi: r.bottom }
          lines.push({ t: head, p: paragraph, down, ...g, los: [g.lo], his: [g.hi] })
          down ? upright += 1 : sideways += 1
        }
      }
      head = ''
    }
    const range = new Range()
    boxOf(get(Document, 'documentElement')(document)) // 先に組ませ、時計はそのあとから
    const end = performance.now() + limit
    const walk = Document.prototype.createTreeWalker.call(document, document, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT)
    for (let n = walk.nextNode(); n; n = walk.nextNode()) {
      if (performance.now() > end) return { late: true }
      if (typeOf(n) === Node.ELEMENT_NODE) { if (nameOf(n) === 'br') breaks += 1; continue }
      const el = parentOf(n)
      if (!el || !n.data) continue
      range.selectNodeContents(n)
      const all = range.getBoundingClientRect()
      if (!(all.width > 0 || all.height > 0)) {
        // 頭の字の飾り(::first-letter)だけになった要素は、枠が無い。次の字に付ける
        const t = n.data.trim(), own = t && t.length <= 5 && shown(el) && parseFloat(styleOf(el).fontSize) > 0 && !closest(el, 'rt, rp, rtc') && !unseen(el) ? blockOf(el) : null
        if (own && own !== block) { flush(); paragraph += 1; line = null; block = own; space = ''; breaks = 0; head = t }
        continue
      }
      if (closest(el, 'rt, rp, rtc')) { if (inside(all) && !closest(el, 'rp')) ruby += [...segments.segment(n.data.trim())].length; continue }
      if (!shown(el) || closest(el, 'defs, symbol, clipPath, mask, pattern, marker')) continue // 図の部品は、枠があっても、そのままでは画面に出ない
      const clip = clipOf(el)
      const own = blockOf(el), down = styleOf(own).writingMode !== 'horizontal-tb'
      // 改行だけで段落を分けた本: 空の行か、次の行の頭の全角の空き・かっこ・ダッシュ
      if (own !== block || breaks > 1 || (breaks === 1 && /^[ \t\r\n]*[\u3000「『（(〈《【“‘―—]/.test(n.data))) { flush(); paragraph += 1; line = null; block = own; space = '' }
      if (n.data.trim() || n.data.includes('\u3000')) breaks = 0
      if (all.right <= left || all.left >= right || all.bottom <= top || all.top >= bottom) { line = null; head = ''; continue }
      const cs = [...segments.segment(n.data)]
      const at = (k) => k < cs.length ? cs[k].index : n.data.length
      const combined = styleOf(el).textCombineUpright !== 'none' ? boxOf(el) : null // 縦中横は、字ごとの枠が無い
      const take = ({ segment: c, index }) => {
        if (late || performance.now() > end) { late = true; return }
        if (/^[\p{Cf}\p{Cc}]+$/u.test(c) && c.trim()) return // 幅の無い印
        if (!c.trim()) { space = c === '\u3000' ? c : space || ' '; return }
        range.setStart(n, index)
        range.setEnd(n, index + c.length)
        const r = combined ?? [...range.getClientRects()].find((r) => r.width > 0 && r.height > 0)
          ?? [...range.getClientRects()].find((r) => down ? r.width > 0 : r.height > 0)
        // 頭の字の飾りがあると、枠が前へずれ、終わりの字は長さが 0 か、枠が無くなる。前の字に続ける
        if (!r && line) { line.t += (space && !wide(c) ? ' ' : '') + c; space = ''; return }
        if (!r || !inside(r)) { line = null; head = ''; return }
        const x = (r.left + r.right) / 2, y = (r.top + r.bottom) / 2
        if (x < clip.left || x > clip.right || y < clip.top || y > clip.bottom) { line = null; return }
        // 行の進む向き(along)と、行の並ぶ向き(across)
        const g = down ? { from: r.top, to: r.bottom, lo: r.left, hi: r.right } : { from: r.left, to: r.right, lo: r.top, hi: r.bottom }
        const em = g.hi - g.lo
        if (line) {
          const shared = Math.min(line.hi, g.hi) - Math.max(line.lo, g.lo), step = g.from - line.to
          if (shared < Math.min(line.hi - line.lo, em) * 0.5 || step < -em * 0.5 && g.from < line.start || step > em * 4) line = null
        }
        if (!line) {
          line = { t: '', p: paragraph, down, start: g.from, to: g.to, lo: g.lo, hi: g.hi, los: [], his: [] }
          lines.push(line)
          line.t = head
          head = ''
        } else if (space && !(space === ' ' && wide(line.t.at(-1)) && wide(c))) {
          line.t += ' ' // 全角の字の間の半角の空白は、もとの文の改行などで入ったもの
        }
        space = ''
        line.t += c
        line.to = Math.max(line.to, g.to)
        line.los.push(g.lo)
        line.his.push(g.hi)
        down ? upright += 1 : sideways += 1
      }
      // 見えていない所の字は、1つずつ測らない(長い段落では、1字を測るのに、段落の長さだけかかる)
      const visit = (a, b) => {
        if (late || performance.now() > end) { late = true; return }
        range.setStart(n, at(a))
        range.setEnd(n, at(b))
        const r = range.getBoundingClientRect()
        if (r.right <= left || r.left >= right || r.bottom <= top || r.top >= bottom) { if (r.width > 0 || r.height > 0) { line = null; head = '' } else space ||= ' '; return } // 大きさの無いものは、詰められた空白
        if (b - a <= 32) { for (let k = a; k < b; k += 1) take(cs[k]); return }
        const m = (a + b) >> 1
        visit(a, m)
        visit(m, b)
      }
      visit(0, cs.length)
      if (late) return { late: true }
    }
    flush()
    return {
      vertical: upright > sideways, ruby,
      // 行の太さは、ふつうの字のもの(頭の大きい1字・上付きの字で太らせない)
      lines: lines.map((l) => { const lo = middle(l.los), hi = middle(l.his); return { t: l.t, p: l.p, b: l.down ? [lo, l.start, hi, l.to] : [l.start, lo, l.to, hi] } }),
    }
    """#
}
