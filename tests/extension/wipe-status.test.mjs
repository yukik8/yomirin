// 「データを全部消す」のあとに見せる文(#87)と、ダッシュボードがそれを使っていること。
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { wipeStatus } from '../../extension/src/dashboard/wipe-status.js';

test('消しきれなかったら伝える。例外でも { ok: false } でも、返事が無くても同じ', () => {
  const said = wipeStatus(null);
  assert.match(said, /消しきれませんでした/);
  for (const res of [undefined, {}, { ok: false }, { ok: false, error: 'x' }, { ok: false, deleted: true }]) {
    assert.equal(wipeStatus(res), said);
  }
});

test('端末の記録は消えて、サーバに届かなかっただけなら、そう伝える。全部消えたら何も言わない', () => {
  assert.match(wipeStatus({ ok: true, deleted: false }), /この端末の記録は消しました/);
  assert.equal(wipeStatus({ ok: true, deleted: true }), '');
});

test('ダッシュボードは、例外を受け止めて、描き直す前に伝える', () => {
  const src = readFileSync(new URL('../../extension/src/dashboard/dashboard.js', import.meta.url), 'utf8');
  const body = src.slice(src.indexOf("$('wipe').addEventListener"));
  const order = ['send(Msg.WIPE_ALL).catch(() => null)', 'telemetryStatus(wipeStatus(res))', 'await render()'].map((s) => body.indexOf(s));
  assert.ok(order.every((i) => i >= 0) && order[0] < order[1] && order[1] < order[2], String(order));
});
