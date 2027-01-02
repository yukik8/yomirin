"""OCR の比べ(#68): 読書アプリの画面を撮った画像から、縦書きの本文をどれだけ読めるかを測る。

    python3 tools/ocr-bench/bench.py --gt work/470_15407.html --mask-ruby IMG...

1. 列を見つける: 画像の明るさを縦の筋ごとに数え、山を列にする(細い山はふりがな)
2. Vision の文書読み取り(read.swift)でページ全体を読む
3. 列のうち、読んだ行が無いもの(読み落とし)を切り出して読み直す
4. 列の順(右から左・上から下)に並べ、正解(青空文庫の本文)と突き合わせて字の誤り率を出す。
   正解のうちそのページに当たる範囲は、読み直し後の本文で決め、ほかの読み方もその範囲と比べる

--mask-ruby は、読む前にふりがなの細い山を背景色で塗りつぶす。
画像・読んだ本文・塗った画像は --work(既定 tools/ocr-bench/work/・git に入れない)にだけ置く。
表には数だけを出す。
"""

import argparse
import html
import json
import re
import statistics
import subprocess
import sys
import unicodedata
from pathlib import Path

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
BODY = (0.07, 0.93)  # 本文を探す上下の範囲(割合)。上の書名・下のページ番号を外す
BRIGHT = 110  # 字の画素とみなす明るさ(暗い背景。白い背景は反転してから)
MIN_PIXELS = 3  # 縦の筋に字の画素がこれより多ければ、字のある筋
SURE_MIN = 0.7  # 列の幅の中央値に対して、これより太い山は列
COL_MAX = 1.8  # これ以上の幅の山は挿絵など(列にしない)
SHORT_MIN = 0.4  # 細い山のうち、これ以上の幅にまとまるものは短い列(字が少なく山が細る)
CELL = 0.6  # 升(列の中心から左右)の幅。列の幅の中央値に対して。この中の細い山はその列の字
RUBY_SIDE = 0.8  # ふりがなが収まる、列の右脇の幅。列の幅の中央値に対して(ふりがなは字の半分の大きさで、列との隙間は 0.1 ほど)
STUCK = 0.7  # 列との隙間が、列どうしの隙間のこれ未満なら、右脇に貼りついている
JOIN = 0.3  # 升に入らない細い山どうしを、1つの短い列の破片とみなす間。列の幅の中央値に対して


# ---- 列 ----

def gray(img):
    """明るいほど字。白い背景は反転する"""
    g = np.asarray(img.convert('L'), dtype=np.float32)
    return 255 - g if np.median(g) > 128 else g


def bands(g):
    H, W = g.shape
    body = g[int(H * BODY[0]):int(H * BODY[1]), :]
    on = (body > BRIGHT).sum(axis=0) > MIN_PIXELS
    out, x = [], 0
    while x < W:
        if on[x]:
            s = x
            while x < W and on[x]:
                x += 1
            out.append((s, x))
        x += 1
    return out


