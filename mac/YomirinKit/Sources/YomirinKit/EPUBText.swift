// 閉じた窓(EPUBPage)で開いた章から、見えている範囲の字を取る(#75)。返す形は、撮って読んだページ(PageReader)と同じ ReadPage。
// まだ画面にはつないでいない。字は呼んだ側に返すだけ(ファイルにも記録にもサーバにも出さない)。

import CoreGraphics
import Foundation

extension EPUBPage {
  /// いま開いているページの、area(窓の左上が原点の pt。無ければ窓に見えている所)に真ん中が入る字を、行と段落にして返す。
  /// ふりがなと、見えていない字は入れない。段落の番号は、縦書きにも付ける。
  public func read(in area: CGRect? = nil) async throws -> ReadPage {
    let t0 = Date()
    let a = area ?? CGRect(origin: .zero, size: view.bounds.size)
    let out = try await run(Self.reading, ["left": Double(a.minX), "top": Double(a.minY), "right": Double(a.maxX), "bottom": Double(a.maxY)]) as? [String: Any] ?? [:]
    let lines = (out["lines"] as? [[String: Any]] ?? []).compactMap { l -> ReadLine? in
      guard let t = l["t"] as? String, let b = l["b"] as? [Double], b.count == 4 else { return nil }
      return ReadLine(text: t, box: CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]), paragraph: l["p"] as? Int)
    }
    let vertical = out["vertical"] as? Bool ?? false
    return ReadPage(vertical: vertical, lines: lines, columns: vertical ? lines.count : 0, ruby: out["ruby"] as? Int ?? 0, ms: Int(Date().timeIntervalSince(t0) * 1000))
  }

  /// 字を1つずつ、組まれた位置と一緒に拾い、行にまとめる。
  /// document の関数は、名前を付けた要素(name="createTreeWalker" など)で隠されることがあるので、元の形から呼ぶ。
  private static let reading = #"""
    const inside = (r) => { const x = (r.left + r.right) / 2, y = (r.top + r.bottom) / 2; return x >= left && x < right && y >= top && y < bottom }
    const wide = (c) => c.codePointAt(0) >= 0x2e80
    const middle = (xs) => xs.sort((a, b) => a - b)[xs.length >> 1]
    const segments = new Intl.Segmenter('ja', { granularity: 'grapheme' })
    const styles = new Map()
    const styleOf = (el) => { let s = styles.get(el); if (!s) styles.set(el, s = getComputedStyle(el)); return s }
    // 段落 = 字を入れている、いちばん内側のブロック。頭の1字だけを浮かせた飾りは、段落を分けない
    const blockOf = (el) => {
      for (let e = el; e.parentElement; e = e.parentElement) {
        const s = styleOf(e)
        if (/^(inline|ruby|contents)/.test(s.display) || (s.float !== 'none' && e.textContent.trim().length <= 3)) continue
        return e
      }
      return el
    }
    const lines = []
    let line = null, block = null, paragraph = -1, breaks = 0, space = '', ruby = 0, upright = 0, sideways = 0
    const range = new Range()
    const walk = Document.prototype.createTreeWalker.call(document, document, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT)
    for (let n = walk.nextNode(); n; n = walk.nextNode()) {
      if (n.nodeType === Node.ELEMENT_NODE) { if (n.localName === 'br') breaks += 1; continue }
      const el = n.parentElement
      if (!el || !n.data) continue
      range.selectNodeContents(n)
      const all = range.getBoundingClientRect()
      if (!(all.width > 0 || all.height > 0)) continue
      if (el.closest('rt, rp, rtc')) { if (inside(all) && !el.closest('rp')) ruby += [...segments.segment(n.data.trim())].length; continue }
      if (!el.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue
      const own = blockOf(el), down = styleOf(own).writingMode !== 'horizontal-tb'
      // 改行だけで段落を分けた本: 空の行か、次の行の頭の全角の空き・かぎかっこ
      if (own !== block || breaks > 1 || (breaks === 1 && /^[ \t\r\n]*[\u3000「『]/.test(n.data))) { paragraph += 1; line = null; block = own; space = '' }
      if (n.data.trim() || n.data.includes('\u3000')) breaks = 0
      if (all.right <= left || all.left >= right || all.bottom <= top || all.top >= bottom) { line = null; continue }
      const cs = [...segments.segment(n.data)]
      const at = (k) => k < cs.length ? cs[k].index : n.data.length
      const combined = styleOf(el).textCombineUpright !== 'none' ? el.getBoundingClientRect() : null // 縦中横は、字ごとの枠が無い
      const take = ({ segment: c, index }) => {
        if (!c.trim()) { space = c === '\u3000' ? c : space || ' '; return }
        range.setStart(n, index)
        range.setEnd(n, index + c.length)
        const r = combined ?? [...range.getClientRects()].find((r) => r.width > 0 && r.height > 0)
        if (!r || !inside(r)) { line = null; return }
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
        range.setStart(n, at(a))
        range.setEnd(n, at(b))
        const r = range.getBoundingClientRect()
        if (r.right <= left || r.left >= right || r.bottom <= top || r.top >= bottom) { if (r.width > 0 || r.height > 0) line = null; else space ||= ' '; return } // 大きさの無いものは、詰められた空白
        if (b - a <= 32) { for (let k = a; k < b; k += 1) take(cs[k]); return }
        const m = (a + b) >> 1
        visit(a, m)
        visit(m, b)
      }
      visit(0, cs.length)
    }
    return {
      vertical: upright > sideways, ruby,
      // 行の太さは、ふつうの字のもの(頭の大きい1字・上付きの字で太らせない)
      lines: lines.map((l) => { const lo = middle(l.los), hi = middle(l.his); return { t: l.t, p: l.p, b: l.down ? [lo, l.start, hi, l.to] : [l.start, lo, l.to, hi] } }),
    }
    """#
}
