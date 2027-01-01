// 核(extension/src/core/・#73)が chrome なしで動くこと。Mac・Android のアプリは、核を写して同梱し、口(ports)に
// 自分の中身を差し込んで動かす。ここでは chrome・IndexedDB・ページの DOM の無い Node で、偽物の口を差して
// セッションを1回まわす(開始 → 鼓動 → 読む速さ → めくり → 離脱と戻り → 終わり → 記録と要約の行)。

import { test, describe, before } from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';

const CORE = fileURLToPath(new URL('../../extension/src/core/', import.meta.url));

describe('核は chrome・IndexedDB・ページの DOM に触らない', () => {
  // コメントは除いて、コードだけを見る(行の頭の // と、行の途中の // の後ろ)
  const code = (text) =>
    text
      .split('\n')
      .map((line) => line.replace(/(^|[^:'"`])\/\/.*$/, '$1'))
      .join('\n');
  const files = readdirSync(CORE).filter((f) => f.endsWith('.js'));

  test('核のファイルに chrome の API・indexedDB・document・window が出てこない', () => {
    const hits = [];
    for (const f of files) {
      code(readFileSync(join(CORE, f), 'utf8'))
        .split('\n')
        .forEach((line, i) => {
          if (/\bchrome\.[a-z]|\bindexedDB\b|\bdocument\.|\bwindow\.|\bnavigator\./.test(line)) hits.push(`${f}:${i + 1} ${line.trim()}`);
        });
    }
    assert.deepEqual(hits, []);
  });

  test('核は核の外のファイルを読み込まない(アプリは core/ だけを写して同梱する)', () => {
    const outside = [];
    for (const f of files) {
      for (const m of readFileSync(join(CORE, f), 'utf8').matchAll(/(?:from|import)\s*\(?\s*'([^']+)'/g)) {
        if (!m[1].startsWith('./') || m[1].includes('/', 2)) outside.push(`${f}: ${m[1]}`);
      }
    }
    assert.deepEqual(outside, []);
  });
});

/** 記録の表の偽物(core/db.js の口のうち、セッションが使うもの)。 */
function fakeDb() {
  const t = { events: [], sessions: [], pages: new Map(), readings: [], attempts: [], memory: new Map(), recalls: [] };
  let state = { theta: 4, success_streak: 0, fail_streak: 0, day: null, day_start_theta: null };
  return {
    t,
    appendEvent: async (session_id, type, payload, at = Date.now()) => void t.events.push({ session_id, type, payload, t: at }),
    pruneEvents: async () => {},
    putSession: async (s) => void t.sessions.push(structuredClone(s)),
    getAllSessions: async () => structuredClone(t.sessions),
    getEventsBySession: async (id) => t.events.filter((e) => e.session_id === id),
    getState: async () => structuredClone(state),
    putState: async (s) => void (state = structuredClone(s)),
    getPage: async (id) => structuredClone(t.pages.get(id) ?? null) ?? undefined,
    putPage: async (p) => void t.pages.set(p.page_id, structuredClone(p)),
    putReading: async (r) => void t.readings.push(r),
    addQuizAttempt: async (a) => void t.attempts.push(a),
    getMemoryItem: async (id) => t.memory.get(id),
    putMemoryItem: async (item) => void t.memory.set(item.item_id, item),
    addRecall: async (r) => void t.recalls.push(r),
  };
}

/** commit(まとめて書く)は、口の約束どおりに、ほかの関数で組み立てる。 */
function withCommit(db, kv) {
  db.getSession = async (id) => db.t.sessions.find((s) => s.session_id === id) ?? null;
  db.commit = async ({ events = [], sessions = [], pages = [], readings = [], state = null, kv: items = {} }) => {
    for (const e of events) await db.appendEvent(e.session_id, e.type, e.payload, e.t);
    for (const s of sessions) await db.putSession(s);
    for (const p of pages) await db.putPage(p);
    for (const r of readings) await db.putReading(r);
    if (state) await db.putState(state);
    for (const [k, v] of Object.entries(items)) await (v === null ? kv.remove(k) : kv.set({ [k]: v }));
  };
  return db;
}

/** 小さな値の置き場の偽物(chrome.storage.local と同じ形)。 */
function fakeKv(initial = {}) {
  const data = new Map(Object.entries(initial));
  const keysOf = (k) => (k == null ? [...data.keys()] : Array.isArray(k) ? k : [k]);
  return {
    data,
    get: async (k) => Object.fromEntries(keysOf(k).filter((x) => data.has(x)).map((x) => [x, structuredClone(data.get(x))])),
    set: async (o) => {
      for (const [k, v] of Object.entries(o)) data.set(k, structuredClone(v));
    },
    remove: async (k) => {
      for (const x of keysOf(k)) data.delete(x);
    },
  };
}

/** 本の窓の偽物。アプリの窓のつもりで、本の鍵の元は「アプリ + 書名」。 */
function fakeHost() {
  const calls = [];
  return {
    calls,
    open: async (target) => {
      calls.push(['open', target]);
      return { key: 'kindle:テストの本', page_url: 'kindle:テストの本', title: 'テストの本', domain: null, site: 'kindle', window_id: 7 };
    },
    attach: async (target, sessionId) => void calls.push(['attach', target, typeof sessionId]),
    send: async (target, msg) => void calls.push(['send', target, msg.type]),
    alive: async () => true,
    watchdog: async (on) => void calls.push(['watchdog', on]),
    indicator: async (on) => void calls.push(['indicator', on]),
  };
}

describe('核だけでセッションを1回まわせる(chrome の無い Node)', () => {
  let core, ports, session, db, kv, host, EventType, EndReason;

  before(async () => {
    delete globalThis.chrome;
    assert.equal(typeof globalThis.chrome, 'undefined');
    assert.equal(typeof globalThis.indexedDB, 'undefined');
    assert.equal(typeof globalThis.document, 'undefined');
    ports = await import('../../extension/src/core/ports.js');
    ({ EventType, EndReason } = await import('../../extension/src/core/events.js'));
    db = fakeDb();
    kv = fakeKv({ telemetry_consent: true });
    withCommit(db, kv);
    host = fakeHost();
    // 拡大の口は差さない(アプリには無い。NO_ZOOM で何もしない)
    ports.installPorts({ db, kv, host, env: { version: () => '0.99.0', userAgent: () => 'yomirin-test' } });
    core = await import('../../extension/src/core/session.js');
  });

  test('開始: 殻が見分けた本で始まり、窓に絵をつなぎ、見張りと印を出す', async () => {
    session = await core.startSession('win-1');
    assert.equal(session.tab_id, 'win-1');
    assert.equal(session.site, 'kindle');
    assert.match(session.page_id, /^[0-9a-f]{64}$/);
    assert.deepEqual(host.calls.slice(0, 4), [
      ['open', 'win-1'],
      ['attach', 'win-1', 'string'],
      ['watchdog', true],
      ['indicator', true],
    ]);
    assert.equal(db.t.pages.get(session.page_id).title, 'テストの本');
    assert.equal((await core.getCurrent()).session_id, session.session_id);
  });

  test('報告: セッションの窓からのものだけを数える', async () => {
    await core.onReport(EventType.DWELL_TICK, {}, 'win-1');
    await core.onReport(EventType.DWELL_TICK, {}, 'win-1');
    await core.onReport(EventType.DWELL_TICK, {}, 'ほかの窓'); // 数えない
    await core.onReport(EventType.PAGE_READ, { words: 400, ms: 60_000 }, 'win-1');
    await core.onReport(EventType.PAGE_READ, { words: 420, ms: 58_000 }, 'win-1');
    await core.onReport(EventType.PAGE_READ, { words: 380, ms: 62_000 }, 'win-1');
    const cur = await core.getCurrent();
    assert.equal(cur.read_ms, 2 * 20_000);
    assert.equal(cur.pace_samples.length, 3);
  });

  test('めくり・離脱と戻り: 殻の出来事は同じ列の中で核につなぐ', async () => {
    await core.serial(async () => core.inner.pageTurn(await core.inner.getCurrent()))();
    await core.serial(async () => core.inner.escape(await core.inner.getCurrent(), null))();
    await core.serial(async () => core.inner.returnFromEscape(await core.inner.getCurrent()))();
    const cur = await core.getCurrent();
    assert.equal(cur.escapes, 1);
    assert.equal(cur.state, 'active');
    assert.ok(host.calls.some((c) => c[0] === 'send' && c[2] === 'rs_page_turn'));
  });

  test('終わり: 記録・制御・要約の行ができ、窓に片付けを頼み、見張りと印を消す', async () => {
    const ended = await core.endSession(EndReason.MANUAL);
    assert.equal(ended.reason, EndReason.MANUAL);
    assert.equal(await core.getCurrent(), null);

    const [rec] = db.t.sessions;
    assert.equal(rec.session_id, session.session_id);
    assert.equal(rec.read_ms, 40_000);
    assert.equal(rec.escapes, 1);
    assert.equal(rec.pages_read, 3);

    const types = db.t.events.map((e) => e.type);
    for (const ty of [EventType.SESSION_START, EventType.PAGE_TURN, EventType.TAB_ESCAPE, EventType.TAB_RETURN, EventType.SESSION_END]) {
      assert.ok(types.includes(ty), ty);
    }

    // 要約の行(同意あり): 送り待ちに1行。本・書名は入らない
    const outbox = kv.data.get('telemetry_outbox');
    assert.equal(outbox.length, 1);
    assert.equal(outbox[0].kind, 'session');
    assert.equal(outbox[0].ext, '0.99.0');
    assert.ok(!JSON.stringify(outbox).includes('テストの本'));

    assert.ok(host.calls.some((c) => c[0] === 'send' && c[2] === 'rs_stop'));
    assert.ok(host.calls.some((c) => c[0] === 'watchdog' && c[1] === false));
    assert.ok(host.calls.some((c) => c[0] === 'indicator' && c[1] === false));
  });
});
