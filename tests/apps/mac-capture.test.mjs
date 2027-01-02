// Mac アプリで画面を撮る所は CaptureGate.swift だけ(不変条件 2)。ほかの所が直に撮ると、計測の外で撮れてしまう。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';

const root = new URL('../../mac/', import.meta.url);
const swift = ['App/', 'YomirinKit/Sources/YomirinKit/'].flatMap((d) =>
  readdirSync(new URL(d, root)).filter((f) => f.endsWith('.swift')).map((f) => [f, readFileSync(new URL(d + f, root), 'utf8').replace(/\/\/.*$/gm, '')]),
);

test('ScreenCaptureKit と CGWindowListCreateImage を使うのは CaptureGate.swift だけ', () => {
  assert.ok(swift.length > 10);
  const users = swift.filter(([, s]) => /ScreenCaptureKit|SCScreenshotManager|SCShareableContent|SCStream|CGWindowListCreateImage|CGDisplayCreateImage/.test(s)).map(([f]) => f);
  assert.deepEqual(users, ['CaptureGate.swift']);
});

test('本物の画面を撮る前に、許可と、まだ計測中かを確かめる', () => {
  const live = swift.find(([f]) => f === 'CaptureGate.swift')[1].split('struct LiveScreen')[1];
  const order = ['CGPreflightScreenCaptureAccess()', 'SCShareableContent', 'guard allowed()', 'SCScreenshotManager.captureImage'].map((s) => live.indexOf(s));
  assert.ok(order.every((n, i) => n > (order[i - 1] ?? 0)), `順が違う: ${order}`);
});

test('本の窓の子の窓(全画面の Kindle の上の帯)を一緒に撮らない。撮ると、中身が下へずれる', () => {
  assert.match(swift.find(([f]) => f === 'CaptureGate.swift')[1], /config\.includeChildWindows = false/);
});

test('撮る入口を開くのは、計測の境(SessionDriver.swift)だけ', () => {
  const users = swift.filter(([, s]) => /gate\.open\(/.test(s)).map(([f]) => f);
  assert.deepEqual(users, ['SessionDriver.swift']);
});