def columns(img):
    """本文の列(左右の画素の範囲)・ふりがなの山・列の幅の中央値・列の間隔

    太い山は列。細い山は、字の少ない短い列か、ふりがなか、短い列の字が割れた破片。幅だけでは分けられないので位置で分ける。
    ふりがなは、いつも自分の列の右脇(RUBY_SIDE)にある。短い列は、太い列から列の間隔の整数倍の所(升・CELL)にある:
    - 太い列の升の中は、その列の字の一部。何もしない(塗らない)
    - 太い列の右脇に貼りついた山(STUCK)と、その続きは、ふりがな。行間が狭いと、ふりがなが隣の升に入るので、升より先に見る
    - 隣から先の升の中は、短い列の字か破片。升ごとにまとめ、まとめた幅がある程度あれば短い列、それより細ければ捨てる(塗らない)
    - 升の外で、太い列か見つけた短い列の右脇に収まるものは、ふりがな
    - 残りの山(見開きの綴じ目で間隔がずれた・太い列が1本で間隔が分からない、など)は、近いものどうしをまとめ、幅で短い列か捨てるかを決める
    """
    bs = bands(gray(img))
    widths = [b - a for a, b in bs if b - a > 10]
    if not widths:
        return [], [], 0.0, 0.0
    med = float(np.median(widths))
    sure = [(a, b) for a, b in bs if med * SURE_MIN < b - a < med * COL_MAX]
    centers = sorted((a + b) / 2 for a, b in sure)
    pitch = float(np.median(np.diff(centers))) if len(centers) > 1 else med

    def beside(col, b):
        return col[1] <= b[0] and b[1] <= col[1] + med * RUBY_SIDE

    stuck = set()  # 太い列の右脇に貼りついた山と、その続き
    for s in sure:
        side = [b for b in bs if beside(s, b)]
        if side and min(b[0] for b in side) - s[1] < (pitch - med) * STUCK:
            stuck.update(side)
    cols, ruby, cells, rest = list(sure), [], [], []
    for a, b in bs:
        if b - a > med * SURE_MIN:
            continue
        c = (a + b) / 2
        near = min(centers, key=lambda s: abs(c - s), default=float('inf'))
        k = round((c - near) / pitch) if len(centers) > 1 else 0
        if (k or c < near) and (a, b) in stuck:  # 左の列に貼りついた続きは、右の列の升に入っていてもふりがな
            ruby.append((a, b))
        elif abs(c - near - k * pitch) < med * CELL:
            if k:
                cells.append((near + k * pitch, a, b))
        elif any(beside(s, (a, b)) for s in sure):
            ruby.append((a, b))
        else:
            rest.append((a, b))

    def is_short(a, b):
        return med * SHORT_MIN <= b - a < med * COL_MAX

    groups = []  # 升ごと: (升の中心, 山)
    for slot, a, b in sorted(cells):
        if groups and slot - groups[-1][0] < pitch / 2:
            groups[-1][1].append((a, b))
        else:
            groups.append((slot, [(a, b)]))
    short, loose = [], []  # 升で見つけた短い列 / 升だけでは短い列にならなかった山
    for _, parts in groups:
        a, b = min(p[0] for p in parts), max(p[1] for p in parts)
        if is_short(a, b):
            short.append((a, b))
        else:
            loose += parts
    cols += short
    for b in rest:
        (ruby if any(beside(s, b) for s in short) else loose).append(b)

    merged = []
    for a, b in sorted(loose):
        if merged and a - merged[-1][1] < med * JOIN:
            merged[-1] = (merged[-1][0], b)
        else:
            merged.append((a, b))
    cols += [(a, b) for a, b in merged if is_short(a, b)]
    return sorted(cols), sorted(ruby), med, pitch


def mask_ruby(img, ruby):
    """ふりがなの山を背景色で塗りつぶした画像"""
    rgb = np.asarray(img.convert('RGB')).copy()
    H, W, _ = rgb.shape
    y0, y1 = int(H * BODY[0]), int(H * BODY[1])
    bg = np.median(rgb[y0:y1].reshape(-1, 3), axis=0).astype(np.uint8)
    for a, b in ruby:
        rgb[y0:y1, max(0, a - 1):min(W, b + 1)] = bg
    return Image.fromarray(rgb)


# ---- 読む ----

def build_reader(work):
    exe = work / 'read'
    src = HERE / 'read.swift'
    if not exe.exists() or exe.stat().st_mtime < src.stat().st_mtime:
        arch = subprocess.run(['uname', '-m'], capture_output=True, text=True, check=True).stdout.strip()
        subprocess.run(['swiftc', '-O', '-parse-as-library', '-target', f'{arch}-apple-macos26.0',
                        str(src), '-o', str(exe)], check=True)
    return exe


def read(exe, jobs):
    p = subprocess.run([str(exe)], input=json.dumps(jobs).encode(), capture_output=True)
    if p.returncode:
        sys.exit(p.stderr.decode())
    return json.loads(p.stdout)


def assign(lines, cols, W, H, med):
    """縦長で本文の範囲にある行を、中心が入る列に振り分ける"""
    pad = 0.25 * med
    got = {i: [] for i in range(len(cols))}
    got[-1] = []  # どの列にも入らなかった縦長の行(列の見落とし)
    for l in lines:
        if l['h'] * H <= l['w'] * W:
            continue  # 横長(書名・ページ番号)
        if not (BODY[0] - 0.03 < l['y'] + l['h'] / 2 < BODY[1] + 0.03):
            continue
        cx = (l['x'] + l['w'] / 2) * W
        for i, (a, b) in enumerate(cols):
            if a - pad <= cx <= b + pad:
                got[i].append(l)
                break
        else:
            got[-1].append(l)
    return got


def page_text(got, cols):
    order = sorted(range(len(cols)), key=lambda i: -cols[i][0])  # 右から左
    return '\n'.join(''.join(l['t'] for l in sorted(got[i], key=lambda l: l['y'])) for i in order if got[i])


# ---- 正解と突き合わせる ----

def load_gt(path):
    """青空文庫の XHTML(Shift_JIS)か、青空文庫の書式のテキスト。ふりがな・注記を除いた本文"""
    raw = Path(path).read_bytes()
    if Path(path).suffix.lower() in ('.html', '.htm', '.xhtml'):
        t = raw.decode('cp932', errors='replace')
        m = re.search(r'<div class="main_text">(.*?)<div class="bibliographical_information">', t, re.S)
        t = m.group(1) if m else t
        t = re.sub(r'<rp>.*?</rp>|<rt>.*?</rt>|<span class="notes">.*?</span>', '', t, flags=re.S)
        t = re.sub(r'<img[^>]*alt="([^"]*)"[^>]*>', r'\1', t)
        t = re.sub(r'<br\s*/?>', '\n', t)
        return html.unescape(re.sub(r'<[^>]+>', '', t))
    try:
        t = raw.decode('utf-8')
    except UnicodeDecodeError:
        t = raw.decode('cp932', errors='replace')
    return re.sub(r'《.*?》|［＃.*?］|｜', '', t)


