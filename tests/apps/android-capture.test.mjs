// Android アプリで画面を撮る所は ScreenCapture.kt だけで、絵も、読んだものも、外へ出さない(不変条件 2・約束 11・#79)。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';

const root = new URL('../../android/', import.meta.url);
const kotlin = ['app/src/main/kotlin/yomirin/app/', 'shell/src/main/kotlin/yomirin/shell/'].flatMap((d) =>
  readdirSync(new URL(d, root)).filter((f) => f.endsWith('.kt')).map((f) => [f, readFileSync(new URL(d + f, root), 'utf8').replace(/\/\/.*$/gm, '').replace(/\/\*[\s\S]*?\*\//g, '')]),
);
const users = (re) => kotlin.filter(([, s]) => re.test(s)).map(([f]) => f).sort();

test('画面の絵を受け取るのは ScreenCapture.kt だけ。許しに触るのは、もらう画面と渡すサービスだけ', () => {
  assert.ok(kotlin.length > 20);
  assert.deepEqual(users(/createVirtualDisplay|ImageReader|VirtualDisplay|PixelCopy|takeScreenshot/), ['ScreenCapture.kt']);
  assert.deepEqual(users(/MediaProjection/), ['ScreenCapture.kt', 'ShareActivity.kt', 'WatchService.kt']);
});

test('共有のしかたを見分けきれない Android 14 では、共有をたずねない', () => {
  const of = (name) => kotlin.find(([f]) => f === name)[1];
  assert.match(of('ScreenCapture.kt'), /var shareable = Build\.VERSION\.SDK_INT >= 35\n/);
  assert.match(of('ShareActivity.kt'), /if \(!shell\.capture\.shareable\) return finish\(\)\s+if \(saved == null\) startActivityForResult/);
  assert.deepEqual(users(/shareable\s*=/), ['ScreenCapture.kt']); // 替えるのはテストだけ
  assert.deepEqual(users(/createScreenCaptureIntent/), ['ShareActivity.kt']);
});

test('絵をファイルにもログにも出す手段を持たない', () => {
  assert.deepEqual(users(/Bitmap|MediaCodec|MediaRecorder|MediaStore/), []);
  const s = kotlin.find(([f]) => f === 'ScreenCapture.kt')[1];
  assert.doesNotMatch(s, /\bFile\b|OutputStream|HttpURLConnection|ServerFetch|SqliteDb/);
});

test('撮った画面から見つけたことは、始めた本かを確かめられるまで、核にも本の上の絵にも渡さない', () => {
  const found = /private fun found\([\s\S]*?\n  \}/.exec(kotlin.find(([f]) => f === 'Shell.kt')[1])[0];
  assert.doesNotMatch(found, /core|overlay|driver/);
});
