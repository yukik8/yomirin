// 本文を行とページに割る。全角の字は幅がそろうので、字の幅で行を切れば、1行が1つの要素になる
// (なぞる位置と、推定の帯を行に置ける)。半角(英数字・記号)は全角の半分の幅に数える。章はページの頭から始める。

// 行の頭に来てはいけない字は、前の行にぶら下げる(2字まで)
const HANG = /[、。，．」』）〕】〉》！？,.!?;:)\]]/;
const OPEN = /^[「『（〔【〈《―…]/;
const HALF = /[ -~｡-ﾟ]/;
const WORD = /[A-Za-z0-9]/;

// 字の幅(全角 1・半角 0.5)
export function widthOf(s) {
  let w = 0;
  for (const c of s) w += HALF.test(c) ? 0.5 : 1;
  return w;
}

export function linesOf(paras, perLine, { indent = true } = {}) {
  const out = [];
  paras.forEach((raw, para) => {
    const shift = indent && raw && !OPEN.test(raw) ? 1 : 0;
    const cs = [...(shift ? `　${raw}` : raw)];
    if (!cs.length) {
      out.push({ text: '', para, at: 0 });
      return;
    }
    let i = 0;
    while (i < cs.length) {
      let j = i;
      let w = 0;
      while (j < cs.length && w + widthOf(cs[j]) <= perLine) w += widthOf(cs[j++]);
      if (j === i) j = i + 1;
      // 英単語の途中で切らない(行の後ろ半分に空白があれば、そこで切る)
      if (j < cs.length && WORD.test(cs[j]) && WORD.test(cs[j - 1])) {
        let k = j;
        while (k > i && cs[k - 1] !== ' ') k -= 1;
        if (k > i && widthOf(cs.slice(i, k).join('')) >= perLine / 2) j = k;
      }
      for (let k = 0; k < 2 && j < cs.length && HANG.test(cs[j]); k += 1) j += 1;
      out.push({ text: cs.slice(i, j).join(''), para, at: Math.max(0, i - shift) });
      i = j;
    }
  });
  return out;
}

// 貼り付けた文章を本にする。空でない行が1つの段落。行頭の空白と、見出しの # は取る
export function bookOfText(text, title = '') {
  const paras = String(text ?? '')
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((l) => l.replace(/\t/g, ' ').trim().replace(/^#{1,6}\s+/, ''))
    .filter(Boolean);
  const name = (title || paras[0] || '').slice(0, 24);
  return { id: 'mine', title: name || '自分の文章', author: '', chapters: [{ title: '', paras }] };
}

// book = { chapters: [{ title, paras }] } → ページ(行の並び)。各行に章・段落・段落の中の位置を持たせる
export function paginate(book, perLine, perPage) {
  const pages = [];
  book.chapters.forEach((ch, chapter) => {
    const lines = [];
    if (ch.title) lines.push({ text: ch.title, title: true, para: -1, at: 0 }, { text: '', para: -1, at: 0 });
    lines.push(...linesOf(ch.paras, perLine));
    for (let i = 0; i < lines.length; i += perPage) {
      pages.push(lines.slice(i, i + perPage).map((l) => ({ ...l, chapter })));
    }
  });
  return pages;
}

// 組み直したあと、同じ所(章・段落・位置)を含むページを探す
export function pageOfPlace(pages, place) {
  if (!place) return 0;
  const key = (l) => [l.chapter, l.para, l.at];
  const before = (a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
  let found = 0;
  pages.forEach((p, i) => {
    const first = p.find((l) => l.para >= 0) ?? p[0];
    if (first && before(key(first), [place.chapter, place.para, place.at]) <= 0) found = i;
  });
  return found;
}
