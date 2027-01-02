# 本文の字を読むモデル(#79)

Android アプリが、撮った本文を端末の中で読むためのモデル。**いまは開発版の測る画面だけに入る。出す版には入れない。**

| ファイル | 中身 | SHA-256 |
|---|---|---|
| `files/ndl-24x256-30-q8.onnx`(23MB) | 縦の字が1列に並んだ絵を、字にする | `93b8273b7ca722344d6aa6d20feb4907df4c3024b52c7d0815a78b8b68efcc78` |
| `files/ndl-chars.txt` | 答えの番号と字の表(7141 字) | `ef8c2b4f80023c4d2e9dc1aac56d45a72834dddcb28877cc7ea80e20a0a373e6` |
| `files/NOTICE.txt` | アプリの中に出す、出どころと許諾 | |

- **出どころ:** 国立国会図書館 [NDLOCR-Lite](https://github.com/ndl-lab/ndlocr-lite) の `parseq-ndl-24x256-30`。[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/deed.ja)
- **変えた所:** 行列の掛け算の重みを 8 ビットにした(37MB → 23MB)。字の表を別のファイルに取り出した
- **作り直し方:** `make.py`。配り元の commit と SHA-256 を決めてあり、同じ版の道具なら同じファイルができる。ふだんは要らない
- **入れ替えるとき:** git の履歴に 23MB ずつ残る。替えるのは、要ると分かったときだけにする。上の SHA-256 と `PageReaderTest.kt` の値も直す
- 選んだ理由と数字は [#79](https://github.com/yukik8/yomirin/issues/79)
