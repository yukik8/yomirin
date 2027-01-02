// アプリ(Mac・Android)の記録の表(db の口)と、小さな値の置き場(kv の口)を、SQLite の上に作る(#74)。
// 殻が出すのは SQL を1本通す口だけ: sql(statement, params, mode) → mode 'all' なら行の配列、'run' なら
// { changes }。表の作り方・鍵・索引・並び順はここで決めるので、Mac と Android で同じになる。
//
// 拡張の IndexedDB(extension/src/background/store.js)と同じ関数・同じ振る舞いにする:
//   - 置き場ごとに1つの表。行は JSON のまま v に入れ、鍵を k に置く(IndexedDB の object store と同じ)
//   - 鍵を自動で振る置き場(events・quizzes …)は、読むときに鍵の項目(id・quiz_id …)を行に入れて返す
//   - getAll は鍵の順、索引で引くときは索引の値の順(同じ値なら鍵の順)
// 値は JSON で通すので、undefined の項目は消え、NaN・Infinity は null になる(記録は数・文字・真偽・null だけ)。

import { TM_FORGET_KEY } from '../../extension/src/core/config.js';
import { STATE_KEY, withDefaults } from '../../extension/src/core/state.js';

/** 置き場の鍵と索引(IndexedDB v5 と同じ。extension/src/background/store.js の openDb)。 */
export const STORES = {
  events: { key: 'id', auto: true, indexes: { by_session: 'session_id', by_t: 't' } },
  sessions: { key: 'session_id', indexes: { by_date: 'date' } },
  state: { key: 'key' },
  pages: { key: 'page_id', indexes: { by_last_read: 'last_read_at' } },
  quizzes: { key: 'quiz_id', auto: true, indexes: { by_page: 'page_id', by_hash: 'paragraph_hash' } },
  quiz_attempts: { key: 'attempt_id', auto: true, indexes: { by_quiz: 'quiz_id', by_page: 'page_id' } },
  questions: { key: 'question_id', auto: true, indexes: { by_page: 'page_id' } },
  readings: { key: 'session_id', indexes: { by_page: 'page_id', by_started: 'started_at' } },
  marks: { key: 'mark_id', auto: true, indexes: { by_page: 'page_id' } },
  memory_items: { key: 'item_id', indexes: { by_due: 'due', by_page: 'page_id' } },
  recalls: { key: 'recall_id', auto: true, indexes: { by_item: 'item_id', by_page: 'page_id' } },
};

const KV_TABLE = 'kv';
const field = (name) => `json_extract(v, '$.${name}')`;

/** 表と索引を作る SQL(何度流してもよい)。 */
export function schema() {
  const out = [];
  for (const [name, s] of Object.entries(STORES)) {
    out.push(
      s.auto
        ? `CREATE TABLE IF NOT EXISTS "${name}" (k INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT NOT NULL)`
        : `CREATE TABLE IF NOT EXISTS "${name}" (k TEXT PRIMARY KEY, v TEXT NOT NULL)`,
    );
    for (const [index, path] of Object.entries(s.indexes ?? {})) {
      out.push(`CREATE INDEX IF NOT EXISTS "${name}_${index}" ON "${name}" (${field(path)}, k)`);
    }
  }
  out.push(`CREATE TABLE IF NOT EXISTS "${KV_TABLE}" (k TEXT PRIMARY KEY, v TEXT NOT NULL)`);
  return out;
}

/**
 * @param {(statement: string, params: unknown[], mode: 'all' | 'run') => Promise<any>} sql - 殻の SQL の口
 * @returns {{ db: object, kv: object, ready: Promise<void>, restore: Function }} installPorts にそのまま渡せる db と kv。
 *   restore(表ごとの行, 状態) は行の鍵のまま入れる(拡張の書き出しの取り込み・apps/shared/import.js)
 */
