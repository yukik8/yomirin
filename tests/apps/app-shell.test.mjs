// アプリの殻が共有する JS(apps/shared/app-shell.js・#74)。前の窓の知らせを、核の離脱・戻り・鼓動・終わりと
// 「計測しますか?」に直す。セッションの外では操作からの秒をたずねない(不変条件 2)。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { createAppShell } from '../../apps/shared/app-shell.js';
import { EventType, EndReason, Msg } from '../../extension/src/core/events.js';
import { isBookPage, buildBookshelf, buildLibrary } from '../../extension/src/core/library.js';

// 本番のサーバを呼ばない(呼んだら落とす)
const fetched = [];
globalThis.fetch = async (url) => {
  fetched.push(String(url));
  throw new Error('テストではサーバを呼ばない');
};

function fakeNative() {
  const db = new DatabaseSync(':memory:');
  const calls = [];
  const n = {
    calls,
    idle: 5,
    alive: true,
    sql: async (statement, params, mode) => (mode === 'all' ? db.prepare(statement).all(...params) : db.prepare(statement).run(...params)),
    overlay: {
      attach: async (w, sid) => void calls.push(['attach', w, typeof sid]),
      send: async (w, msg) => void calls.push(['send', w, msg.type]),
    },
    windowAlive: async () => n.alive,
    watchdog: async (on) => void calls.push(['watchdog', on]),
    indicator: async (on) => void calls.push(['indicator', on]),
    idleSeconds: async () => {
      calls.push(['idle']);
      return n.idle;
    },
    version: () => '0.99.0',
    userAgent: () => 'yomirin-mac-test',
  };
  return n;
}

const kokoro = { window_id: 11, site: 'books', title: 'こころ', key: 'books:こころ' };
const rashomon = { window_id: 12, site: 'kindle', title: '羅生門', key: 'kindle:羅生門' };

test('本の窓が初めて前に来たら1回だけたずね、セッションの外では操作の秒を聞かない', async () => {
  const native = fakeNative();
  const app = createAppShell(native);
  await app.ready;
  assert.deepEqual(await app.onFront(kokoro), { prompt: { window_id: 11, title: 'こころ' } });
  assert.equal(await app.onFront(null), null);
  assert.equal(await app.onFront(kokoro), null, '同じ本は2回たずねない');
  assert.deepEqual((await app.onFront(rashomon)).prompt.title, '羅生門');
  assert.equal(await app.tick(), false);
  assert.ok(!native.calls.some((c) => c[0] === 'idle'), 'セッションの外で操作の秒を聞いた');
  // たずねない設定なら出さない
  const off = createAppShell(fakeNative());
  await off.kv.set({ start_prompt: false });
  assert.equal(await off.onFront(kokoro), null);
});

test('操作からの秒が分からない・たずねている間に本を確かめられなくなった鼓動は、読書時間に数えない', async () => {
  const native = fakeNative();
  const app = createAppShell(native);
  await app.onFront(kokoro);
  await app.start();
  for (const unknown of [null, undefined, NaN, Infinity]) {
    native.idle = unknown;
    assert.equal(await app.tick(), false, String(unknown));
  }
  native.idle = 1;
  const ask = native.idleSeconds;
  native.idleSeconds = async () => {
    await app.onUnsure(11);
    return ask();
  };
  assert.equal(await app.tick(), false);
  assert.equal((await app.getCurrent()).read_ms, 0);
  native.idleSeconds = ask;
  await app.onFront(kokoro);
  assert.equal(await app.tick(), true);
  assert.equal((await app.getCurrent()).read_ms, 20_000);
});

