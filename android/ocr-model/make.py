#!/usr/bin/env python3
"""行の読み取りのモデルを作り直す(#79)。ふだんは要らない: できたものは files/ に入れてある。

配り元(国立国会図書館 NDLOCR-Lite・CC BY 4.0)から、決めた commit のものを取り、照合し、行列の掛け算だけを 8 ビットにする。

  python3 -m venv v && v/bin/pip install onnxruntime==1.28.0 onnx==1.20.0 pyyaml==6.0.5
  v/bin/python android/ocr-model/make.py <取ってくる所(空のフォルダ)>
"""
import hashlib
import sys
import urllib.request
from pathlib import Path

COMMIT = '339d8e458774f8f63b833135df16ccae500eb04a'
BASE = f'https://raw.githubusercontent.com/ndl-lab/ndlocr-lite/{COMMIT}/src/'
SOURCES = {
    'model/parseq-ndl-24x256-30-tiny-499epoch-261124.onnx': '063ec5b3201bce79d56c3ad73b5726cf76ec6a82f42e11a89466ae683755296c',
    'config/NDLmoji.yaml': 'f6ad5a2de444b495155866af811cf1a98309dcae3225db802767ea531a2dc529',
}
FILES = Path(__file__).parent / 'files'


def main():
    work = Path(sys.argv[1])
    got = []
    for path, want in SOURCES.items():
        to = work / Path(path).name
        if not to.exists():
            urllib.request.urlretrieve(BASE + path, to)
        if hashlib.sha256(to.read_bytes()).hexdigest() != want:
            sys.exit(f'{path} が、決めたものと違う')
        got.append(to)

    import yaml
    from onnxruntime.quantization import QuantType, quantize_dynamic
    model, chars = got
    FILES.mkdir(exist_ok=True)
    quantize_dynamic(model, FILES / 'ndl-24x256-30-q8.onnx', weight_type=QuantType.QUInt8, op_types_to_quantize=['MatMul'])
    # 字の表: 答えの番号 - 1 が、この中の何字目か(0 は終わり)
    (FILES / 'ndl-chars.txt').write_text(yaml.safe_load(chars.read_text('utf-8'))['model']['charset_train'], 'utf-8', newline='')
    for f in sorted(FILES.iterdir()):
        print(hashlib.sha256(f.read_bytes()).hexdigest(), f.stat().st_size, f.name)


main()
