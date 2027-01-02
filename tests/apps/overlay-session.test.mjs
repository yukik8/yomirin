// 本の上の絵(overlay.js)の、ページとセッションの境(#75)。DOM は何でも受ける作りもの、θ=0 で演出は出さない。

import { test, mock } from 'node:test';
import assert from 'node:assert/strict';
import { Msg, EventType } from '../../extension/src/core/events.js';

const dom = () => {
  const p = new Proxy(function () {}, {
    get: (_t, k) => (k === Symbol.toPrimitive ? () => 0 : k === Symbol.iterator ? [][Symbol.iterator].bind([]) : k === 'length' ? 0 : k === 'then' ? undefined : p),
    set: () => true,
    apply: () => p,
    construct: () => p,
  });
  return p;
};

let n = 0;
async function open(sid, { theta = 0, state = {}, reply = () => ({}) } = {}) {
  mock.timers.enable({ apis: ['Date', 'setTimeout', 'setInterval'], now: 1_000_000 });
  const calls = [];
  for (const k of ['document', 'matchMedia', 'requestAnimationFrame', 'cancelAnimationFrame', 'removeEventListener', 'Image', 'getComputedStyle', 'ResizeObserver', 'addEventListener']) globalThis[k] = dom();
  globalThis.innerWidth = 1000;
  globalThis.innerHeight = 800;
  globalThis.location = { search: `?s=${sid}` };
  globalThis.__native = {
    call: async (method, ...args) => {
      calls.push([method, ...args]);
      if (args[0]?.type === Msg.GET_STATUS) return { ok: true, session: { state: 'active', theta }, state };
      return reply(args[0]);
    },
  };
  await import(`../../apps/shared/overlay/overlay.js?n=${(n += 1)}`);
  const pages = () => calls.filter(([m, a]) => m === 'ui.send' && a.event === EventType.PAGE_READ).map(([, a]) => [a.payload.words, a.payload.ms]);
  return { send: globalThis.__overlay, calls, pages, wait: (ms) => mock.timers.tick(ms) };
}
const page = (chars) => ({ type: 'rs_page', page: { vertical: true, lines: [{ t: 'あ'.repeat(chars), l: 900, top: 100, r: 920, b: 700 }] } });
const turn = { type: 'rs_page_turn' };

test('続けて速くめくっても、前のページの字と時間を新しいページに付けない', async (t) => {
  t.after(() => mock.timers.reset());
  const o = await open('s1');
  o.send(page(100));
  o.wait(20_000);
  o.send(turn);
  o.send(page(200));
  o.wait(800);
  o.send(turn); // 0.8 秒後にもう1回
  o.send(page(300));
  o.wait(30_000);
  o.send(turn);
  assert.deepEqual(o.pages(), [[100, 20_000], [200, 800], [300, 30_000]]);
});

test('本を確かめられなかったページは標本にしない。次のページから続ける', async (t) => {
  t.after(() => mock.timers.reset());
  const o = await open('s1');
  o.send(page(100));
  o.wait(20_000);
  o.send({ type: 'rs_page_gone' });
  o.wait(20_000);
  o.send(turn);
  o.send(page(200));
  o.wait(20_000);
  o.send(turn);
  assert.deepEqual(o.pages(), [[200, 20_000]]);
});

test('別のセッションへの合図は受けない。頼み・報告・畳んだ合図には自分のセッションを添える', async (t) => {
  t.after(() => mock.timers.reset());
  const o = await open('s1');
  o.send({ ...page(100), session: 's2' });
  o.wait(20_000);
  o.send({ ...turn, session: 's2' });
  o.send({ type: 'rs_stop', session: 's2' });
  assert.deepEqual(o.pages(), []);
  assert.equal(o.calls.some(([m]) => m === 'overlay.done'), false);
  o.send({ type: 'rs_stop', session: 's1' });
  assert.deepEqual(o.calls.find(([m]) => m === 'overlay.done'), ['overlay.done', 's1']);
  assert.ok(o.calls.filter(([m]) => m === 'ui.send').every((c) => c[2] === 's1'));
});

// 返事を待つ間にめくる(#106)。抽選は必ず当たることにして、返事の届く時をこちらで決める
async function late(t, turns, { before = () => {}, after = 0, every = 20_000 } = {}) {
  t.after(() => mock.timers.reset());
  t.mock.method(Math, 'random', () => 0);
  const settle = () => new Promise((r) => setImmediate(r));
  const asked = [];
  const o = await open('s1', {
    theta: 8,
    state: { pace: { wpm: 600, cv: 0.2, pages: 6 } },
    reply: (m) => (m?.type === Msg.TRIVIA_REQUEST ? new Promise((r) => asked.push(r)) : {}),
  });
  await settle();
  const flip = async () => {
    o.wait(every);
    o.send(turn);
    o.send(page(300));
    await settle();
    o.wait(200);
    await settle();
  };
  o.send(page(300));
  while (asked.length === 0) await flip();
  for (let i = 0; i < turns; i += 1) await flip();
  before(o);
  asked[0]({ ok: true, trivia: { text: '作りもののうんちく。', term: 'あ' } });
  await settle();
  o.wait(1_000);
  const shown = o.calls.filter(([m, a]) => m === 'ui.send' && a.event === EventType.HINT_SHOWN && a.payload.hint_id === 'bear_trivia');
  const again = [];
  for (let i = 0; i < after; i += 1) {
    await flip();
    again.push(asked.length - 1);
  }
  return { shown: shown.map(([, a]) => a.payload.timing), again };
}
test('うんちくの返事を待つ間に1回めくったら、「さっきのページの」として出す', async (t) => assert.deepEqual((await late(t, 1)).shown, ['late']));
test('うんちくの返事を待つ間に2回めくったら、出さない', async (t) => assert.deepEqual((await late(t, 2)).shown, []));
test('返事を待つ間に本を離れて戻ったら、出さない', async (t) => {
  const before = (o) => {
    o.send({ type: 'rs_visible', on: false });
    o.wait(3_000);
    o.send({ type: 'rs_visible', on: true });
  };
  assert.deepEqual((await late(t, 1, { before })).shown, []);
});
// 抽選から 60 秒、出してから 30 秒のめくり: 抽選から数えていると、ここで次のくまが当たる
test('遅れて出したあと、次のくままでの 45 秒は、出した時から数える', async (t) => assert.deepEqual((await late(t, 1, { after: 1, every: 30_000 })).again, [0]));

test('同じページの字と「最後のページ」を2回受け取っても、1回と数える(殻は、絵が動き始めたときに渡し直す)', async (t) => {
  t.after(() => mock.timers.reset());
  const o = await open('s1');
  for (let k = 0; k < 2; k += 1) {
    o.send({ type: 'rs_book_end' });
    o.send(page(100));
  }
  o.wait(20_000);
  o.send(turn);
  o.send(page(200));
  o.wait(30_000);
  o.send(turn);
  assert.deepEqual(o.pages(), [[100, 20_000], [200, 30_000]]);
});

test('次のページの絵を待つ間に隠れた合図が来たら、前のページは標本にせず、次のページから続ける', async (t) => {
  t.after(() => mock.timers.reset());
  const o = await open('s1');
  o.send(page(100));
  o.wait(3_000);
  o.send({ type: 'rs_visible', on: false });
  o.wait(8_000);
  o.send(turn);
  o.send(page(200));
  o.wait(20_000);
  o.send(turn);
  assert.deepEqual(o.pages(), [[200, 20_000]]);
});