test('始める途中のどの書き込みが失敗しても、次から始められ、失敗した分は計測にも θ にも入らない', async () => {
  for (let n = 1; ; n++) {
    const native = fakeNative();
    const { sql } = native;
    let left = Infinity;
    native.sql = async (statement, params, mode) => {
      if (!statement.startsWith('SELECT') && --left === 0) throw new Error('書けない');
      return sql(statement, params, mode);
    };
    const app = createAppShell(native);
    await app.ready;
    await app.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [0, 0, 0, 0], text: false, trivia: false, telemetry: false });
    await app.onFront(kokoro);
    const theta = (await app.fromPage({ type: Msg.GET_STATUS })).state.theta;
    left = n;
    const first = await app.fromMenu(kokoro).catch((err) => err);
    if (left > 0) {
      assert.equal(first.ok, true);
      assert.ok(n > 3, '書き込みを失敗させていない');
      break;
    }
    assert.notEqual(first.ok, true, `${n} 本目`);
    assert.equal(await app.getCurrent(), null, `${n} 本目の失敗でセッションが残った`);
    assert.equal((await app.fromMenu(kokoro)).ok, true, `${n} 本目`);
    assert.equal((await app.db.getAllSessions()).length, 0);
    assert.equal((await app.fromPage({ type: Msg.GET_STATUS })).state.theta, theta);
  }
});

test('計測中に落ち、次の起動で残りを閉じるのに失敗しても、始められる。残りは最後の記録の時点で1回だけ閉じる', async () => {
  for (const how of ['fromMenu', 'onFront', 'start']) {
    const native = fakeNative();
    const { sql } = native;
    const first = createAppShell(native);
    await first.ready;
    await first.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [0, 0, 0, 0], text: false, trivia: false, telemetry: false });
    assert.equal((await first.fromMenu(kokoro)).ok, true);
    assert.equal(await first.tick(), true);
    const at = (await first.getCurrent()).last_event_at;

    let broken = true;
    native.sql = async (statement, params, mode) => {
      if (broken && statement.startsWith('SELECT') && JSON.stringify(params).includes('currentSession')) throw new Error('読めない');
      return sql(statement, params, mode);
    };
    const app = createAppShell(native);
    await app.ready;
    await assert.rejects(app.recover());
    broken = false;
    if (how === 'onFront') await app.onFront(null); // 離脱を、残りに付けない
    if (how === 'start') {
      await app.onFront(rashomon);
      await app.start();
    } else assert.equal((await app.fromMenu(rashomon)).ok, true, how);
    const [old, ...more] = await app.db.getAllSessions();
    assert.deepEqual([old.read_ms, old.reason, old.escapes, more.length], [20_000, 'close', 0, 0], how);
    assert.equal((await app.db.getAllPages()).find((p) => p.title === 'こころ').last_read_at, at, how);
    await app.end();
  }
});

test('起動のときに記録できず「終える途中」で残った計測は、書けるようになったら、次に前の窓が替わったときに1回だけ済ませる', async () => {
  const native = fakeNative();
  const { sql } = native;
  let broken = false;
  native.sql = async (statement, params, mode) => {
    if (broken && statement.startsWith('INSERT INTO "sessions"')) throw new Error('書けない');
    return sql(statement, params, mode);
  };
  const first = createAppShell(native);
  await first.ready;
  await first.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [0, 0, 0, 0], text: false, trivia: false, telemetry: false });
  assert.equal((await first.fromMenu(kokoro)).ok, true);
  assert.equal(await first.tick(), true);

  broken = true; // ここで落ち、次の起動では記録できない
  const app = createAppShell(native);
  await app.ready;
  await assert.rejects(app.recover());
  assert.equal((await app.getCurrent()).state, 'ended');
  const ask = await app.onFront(rashomon);
  assert.equal(ask?.prompt?.title, '羅生門', 'まだ書けなくても、たずねるのは止めない');
  assert.equal((await app.db.getAllSessions()).length, 0);

  broken = false;
  await app.onFront(null);
  await app.onFront(kokoro);
  await app.onFront(null);
  assert.equal(await app.getCurrent(), null);
  const rows = await app.db.getAllSessions();
  assert.deepEqual(rows.map((r) => [r.read_ms, r.reason, r.escapes]), [[20_000, 'close', 0]]);
  assert.equal((await app.db.getAllPages()).find((p) => p.title === 'こころ').total_read_ms, 20_000);

  // いまの計測の途中では走らない(離れて戻っても続く)
  assert.equal((await app.fromMenu(rashomon)).ok, true);
  const { session_id: id } = await app.getCurrent();
  await app.onFront(null);
  await app.onFront(rashomon);
  assert.equal((await app.getCurrent()).session_id, id);
  assert.equal((await app.db.getAllSessions()).length, 1);
  await app.end();
  assert.equal((await app.db.getAllSessions()).length, 2);
});