export function sqlitePorts(sql) {
  let ready = null;
  const init = () =>
    (ready ??= (async () => {
      for (const statement of schema()) await sql(statement, [], 'run');
    })().catch((err) => {
      ready = null;
      throw err;
    }));
  // まとめて書いている間(BEGIN〜COMMIT)は、ほかの読み書きを待たせる。殻の SQL は1本の接続なので、間に来た書き込みは
  // 同じ transaction に入り、失敗したときに一緒に戻ってしまう
  let busy = Promise.resolve();
  // まとめ書きが失敗し、戻すのにも失敗した(開いたままかもしれない)。次の読み書きの前に戻す。戻せない間は、読み書きを断る
  // (開いたままの所へ書くと、書けたと返したものが、あとで一緒に戻る)
  let stuck = false;
  async function rollback() {
    stuck = true;
    try {
      await sql('ROLLBACK', [], 'run');
    } catch (err) {
      // SQLite が自分で戻していれば、ROLLBACK は失敗する。BEGIN が通れば、もう開いていない
      await sql('BEGIN', [], 'run').catch(() => {
        throw err;
      });
      await sql('ROLLBACK', [], 'run');
    }
    stuck = false;
  }
  const open = async (statement, params, mode) => {
    await init();
    for (let seen = null; seen !== busy || stuck; ) {
      seen = busy;
      await seen;
      if (stuck && seen === busy) {
        const mended = rollback();
        busy = mended.catch(() => {});
        await mended;
      }
    }
    return sql(statement, params, mode);
  };
  /** fn(raw) の書き込みを1つの transaction にする。raw は待たずに流す口。失敗したら全部戻す。 */
  function together(fn) {
    const before = busy;
    const result = (async () => {
      await init();
      await before;
      if (stuck) await rollback();
      await sql('BEGIN', [], 'run');
      try {
        const out = await fn(sql);
        await sql('COMMIT', [], 'run');
        return out;
      } catch (err) {
        await rollback().catch(() => {});
        throw err;
      }
    })();
    busy = result.then(
      () => {},
      () => {},
    );
    return result;
  }
  const all = (statement, params = [], via = open) => via(statement, params, 'all');
  const run = (statement, params = [], via = open) => via(statement, params, 'run');

  const rowOf = (name) => (r) => {
    const value = JSON.parse(r.v);
    if (STORES[name].auto) value[STORES[name].key] = Number(r.k);
    return value;
  };

  /** add(IndexedDB の add): 鍵を振るか、行の鍵で入れる。鍵を返す。 */
  async function add(name, value, via) {
    const s = STORES[name];
    if (s.auto) {
      const { [s.key]: given, ...rest } = value;
      // 鍵を持った行(書き出しから取り込むとき)はその鍵で入れる。同じ鍵があれば失敗する(IndexedDB の add と同じ)
      const [r] =
        given == null
          ? await all(`INSERT INTO "${name}" (v) VALUES (?) RETURNING k`, [JSON.stringify(rest)], via)
          : await all(`INSERT INTO "${name}" (k, v) VALUES (?, ?) RETURNING k`, [Number(given), JSON.stringify(rest)], via);
      return Number(r.k);
    }
    await run(`INSERT INTO "${name}" (k, v) VALUES (?, ?)`, [String(value[s.key]), JSON.stringify(value)], via);
    return value[s.key];
  }

  /** put(IndexedDB の put): 鍵が同じなら置き換える。鍵を返す。 */
  async function put(name, value, via) {
    const s = STORES[name];
    if (s.auto && value[s.key] == null) return add(name, value, via);
    const k = s.auto ? Number(value[s.key]) : String(value[s.key]);
    const v = s.auto ? (({ [s.key]: _drop, ...rest }) => rest)(value) : value;
    await run(`INSERT INTO "${name}" (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v`, [
      k,
      JSON.stringify(v),
    ], via);
    return value[s.key];
  }

  async function get(name, key, via) {
    const [r] = await all(`SELECT k, v FROM "${name}" WHERE k = ?`, [STORES[name].auto ? Number(key) : String(key)], via);
    return r ? rowOf(name)(r) : null;
  }

  async function getAll(name) {
    return (await all(`SELECT k, v FROM "${name}" ORDER BY k`)).map(rowOf(name));
  }

  async function byIndex(name, index, value, { first = false } = {}) {
    const path = STORES[name].indexes[index];
    const rows = await all(
      `SELECT k, v FROM "${name}" WHERE ${field(path)} = ? ORDER BY ${field(path)}, k${first ? ' LIMIT 1' : ''}`,
      [value],
    );
    return rows.map(rowOf(name));
  }

  const stateRow = (state) => ({ ...state, key: STATE_KEY, updated_at: Date.now() });

  const db = {
    /** まとめて書く(#87)。記録の表も kv も1つの transaction なので、全部入るか何も入らない。kv は値が null なら消す。 */
    commit: ({ events = [], sessions = [], pages = [], readings = [], state = null, kv: items = {} }) =>
      together(async (via) => {
        for (const row of events) await add('events', row, via);
        for (const row of sessions) await put('sessions', row, via);
        for (const row of pages) await put('pages', row, via);
        for (const row of readings) await put('readings', row, via);
        if (state) await put('state', stateRow(state), via);
        for (const [k, v] of Object.entries(items)) await (v === null ? dropKey(k, via) : setKey(k, v, via));
      }),
    // 計測層
    appendEvent: (sessionId, type, payload, t = Date.now()) => add('events', { session_id: sessionId, t, type, payload }),
    pruneEvents: async (before, types) => {
      const kinds = [...new Set(types)];
      if (kinds.length === 0) return;
      await run(
        `DELETE FROM "events" WHERE ${field('t')} < ? AND ${field('type')} IN (${kinds.map(() => '?').join(', ')})`,
        [before, ...kinds],
      );
    },
    putSession: (session) => put('sessions', session),
    getSession: (sessionId) => get('sessions', sessionId),
    getAllSessions: () => getAll('sessions'),
    getEventsBySession: (sessionId) => byIndex('events', 'by_session', sessionId),
    // 制御層
    getState: async () => withDefaults(await get('state', STATE_KEY)),
    putState: (state) => put('state', stateRow(state)),
    // 記録層
    getPage: (pageId) => get('pages', pageId),
    putPage: (page) => put('pages', page),
    addQuiz: (quiz) => add('quizzes', quiz),
    getQuizByHash: async (hash) => (await byIndex('quizzes', 'by_hash', hash, { first: true }))[0] ?? null,
    addQuizAttempt: (attempt) => add('quiz_attempts', attempt),
    getAllPages: () => getAll('pages'),
    getAllQuizzes: () => getAll('quizzes'),
    getAllEvents: () => getAll('events'),
    getAllQuizAttempts: () => getAll('quiz_attempts'),
    addQuestion: (question) => add('questions', question),
    getAllQuestions: () => getAll('questions'),
    putReading: (reading) => put('readings', reading),
    getAllReadings: () => getAll('readings'),
    // 記憶層
    addMark: (mark) => add('marks', mark),
    getAllMarks: () => getAll('marks'),
    getMemoryItem: (itemId) => get('memory_items', itemId),
    putMemoryItem: (item) => put('memory_items', item),
    getAllMemoryItems: () => getAll('memory_items'),
    addRecall: (recall) => add('recalls', recall),
    getAllRecalls: () => getAll('recalls'),
    // 削除: 記録の表も、設定の置き場も全部消す。サーバの行を消してほしい ID だけは残す(拡張の wipeAll と同じ)
    wipeAll: async () => {
      for (const name of Object.keys(STORES)) await run(`DELETE FROM "${name}"`);
      await run(`DELETE FROM "${KV_TABLE}" WHERE k <> ?`, [TM_FORGET_KEY]);
    },
  };

  const keysOf = async (keys) =>
    keys == null
      ? (await all(`SELECT k FROM "${KV_TABLE}" ORDER BY k`)).map((r) => r.k)
      : Array.isArray(keys)
        ? keys
        : [keys];

  const setKey = (k, v, via) =>
    run(`INSERT INTO "${KV_TABLE}" (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v`, [k, JSON.stringify(v)], via);
  const dropKey = (k, via) => run(`DELETE FROM "${KV_TABLE}" WHERE k = ?`, [String(k)], via);

  const kv = {
    get: async (keys) => {
      const want = await keysOf(keys);
      const out = {};
      for (const k of want) {
        const [r] = await all(`SELECT v FROM "${KV_TABLE}" WHERE k = ?`, [String(k)]);
        if (r) out[k] = JSON.parse(r.v);
      }
      return out;
    },
    set: async (items) => {
      for (const [k, v] of Object.entries(items)) {
        // undefined は JSON にならない(chrome.storage も undefined の値は置かない)
        if (v === undefined) continue;
        await setKey(k, v);
      }
    },
    remove: async (keys) => {
      for (const k of await keysOf(keys)) await dropKey(k);
    },
    clear: () => run(`DELETE FROM "${KV_TABLE}"`),
  };

  /**
   * 行の鍵のまま、まとめて入れる(同じ鍵は置き換える)。表も状態も1つの transaction なので、途中で失敗しても・アプリが落ちても
   * 何も残らない。表ごとの入れた数を返す。
   * @param {Record<string, object[]>} tables @param {object | null} state いまの状態に重ねる分
   */
  async function restore(tables, state = null) {
    for (const name of Object.keys(tables)) {
      if (!STORES[name] || name === 'state') throw new Error(`入れられない表: ${name}`);
    }
    await together(async (via) => {
      for (const [name, rows] of Object.entries(tables)) for (const row of rows) await put(name, row, via);
      if (state) await put('state', stateRow({ ...withDefaults(await get('state', STATE_KEY, via)), ...state }), via);
    });
    return Object.fromEntries(Object.entries(tables).map(([name, rows]) => [name, rows.length]));
  }

  return { db, kv, ready: init(), restore };
}
