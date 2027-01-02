// Mac の文字認識(Vision)は、同時にいくつも走らせるとプロセスごと落ちることがある。必ず1つの口(TextRecognition)を通す。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';

const root = new URL('../../mac/', import.meta.url);

test('Vision を使う所は、どれも TextRecognition の口から走らせる', () => {
  const files = readdirSync(root, { recursive: true }).filter((f) => f.endsWith('.swift') && !/(^|\/)(\.build|build)\//.test(f));
  let seen = 0;
  for (const f of files) {
    const s = readFileSync(new URL(f.split('/').map(encodeURIComponent).join('/'), root), 'utf8');
    if (!/^import Vision/m.test(s)) continue;
    for (const line of s.split('\n').filter((l) => /\.perform\(/.test(l))) {
      seen += 1;
      assert.match(line, /TextRecognition\.shared\.run \{ \[\w+\] in try await \w+\.perform\(on: /, `${f}: ${line.trim()}`);
    }
  }
  assert.ok(seen >= 2, `Vision を呼ぶ所が見つからない(${seen})`);
});