test('始め損ねた分の片付けまで失敗し、その間に離れて戻っても、捨てる分の離脱・戻りを記録に残さない', async () => {
  const native = fakeNative();
  const { sql, overlay } = native;
  let broken = false;
  let refused = 0;
  native.sql = async (statement, params, mode) => {
    if (broken && statement.startsWith('DELETE') && JSON.stringify(params).includes('currentSession')) {
      refused++;
      throw new Error('消せない');
    }
    return sql(statement, params, mode);
  };
  const app = createAppShell(native);
  await app.ready;
  await app.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [0, 0, 0, 0], text: false, trivia: false, telemetry: false });
  await app.onFront(kokoro);
  broken = true;
  native.overlay = { ...overlay, attach: async () => { throw new Error('重ねられない'); } };
  assert.notEqual((await app.fromMenu(kokoro).catch((err) => err)).ok, true);
  await app.onFront(null);
  await app.onFront(kokoro);
  assert.ok(refused > 0, '片付けを失敗させていない');
  const kinds = async () => (await app.db.getAllEvents()).map((e) => e.type).filter((t) => t === 'tab_escape' || t === 'tab_return');
  assert.deepEqual(await kinds(), []);
  broken = false;
  native.overlay = overlay;
  assert.equal((await app.fromMenu(kokoro)).ok, true);
  await app.onFront(null);
  assert.deepEqual(await kinds(), ['tab_escape'], '計測中の離脱は残る');
  await app.end();
  assert.equal((await app.db.getAllSessions()).length, 1);
});

test('2つ同時に始めたら、2つ目は断り、1つ目はそのまま数える', async () => {
  const app = createAppShell(fakeNative());
  await app.ready;
  await app.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [0, 0, 0, 0], text: false, trivia: false, telemetry: false });
  await app.onFront(kokoro);
  const got = await Promise.all([app.fromMenu(kokoro), app.fromMenu(kokoro)]);
  assert.deepEqual(got.map((r) => r.ok), [true, false]);
  assert.equal(await app.tick(), true);
  await app.end();
  assert.deepEqual((await app.db.getAllSessions()).map((s) => s.read_ms), [20_000]);
});

test('窓を閉じたときの記録が1回失敗しても、すぐ次を始められ、読んだ時間は残る', async () => {
  for (const n of [1, 2, 5]) {
    const native = fakeNative();
    const { sql } = native;
    let left = Infinity;
    native.sql = async (statement, params, mode) => {
      if (!statement.startsWith('SELECT') && --left === 0) throw new Error('書けない');
      return sql(statement, params, mode);
    };
    const app = createAppShell(native);
    await app.ready;
    await app.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [0, 0, 0, 0], text: false, trivia: false, telemetry: false });
    assert.equal((await app.fromMenu(kokoro)).ok, true);
    assert.equal(await app.tick(), true);
    left = n;
    await app.onClosed(kokoro.window_id).catch(() => {});
    assert.ok(left <= 0);
    assert.equal((await app.fromMenu(rashomon)).ok, true, `${n} 本目`);
    assert.deepEqual((await app.db.getAllSessions()).map((s) => s.read_ms), [20_000]);
  }
});

test('終えるときに書き込みが失敗しても、次に始めるときに前の計測を閉じ、読んだ時間を残す。計測中のものは閉じない', async () => {
  const native = fakeNative();
  const { sql } = native;
  let broken = false;
  native.sql = async (statement, params, mode) => {
    if (broken && !statement.startsWith('SELECT')) throw new Error('書けない');
    return sql(statement, params, mode);
  };
  const app = createAppShell(native);
  await app.ready;
  await app.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [0, 0, 0, 0], text: false, trivia: false, telemetry: false });
  assert.equal((await app.fromMenu(kokoro)).ok, true);
  assert.equal(await app.tick(), true);
  const id = (await app.getCurrent()).session_id;
  assert.equal((await app.fromMenu(rashomon)).ok, false, '計測中に別の本を始めた');
  assert.equal((await app.getCurrent()).session_id, id);
  broken = true;
  await assert.rejects(app.end());
  broken = false;
  assert.equal((await app.fromMenu(rashomon)).ok, true);
  const rows = await app.db.getAllSessions();
  assert.deepEqual(rows.map((r) => [r.session_id, r.read_ms]), [[id, 20_000]]);
});

