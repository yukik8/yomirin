// 計測の始まり・終わりの書き込みを1本ずつ失敗させて、読んだ時間が消えない・二重にならない・次を始められるかを見る(#87)。
// 保存先(拡張の IndexedDB + chrome.storage / アプリの SQLite)ごとに、同じ決まりを確かめる。
//
// open() → { db, kv, fail(n): これから n 本目の書き込みを1回だけ失敗させる, writes(): そこからの本数 }

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { installPorts } from '../../extension/src/core/ports.js';
import { EventType, EndReason } from '../../extension/src/core/events.js';

let copies = 0;
/** 核を読み込み直す(アプリや Service Worker が落ちて、メモリが消えたのと同じ)。 */
const freshCore = () => import(`../../extension/src/core/session.js?copy=${++copies}`);

async function rig(open) {
  const io = await open();
  const calls = [];
  installPorts({
    db: io.db,
    kv: io.kv,
    host: {
      open: async (target) => ({ key: `kindle:本${target}`, page_url: `kindle:本${target}`, title: `本${target}`, domain: null, site: 'kindle', window_id: target }),
      attach: async () => void calls.push('attach'),
      send: async (_t, msg) => void calls.push(msg.type),
      alive: async () => true,
      watchdog: async (on) => void calls.push(`watchdog ${on}`),
      indicator: async (on) => void calls.push(`indicator ${on}`),
    },
    env: { version: () => '0.99.0', userAgent: () => 'yomirin-test' },
  });
  await io.db.putState({ ...(await io.db.getState()), theta: 4, onboarded_at: 1 });
  return { ...io, calls, core: await freshCore() };
}

/** 40 秒読んだところまで。 */
async function reading(r) {
  await r.core.startSession(1);
  for (let i = 0; i < 2; i++) await r.core.onReport(EventType.DWELL_TICK, {}, 1);
}

const count = async (r, type) => (await r.db.getAllEvents()).filter((e) => e.type === type).length;
/** 比べる分だけ(時刻と乱数で替わる項目を除く)。 */
async function outcome(r) {
  const st = await r.db.getState();
  const pages = await r.db.getAllPages();
  return {
    sessions: (await r.db.getAllSessions()).map((s) => [s.read_ms, s.escapes, s.reason]),
    pages: pages.map((p) => [p.title, p.read_count, p.total_read_ms]),
    ends: await count(r, EventType.SESSION_END),
    theta: [st.theta, st.success_streak, st.fail_streak],
  };
}

/** n を 1 から増やし、run が n 本目まで書かなくなったらやめる。失敗させた回数を返す。 */
async function sweep(open, prepare, run) {
  for (let n = 1; ; n++) {
    const r = await rig(open);
    await prepare(r);
    r.fail(n);
    const hit = await run(r, n);
    if (!hit) return n - 1;
  }
}

export function sessionWriteTests(name, open) {
  test(`${name}: 終えるときのどの書き込みが失敗しても、読んだ時間は1回だけ記録され、次を始められる`, async () => {
    const plain = await rig(open);
    await reading(plain);
    await plain.core.endSession(EndReason.MANUAL);
    const want = await outcome(plain);
    assert.deepEqual(want.sessions, [[40_000, 0, 'manual']]);
    assert.deepEqual(want.pages, [['本1', 1, 40_000]]);

    const resume = {
      見張り: (r) => r.core.onWatchdog(),
      次の開始: async (r) => {
        assert.ok(await r.core.startSessionIfIdle(2), '次を始められない');
        assert.equal((await r.core.getCurrent()).tab_id, 2);
      },
      起動し直し: async (r) => {
        r.core = await freshCore();
        await r.core.recoverSession();
      },
    };
    for (const [how, go] of Object.entries(resume)) {
      const hits = await sweep(open, reading, async (r, n) => {
        await r.core.endSession(EndReason.MANUAL).catch(() => {});
        if (r.writes() < n) return false;
        assert.ok(r.calls.includes('rs_stop') && r.calls.includes('indicator false'), `${n} 本目: 画面の片付けをしていない`);
        // 終えると決めたあとの出来事は、その計測に付けない
        await r.core.serial(async () => {
          const s = await r.core.inner.getCurrent();
          if (s) await r.core.inner.escape(s, null);
        })();
        await go(r);
        const got = await outcome(r);
        got.pages = got.pages.filter((p) => p[0] === '本1');
        assert.deepEqual(got, want, `${n} 本目の失敗 → ${how}`);
        assert.equal(await count(r, EventType.TAB_ESCAPE), 0);
        if (how !== '次の開始') assert.equal(await r.core.getCurrent(), null);
        return true;
      });
      assert.ok(hits >= 2, `書き込みを失敗させていない(${hits})`);
    }
  });

  test(`${name}: 始めるときのどの書き込みが失敗しても、計測が残らず、次を始められる。失敗した分は記録にも θ にも入らない`, async () => {
    const hits = await sweep(open, async () => {}, async (r, n) => {
      const first = await r.core.startSession(1).catch((err) => err);
      if (r.writes() < n) return false;
      assert.ok(first instanceof Error, `${n} 本目`);
      assert.equal(await r.core.getCurrent(), null, `${n} 本目`);
      assert.ok(await r.core.startSessionIfIdle(2));
      await r.core.endSession(EndReason.MANUAL);
      const got = await outcome(r);
      assert.deepEqual(got.sessions, [[0, 0, 'manual']]);
      assert.equal(got.ends, 1);
      return true;
    });
    assert.ok(hits >= 2);
  });

  test(`${name}: 離れる・鼓動の書き込みが失敗しても、やり直せば1回だけ数える`, async () => {
    for (const [what, type] of [['escape', EventType.TAB_ESCAPE], ['dwell', EventType.DWELL_TICK]]) {
      await sweep(open, (r) => r.core.startSession(1), async (r, n) => {
        const act = () =>
          what === 'dwell'
            ? r.core.onReport(EventType.DWELL_TICK, {}, 1)
            : r.core.serial(async () => r.core.inner.escape(await r.core.inner.getCurrent(), null))();
        const failed = await act().then(() => false, () => true);
        if (r.writes() < n) return false;
        assert.ok(failed);
        await act();
        const s = await r.core.getCurrent();
        assert.equal(what === 'dwell' ? s.read_ms / 20_000 : s.escapes, 1, `${what} ${n} 本目`);
        if (r.atomic) assert.equal(await count(r, type), 1, `${what} ${n} 本目: 出来事の行`);
        return true;
      });
    }
  });
}
