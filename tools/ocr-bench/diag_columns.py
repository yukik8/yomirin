"""bench.py が短い列をふりがなと間違えて塗る形を、作りものの画像で数える診断。Vision も字体も使わない。

    python3 tools/ocr-bench/diag_columns.py
    python3 tools/ocr-bench/diag_columns.py --bench 別の版の/bench.py

テストではない(test_columns.py にも CI にも入れない)。塗られた短い列が1つでもあれば 1 で終わる。いまは残っているので 1 になる。
数は「難しい形を並べたうちのいくつか」で、実際の本で起きる割合ではない。列は幅 30・間隔 50(px)。
"""

import argparse
import importlib.util
import sys
from pathlib import Path

from test_columns import LONG, page


def load(path):
    spec = importlib.util.spec_from_file_location('bench_under_test', path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def overlaps(a, b):
    return a[0] < b[1] and b[0] < a[1]


def offsets():
    """ずれ: 短い列(幅 w)と右脇のふりがな(幅 rw)を、太い列の左隣の升の中心(265)から左へ o だけずらす。3 × 3 × 26 = 234 条件"""
    for w in (14, 18, 20):
        for rw in (10, 12, 14):
            for o in range(0, 51, 2):
                c = 265 - o
                yield f'短い列の幅 {w}・ふりがなの幅 {rw}', o, LONG, [(c - w // 2, c - w // 2 + w)], [(c + 16, c + 16 + rw)]


def layouts():
    """並び: L 太い列 / s 短い列(幅 18)/ _ 空行。ずれもふりがなも無い"""
    for name in ('LLLLsLLL', 'LssLssL', 'LsssssL', 'LsLsLsL', 'LLssLLssL', 'LsLLsLLsL', 'L_L_LsL', 'L__LsL__L'):
        at = [(k, 60 + 50 * i) for i, k in enumerate(name)]
        yield name, None, [(x, x + 30) for k, x in at if k == 'L'], [(x + 6, x + 24) for k, x in at if k == 's'], []


def run(bench, title, cases):
    n = bad = short_n = short_bad = missed = left = 0
    where = {}
    for name, o, long, short, ruby in cases:
        cols, painted, _, _ = bench.columns(page(long, [*short, *ruby], width=800))
        hit = sum(any(overlaps(s, p) for p in painted) for s in short)
        n += 1
        bad += hit > 0
        short_n += len(short)
        short_bad += hit
        missed += sum(not any(overlaps(s, c) for c in cols) for s in short)
        left += sum(not any(p[0] <= r[0] and r[1] <= p[1] for p in painted) for r in ruby)
        if hit:
            where.setdefault(name, []).append(o)
    print(f'{title}: {n} 条件のうち、短い列を塗った条件 {bad}(短い列 {short_n} 本のうち、塗った {short_bad}・列にならなかった {missed})・残ったふりがな {left}')
    for name, os in where.items():
        print(f'  塗った: {name}' + (f'・ずれ {min(os)}〜{max(os)}px の {len(os)} 条件' if os[0] is not None else ''))
    return bad


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description='短い列をふりがなと間違えて塗る形を数える')
    ap.add_argument('--bench', type=Path, default=Path(__file__).resolve().parent / 'bench.py')
    target = load(ap.parse_args().bench)
    sys.exit(1 if run(target, 'ずれ', offsets()) + run(target, '並び', layouts()) else 0)