def norm(s):
    """字の誤り率を数える前の正規化: NFKC・空白を除く・三点リーダと中黒(読み方が揺れる)を除く"""
    s = unicodedata.normalize('NFKC', s)
    s = re.sub(r'\s', '', s)
    return re.sub(r'[…‥・.·]', '', s)


def semiglobal(o, g, free_start=True):
    """o 全体を g の一部と合わせる最小の編集数と、合わせた終わりの位置(g の前後は数えない)"""
    m = len(g)
    ga = np.frombuffer(g.encode('utf-32-le'), dtype=np.uint32)
    ar = np.arange(m + 1, dtype=np.int32)
    prev = np.zeros(m + 1, dtype=np.int32) if free_start else ar.copy()
    for ch in o:
        cost = (ga != ord(ch)).astype(np.int32)
        tmp = np.empty(m + 1, dtype=np.int32)
        tmp[0] = prev[0] + 1
        tmp[1:] = np.minimum(prev[:-1] + cost, prev[1:] + 1)
        prev = np.minimum.accumulate(tmp - ar) + ar  # 同じ行の中の挿入
    j = int(np.argmin(prev))
    return int(prev[j]), j


def ref_span(text, gt):
    """正解のうち、このページに当たる範囲(読んだ本文といちばん合う所)"""
    t = norm(text)
    if not t:
        return None
    _, end = semiglobal(t, gt)
    _, n = semiglobal(t[::-1], gt[:end][::-1], free_start=False)
    return gt[end - n:end]


def errors(text, ref):
    """(編集数, 正解の字数)。ref 全体と合わせる(読み落としも数える)"""
    t = norm(text)
    if not t:
        return len(ref), len(ref)
    m = len(ref)
    ga = np.frombuffer(ref.encode('utf-32-le'), dtype=np.uint32)
    ar = np.arange(m + 1, dtype=np.int32)
    prev = ar.copy()
    for ch in t:
        cost = (ga != ord(ch)).astype(np.int32)
        tmp = np.empty(m + 1, dtype=np.int32)
        tmp[0] = prev[0] + 1
        tmp[1:] = np.minimum(prev[:-1] + cost, prev[1:] + 1)
        prev = np.minimum.accumulate(tmp - ar) + ar
    return int(prev[m]), m


