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

test('ダッシュボード: どの失敗でも伝え、ボタンは戻る。描き直しが失敗しても、伝えたあと', async () => {
  const src = readFileSync(new URL('../../extension/src/dashboard/dashboard.js', import.meta.url), 'utf8');
  const cut = (from, to) => src.slice(src.indexOf(from), src.indexOf(to, src.indexOf(from)) + to.length);
  const code = `${cut('async function send(', '\n}')}\n${cut("$('wipe').addEventListener", '\n});')}`;
  for (const [answer, want] of [
    [() => { throw new Error('その場で投げる'); }, /消しきれませんでした/],
    [async () => { throw new Error('あとで失敗する'); }, /消しきれませんでした/],
    [async () => ({ ok: false }), /消しきれませんでした/],
    [async () => undefined, /消しきれませんでした/],
    [async () => ({ ok: true, deleted: false }), /この端末の記録は消しました/],
    [async () => ({ ok: true, deleted: true }), /^$/],
  ]) {
    const els = { wipe: { addEventListener: (_, f) => (els.wipe.click = f) }, 'tm-forget': {} };
    const said = [];
    const during = [];
    const send = () => (during.push(els.wipe.disabled, els['tm-forget'].disabled), answer());
    new Function('$', 'confirm', 'ports', 'Msg', 'telemetryStatus', 'wipeStatus', 'refreshTelemetryUI', 'render', code)(
      (id) => els[id], () => true, { ui: { send } }, {}, (s) => said.push(s), wipeStatus, async () => {}, async () => { throw new Error('描き直せない'); },
    );
    await els.wipe.click().catch(() => {});
    assert.match(said.at(-1), want);
    assert.deepEqual(during, [true, true], '消している間は、どちらのボタンも押せない');
    assert.deepEqual([els.wipe.disabled, els['tm-forget'].disabled], [false, false]);
  }
});
