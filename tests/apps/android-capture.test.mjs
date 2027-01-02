// Android アプリで画面を撮る所は ScreenCapture.kt だけで、絵も、読んだものも、外へ出さない(不変条件 2・約束 11・#79)。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { SESSION } from '../../extension/src/core/config.js';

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

test('撮った画面から見つけたことのうち、核に渡すのはめくりだけ。本の上の絵には、めくりも渡さない(始めた本かを確かめられるまで)', () => {
  const source = Object.fromEntries(kotlin);
  const body = (name) => new RegExp(`fun ${name}\\([\\s\\S]*?\\n  \\}`).exec(source['Shell.kt'])[0];
  assert.doesNotMatch(body('found'), /core|overlay|driver/);
  assert.match(body('found'), /if \(PageTracker\.Event\.Turn in events\) scope\.launch \{ turned\(session\) \}/);
  assert.doesNotMatch(body('turned'), /core\.|overlay/);
  assert.match(source['Shell.kt'], /args\.optJSONObject\(1\)\?\.takeIf\(driver::forOverlay\)/);
  assert.doesNotMatch(source['Shell.kt'] + source['ScreenCapture.kt'] + source['SessionDriver.kt'], /"rs_page"|"rs_text"/, '本文と枠は、まだ渡さない');
});

test('めくりを数えてよい長さ(触れてから)は、読んだ時間に数える条件と同じ', () => {
  const s = Number(/TURN_TOUCH_S = ([\d.]+)/.exec(Object.fromEntries(kotlin)['SessionDriver.kt'])[1]);
  assert.equal(s * 1000, SESSION.pagedActivityWindowMs);
});