test('窓を閉じた時刻を渡せば、その時刻で終わる(殻が、閉じたと言えるまで待った分を入れない)', async () => {
  const app = createAppShell(fakeNative());
  await app.onFront(kokoro);
  await app.start();
  await app.onFront(null);
  const { escaped_at } = await app.getCurrent();
  await app.onClosed(11, escaped_at + 500);
  const [rec] = await app.db.getAllSessions();
  assert.deepEqual([rec.reason, rec.away_total_ms], [EndReason.CLOSE, 500]);
});

test('始める → 鼓動 → 離れる → 戻る → 窓を閉じると終わる', async () => {
  const native = fakeNative();
  const app = createAppShell(native);
  await app.onFront(kokoro);
  const s = await app.start();
  assert.equal(s.tab_id, 11);
  assert.equal(s.site, 'books');
  assert.deepEqual(native.calls.slice(0, 3), [['attach', 11, 'string'], ['watchdog', true], ['indicator', true]]);

  assert.equal(await app.tick(), true); // 前にあり、5 秒前に操作
  native.idle = 120; // 2 分操作なし(90 秒を超える)
  assert.equal(await app.tick(), false);
  native.idle = 1;

  await app.onFront(null); // ほかのアプリへ
  assert.equal(await app.tick(), false, '離れている間は数えない');
  assert.equal((await app.getCurrent()).state, 'escaped');
  await app.onFront(kokoro); // 戻る
  assert.equal((await app.getCurrent()).state, 'active');
  assert.equal(await app.tick(), true);

  await app.onClosed(11);
  assert.equal(await app.getCurrent(), null);
  const [rec] = await app.db.getAllSessions();
  assert.equal(rec.reason, EndReason.CLOSE);
  assert.equal(rec.read_ms, 2 * 20_000);
  assert.equal(rec.escapes, 1);
  const types = (await app.db.getEventsBySession(s.session_id)).map((e) => e.type);
  assert.ok(types.includes(EventType.TAB_ESCAPE) && types.includes(EventType.TAB_RETURN));
});

test('めくり(#75): 計測中の窓が前にあるときだけ記録し、本の上の絵に知らせる', async () => {
  const native = fakeNative();
  const app = createAppShell(native);
  await app.onFront(kokoro);
  assert.equal(await app.onTurn(11), false, 'セッションの外のめくりは数えない');
  const s = await app.start();
  native.calls.length = 0;
  assert.equal(await app.onTurn(11), true);
  assert.deepEqual(native.calls, [['send', 11, 'rs_page_turn']]);
  assert.equal(await app.onTurn(12), false, 'ほかの窓のめくりは数えない');
  await app.onFront(null); // 離れている間
  assert.equal(await app.onTurn(11), false);
  await app.onFront(kokoro);
  assert.equal(await app.onTurn(11), true);
  await app.end();
  const turns = (await app.db.getEventsBySession(s.session_id)).filter((e) => e.type === EventType.PAGE_TURN);
  assert.equal(turns.length, 2);
});

test('本の上の絵の設定: デモとめくりの置き場所(既定は余白)', async () => {
  const app = createAppShell(fakeNative());
  assert.deepEqual(await app.overlaySettings(), { demo: false, turn_mode: 'edge' });
  await app.kv.set({ turn_fx_mode: 'full' });
  assert.equal((await app.overlaySettings()).turn_mode, 'full');
});

test('前が本でなければ「読む」は始めない。見張りで窓が消えていたら最後の記録の時点で閉じる', async () => {
  const native = fakeNative();
  const app = createAppShell(native);
  await app.onFront(null);
  await assert.rejects(app.start(), /本を前に出して/);
  await app.onFront(rashomon);
  await app.start();
  native.alive = false;
  await app.onWatchdog();
  assert.equal(await app.getCurrent(), null);
  assert.equal((await app.db.getAllSessions())[0].reason, EndReason.CLOSE);
});

