"""bench.py の列の見つけ方のテスト。四角を並べた作りものの画像で、Vision も字体も使わない。

    python3 tools/ocr-bench/test_columns.py

列は幅 30・間隔 50(px)。正解は、列の範囲と、塗ってよい山(ふりがな)。
"""

import unittest

import numpy as np
from PIL import Image

import bench

LONG = [(x, x + 30) for x in range(300, 601, 50)]  # 7本。左隣の升の中心は 265、その隣は 215
TOP, LONG_END, SHORT_END = 40, 360, 70


def page(long, thin=(), dark=True, width=700):
    """long は下まで続く列、thin は上だけの山(短い列・破片・ふりがな)"""
    g = np.zeros((400, width), dtype=np.uint8)
    for a, b in long:
        g[TOP:LONG_END, a:b] = 255
    for a, b in thin:
        g[TOP:SHORT_END, a:b] = 255
    return Image.fromarray(g if dark else 255 - g)


class Columns(unittest.TestCase):
    def check(self, long, parts, ruby, short):
        """parts: 短い列の字か破片 / ruby: ふりがな / short: 見つかるはずの短い列。暗い背景と白い背景で同じ"""
        for dark in (True, False):
            with self.subTest(dark=dark):
                img = page(long, [*parts, *ruby], dark)
                cols, painted, _, _ = bench.columns(img)
                self.assertEqual(cols, sorted([*long, *short]))
                self.assertEqual(painted, sorted(ruby))
                # 塗った画像: ふりがなだけが消え、本文は1画素も欠けない
                masked = np.asarray(bench.mask_ruby(img, painted).convert('L'))
                np.testing.assert_array_equal(masked, np.asarray(page(long, parts, dark)))

    def test_near_ruby(self):
        self.check(LONG, [], [(531, 540)], [])

    def test_one_char(self):
        self.check(LONG, [(258, 272)], [], [(258, 272)])

    def test_one_char_in_pieces(self):
        self.check(LONG, [(251, 256), (262, 268), (274, 278)], [], [(251, 278)])

    def test_one_char_in_pieces_with_wide_gap(self):
        self.check(LONG, [(251, 256), (272, 278)], [], [(251, 278)])

    def test_consecutive_short_columns(self):
        self.check(LONG, [(255, 275), (205, 211), (218, 225), (158, 172)], [], [(255, 275), (205, 225), (158, 172)])

    def test_consecutive_short_columns_with_ruby(self):
        # 2本目から先のふりがなは、太い列からは遠い
        self.check(LONG, [(255, 275), (205, 211), (218, 225)], [(282, 290), (232, 241)], [(255, 275), (205, 225)])

    def test_ruby_does_not_join_short_columns(self):
        # ふりがなが割れて隣の短い列との間を埋めても、2本をつながない
        self.check(LONG, [(253, 277), (203, 227)], [(234, 240), (243, 249)], [(253, 277), (203, 227)])

    def test_stroke_inside_long_column_is_not_ruby(self):
        # 太い列から少し離れた画(「」の縦棒など)。列の数は変えず、塗らない
        self.check([*LONG[:-1], (606, 630)], [(600, 603)], [], [])

    def test_far_speck_is_ignored(self):
        self.check(LONG, [(20, 24)], [], [])

    def test_speck_beside_short_column_does_not_widen_it(self):
        self.check(LONG, [(251, 256), (262, 268), (274, 278)], [(240, 244)], [(251, 278)])

    def test_short_column_across_the_gutter(self):
        # 見開きの綴じ目で、間隔の整数倍からずれた短い列
        left = [(x, x + 30) for x in range(20, 121, 50)]
        self.check([*left, *LONG], [(228, 234), (240, 248)], [], [(228, 248)])

    def test_single_long_column(self):
        # 列の間隔が分からないページでも、すぐ脇のふりがなは塗る
        self.check([(300, 330)], [], [(333, 339)], [])

    def test_too_thin_column_is_not_painted(self):
        # 「し」だけのような細い列。いまは列として見つけられないが、それは正解ではないので決めない。塗らないことだけを確かめる
        for dark in (True, False):
            with self.subTest(dark=dark):
                self.assertEqual(bench.columns(page(LONG, [(261, 269)], dark))[1], [])

    def test_reading_order(self):
        # 読んだ行の順がばらばらでも、右から左・上から下。同じ行は1度だけ
        img = page(LONG[-2:] + LONG[:2], [(255, 275), (205, 211), (218, 225), (232, 241)])
        cols, _, med, _ = bench.columns(img)
        H, W = img.height, img.width
        seen = [(215, 50, 'え'), (615, 200, 'い'), (265, 50, 'う'), (615, 50, 'あ')]
        lines = [{'t': t, 'x': (x - 10) / W, 'y': y / H, 'w': 20 / W, 'h': 60 / H} for x, y, t in seen]
        got = bench.assign(lines, cols, W, H, med)
        self.assertEqual(bench.page_text(got, cols), 'あい\nう\nえ')
        self.assertEqual(got[-1], [])


if __name__ == '__main__':
    unittest.main()