# ---- 本体 ----

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('images', nargs='+')
    ap.add_argument('--gt', help='正解: 青空文庫の XHTML かテキスト。無ければ列と時間だけ')
    ap.add_argument('--mask-ruby', action='store_true', help='読む前にふりがなの山を塗りつぶす')
    ap.add_argument('--live', action='store_true', help='Live Text でも読む')
    ap.add_argument('--legacy', action='store_true', help='Vision の文字認識(VNRecognizeTextRequest)でも読む')
    ap.add_argument('--drop', default=r'ページ中の|^\d+%?$',
                    help='Live Text と文字認識の本文から除く行(正規表現)。書名などを足す')
    ap.add_argument('--work', default=str(HERE / 'work'))
    a = ap.parse_args()

    work = Path(a.work)
    (work / 'masked').mkdir(parents=True, exist_ok=True)
    (work / 'text').mkdir(parents=True, exist_ok=True)
    exe = build_reader(work)
    gt = norm(load_gt(a.gt)) if a.gt else None
    drop = re.compile(a.drop)

    pages = []
    for p in a.images:
        img = Image.open(p)
        cols, ruby, med, pitch = columns(img)
        src = p
        if a.mask_ruby:
            src = str(work / 'masked' / (Path(p).stem + '.png'))
            mask_ruby(img, ruby).save(src)
        pages.append({'path': p, 'src': src, 'W': img.width, 'H': img.height,
                      'cols': cols, 'ruby': len(ruby), 'med': med, 'pitch': pitch})

    jobs = [{'path': pg['src'], 'crop': None, 'live': a.live, 'legacy': a.legacy} for pg in pages]
    first = read(exe, jobs[:1] + jobs)[1:]  # 最初の1枚は準備(時間を数えない)

    rows = []
    for pg, r in zip(pages, first):
        W, H, cols, med, pitch = pg['W'], pg['H'], pg['cols'], pg['med'], pg['pitch']
        got = assign(r['lines'], cols, W, H, med)
        text1 = page_text(got, cols)
        missed = sorted((i for i, v in got.items() if i >= 0 and not v), key=lambda i: cols[i][0])
        groups = []
        for i in missed:
            if groups and cols[i][0] - cols[groups[-1][-1]][1] < pitch * 1.6:
                groups[-1].append(i)
            else:
                groups.append([i])
        jobs = [{'path': pg['src'], 'live': False, 'legacy': False,
                 'crop': [max(0, (cols[g[0]][0] - pitch / 2) / W), BODY[0] - 0.02,
                          min(1, (cols[g[-1]][1] + pitch / 2) / W), BODY[1] + 0.02]} for g in groups]
        re_ms, recovered = 0, 0
        for rr in read(exe, jobs) if jobs else []:
            re_ms += rr['ms']
            g2 = assign(rr['lines'], cols, W, H, med)
            for i in missed:
                if g2[i] and not got[i]:
                    got[i] = g2[i]
                    recovered += 1
        text2 = page_text(got, cols)
        offs = [abs((l['x'] + l['w'] / 2) * W - (cols[i][0] + cols[i][1]) / 2) / pitch
                for i, ls in got.items() if i >= 0 for l in ls]
        name = Path(pg['path']).stem
        (work / 'text' / f'{name}.txt').write_text(text2, encoding='utf-8')
        row = {'image': name, 'cols': len(cols), 'ruby': pg['ruby'], 'stray': len(got[-1]),
               'read1': len(cols) - len(missed),
               'recovered': recovered, 'ms': r['ms'], 're_ms': re_ms,
               'max_offset': round(max(offs), 2) if offs else None}
        ref = ref_span(text2, gt) if gt else None
        if ref:
            row['err1'] = errors(text1, ref)
            row['err'] = errors(text2, ref)
        for k in ('live', 'legacy'):
            if r.get(k) is not None:
                t = '\n'.join(l for l in r[k].split('\n') if not drop.search(l.strip()))
                row[f'{k}_ms'] = r[f'{k}Ms']
                row[f'{k}_chars'] = len(norm(t))
                if ref:
                    row[f'{k}_err'] = errors(t, ref)
        rows.append(row)

    (work / 'result.json').write_text(json.dumps(rows, ensure_ascii=False, indent=1), encoding='utf-8')
    report(rows, a)


def pct(e):
    return '—' if not e else f'{e[0] / max(1, e[1]) * 100:.2f}%'


def total(rows, key):
    es = [r[key] for r in rows if r.get(key)]
    if not es:
        return '—'
    e, ref = sum(x[0] for x in es), sum(x[1] for x in es)
    med = statistics.median(x[0] / max(1, x[1]) for x in es) * 100
    return f'{e / ref * 100:.2f}%({ref}字中{e}字・ページの中央値 {med:.2f}%)'


def report(rows, a):
    head = ['画像', '列', 'ふりがなの山', '列に入らない行', '1回目で読めた列', '読み直しで戻った列', '秒', '読み直しの秒', '位置のずれ(列の間隔比)']
    if a.gt:
        head += ['誤り率(1回目)', '誤り率(読み直し後)']
    for k, label in (('live', 'Live Text'), ('legacy', '文字認識')):
        if getattr(a, k):
            head += [f'{label} 秒', f'{label} 字数'] + ([f'{label} 誤り率'] if a.gt else [])
    print('| ' + ' | '.join(head) + ' |')
    print('|' + '---|' * len(head))
    for r in rows:
        cells = [r['image'], r['cols'], r['ruby'], r['stray'], r['read1'], r['recovered'],
                 f"{r['ms'] / 1000:.2f}", f"{r['re_ms'] / 1000:.2f}", r['max_offset']]
        if a.gt:
            cells += [pct(r['err1']), pct(r['err'])]
        for k in ('live', 'legacy'):
            if getattr(a, k):
                cells += [f"{r[f'{k}_ms'] / 1000:.2f}", r[f'{k}_chars']] + ([pct(r.get(f'{k}_err'))] if a.gt else [])
        print('| ' + ' | '.join(str(c) for c in cells) + ' |')
    print()
    full1 = sum(1 for r in rows if r['read1'] == r['cols'])
    full2 = sum(1 for r in rows if r['read1'] + r['recovered'] == r['cols'])
    print(f'- 全部の列を読めたページ: 1回目 {full1}/{len(rows)}・読み直し後 {full2}/{len(rows)}')
    print(f"- 1ページの秒(中央値): {statistics.median(r['ms'] for r in rows) / 1000:.2f}")
    if a.gt:
        print(f'- 誤り率(読み直し後・合計): {total(rows, "err")}')
        for k, label in (('live', 'Live Text'), ('legacy', '文字認識')):
            if getattr(a, k):
                print(f'- {label} の誤り率(合計): {total(rows, f"{k}_err")}')


if __name__ == '__main__':
    main()