test('画面からの頼みと、本の上の絵からの頼みを分ける(絵からは全消去・θ・開始を受けない)', async () => {
  const native = fakeNative();
  const app = createAppShell(native);
  await app.onFront(kokoro);
  for (const type of [Msg.WIPE_ALL, Msg.SET_THETA, Msg.START_SESSION, Msg.SET_GOAL, Msg.GET_LIBRARY]) {
    assert.deepEqual(await app.fromOverlay({ type }, 11), { ok: false, error: 'forbidden' }, type);
  }
  // 最初の設定の前は「計測しますか?」の「はい」でも始めない
  assert.deepEqual(await app.fromPrompt(11), { ok: false, error: 'forbidden' });
  const done = await app.fromPage({ type: Msg.COMPLETE_ONBOARDING, answers: [2, 2, 1, 0], goal: 'level1', text: false, trivia: false, telemetry: false });
  assert.equal(done.ok, true);
  assert.equal(done.theta_applied, true);
  assert.deepEqual(await app.fromPrompt(11), { ok: true });
  assert.equal((await app.fromPrompt(12)).error, 'ほかの本で計測しています');

  // 生成の依頼は計測中の窓からだけ。本文を送る同意が無ければサーバを呼ばない
  const text = 'あ'.repeat(80);
  assert.equal((await app.fromOverlay({ type: Msg.QUIZ_REQUEST, paragraph_text: text }, 12)).error, 'no-material');
  assert.equal((await app.fromOverlay({ type: Msg.QUIZ_REQUEST, paragraph_text: text }, 11)).error, 'text-off');
  assert.equal((await app.fromOverlay({ type: Msg.TRIVIA_REQUEST, paragraph_text: text }, 11)).error, 'unavailable');
  // 報告は計測中の窓からだけ数える
  await app.fromOverlay({ type: Msg.REPORT, event: EventType.PAGE_TURN, payload: {} }, 12);
  await app.fromOverlay({ type: Msg.REPORT, event: EventType.PAGE_TURN, payload: {} }, 11);

  assert.equal((await app.fromPage({ type: Msg.SET_GOAL, goal: 'level2' })).goal, 'level2');
  await app.fromPage({ type: Msg.END_SESSION, reason: EndReason.MANUAL });
  const lib = await app.fromPage({ type: Msg.GET_LIBRARY });
  assert.equal(lib.ok, true);
  assert.equal(lib.library.length, 1);
  assert.equal(lib.library[0].title, 'こころ');
  // 始めた本は、終えたあとに前へ戻してもたずねない
  await app.onFront(null);
  assert.equal(await app.onFront(kokoro), null);

  assert.equal((await app.fromPage({ type: Msg.WIPE_ALL })).ok, true);
  assert.deepEqual(await app.db.getAllSessions(), []);
  assert.deepEqual(fetched, [], 'サーバを呼んだ');
});

test('アプリの本は本棚に入り、Web の記事には入らない', async () => {
  const app = createAppShell(fakeNative());
  await app.onFront(kokoro);
  await app.start();
  await app.tick();
  await app.end();
  const [page] = await app.db.getAllPages();
  assert.equal(page.url, 'books:こころ');
  assert.equal(isBookPage(page), true);
  assert.equal(isBookPage({ url: 'https://example.com/article' }), false);
  assert.equal(isBookPage({ url: 'https://play.google.com/books/reader?id=abc' }), true);
  assert.equal(isBookPage({ url: `file:${'0a'.repeat(32)}` }), true); // よみりんの窓で開いた本
  assert.equal(isBookPage({ url: 'file:///Users/me/article.html' }), false); // 拡張のごく初期に、手元の HTML を測った記録
  const shelf = await buildBookshelf();
  assert.deepEqual(shelf.map((b) => b.title), ['こころ']);
  assert.equal((await buildLibrary(200)).filter((p) => !isBookPage(p)).length, 0);
});
