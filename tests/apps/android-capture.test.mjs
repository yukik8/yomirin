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
  assert.match(body('found'), /scope\.launch \{ flow\.take\(session, events, cut = null\) \}/);
  const flow = /private val flow = [\s\S]*?\n  \)/.exec(source['Shell.kt'])[0];
  assert.match(flow, /verify = \{ PageFlow\.Seen\.UNSURE \}/, '確かめる手段ができるまで、いつも「分からない」');
  for (const name of ['text', 'page', 'gone', 'again']) assert.match(flow, new RegExp(`fun ${name}\\(.*\\) = Unit`), name);
  assert.doesNotMatch(body('turned'), /core\.|overlay/);
  assert.match(source['Shell.kt'], /args\.optJSONObject\(1\)\?\.takeIf\(driver::forOverlay\)/);
  assert.doesNotMatch(source['Shell.kt'] + source['ScreenCapture.kt'] + source['SessionDriver.kt'], /"rs_page"|"rs_text"/, '本文と枠は、まだ渡さない');
});

test('めくりを数えてよい長さ(触れてから)は、読んだ時間に数える条件と同じ', () => {
  const s = Number(/TURN_TOUCH_S = ([\d.]+)/.exec(Object.fromEntries(kotlin)['SessionDriver.kt'])[1]);
  assert.equal(s * 1000, SESSION.pagedActivityWindowMs);
});

test('字を読む部品は、絵も字も外へ出す手段を持たない。つなぐまで、使うのは開発版の測る画面だけ', () => {
  const source = Object.fromEntries(kotlin);
  for (const f of ['PageReader.kt', 'NdlModel.kt']) assert.doesNotMatch(source[f], /\bFile\b|OutputStream|HttpURLConnection|ServerFetch|SqliteDb|println|\bLog\./, f);
  assert.deepEqual(users(/\bPageReader\b/), ['PageReader.kt']);
  assert.deepEqual(users(/\bNdlModel\b/), ['NdlModel.kt']);
  const gradle = readFileSync(new URL('app/build.gradle.kts', root), 'utf8');
  assert.match(gradle, /debugImplementation\("com\.microsoft\.onnxruntime:onnxruntime-android:1\.28\.0"\)/); // 統計の送信が入る前の版
  assert.doesNotMatch(gradle, /^\s*implementation\("com\.microsoft/m);
});

test('字を読む部品(ONNX Runtime)は、取ってきたものの SHA-256 が決めた値と同じときだけ組める', () => {
  const xml = readFileSync(new URL('gradle/verification-metadata.xml', root), 'utf8');
  const trust = [...xml.matchAll(/<trust ([^>]*)\/>/g)].map((m) => m[1]);
  assert.deepEqual(trust, ['group="^(?!com\\.microsoft\\.onnxruntime$).*" regex="true"']); // ほかは確かめない。onnxruntime は外さない
  assert.match(xml, /onnxruntime-android-1\.28\.0\.aar">\s*<sha256 value="f351a0638696f54b35184290dbc001d66daae17281ad0b548d2c70347d53b8a9"/);
});

test('開発版の「共有の試し」は、数だけを出す。絵にも字にも、残す手段が無い。出す版には入らない', () => {
  const source = readFileSync(new URL('app/src/debug/kotlin/yomirin/app/ShareTry.kt', root), 'utf8').replace(/\/\/.*$/gm, '').replace(/\/\*[\s\S]*?\*\//g, '');
  assert.doesNotMatch(source, /\bFile\b|Bitmap|OutputStream|HttpURLConnection|ServerFetch|SqliteDb|PageReader|NdlModel|createVirtualDisplay|ImageReader/);
  assert.equal((source.match(/\bLog\./g) ?? []).length, 1); // say だけ
  assert.deepEqual(users(/onLookForTry/), ['ScreenCapture.kt']);
  assert.deepEqual(users(/onLookForTry\s*=|ShareTry/), [], '出す版では、だれも使わない');
  const manifest = readFileSync(new URL('app/src/debug/AndroidManifest.xml', root), 'utf8');
  for (const name of ['OcrBenchActivity', 'ShareTryActivity']) {
    assert.match(new RegExp(`<activity[^>]*"\\.${name}"[^>]*>`).exec(manifest)[0], /android:permission="android\.permission\.DUMP"/);
  }
});
