// テスト用の IndexedDB(background/store.js が使う分だけ)。transaction は1本ずつ走り、途中の1つが失敗したら全部戻す。
// beforeWrite(置き場, 動作) が投げると、その書き込みを失敗させる。

export function fakeIndexedDb({ beforeWrite = () => {} } = {}) {
  const stores = new Map();
  let chain = Promise.resolve();
  const later = (fn) => void setImmediate(fn);

  function storeApi(name, t) {
    const s = stores.get(name);
    const ask = (fn) => {
      const req = {};
      t.ops.push({ req, fn });
      return req;
    };
    const write = (kind, row, replace) =>
      ask(() => {
        beforeWrite(name, kind);
        const value = structuredClone(row);
        if (s.auto && value[s.keyPath] == null) value[s.keyPath] = s.next++;
        const key = value[s.keyPath];
        if (!replace && s.rows.has(key)) throw new Error('ConstraintError');
        s.rows.set(key, value);
        return key;
      });
    const all = () => [...s.rows.values()].map((r) => structuredClone(r));
    return {
      createIndex: (index, path) => void (s.indexes[index] = path),
      add: (row) => write('add', row, false),
      put: (row) => write('put', row, true),
      get: (key) => ask(() => structuredClone(s.rows.get(key))),
      getAll: () => ask(all),
      clear: () => ask(() => void s.rows.clear()),
      index: (index) => ({
        get: (key) => ask(() => all().find((r) => r[s.indexes[index]] === key)),
        getAll: (key) => ask(() => all().filter((r) => r[s.indexes[index]] === key)),
        openCursor: () => ask(() => null),
      }),
    };
  }

  function transaction(names, mode) {
    const list = [names].flat();
    for (const n of list) if (!stores.has(n)) throw new Error(`NotFoundError: ${n}`);
    const t = { ops: [], error: null, aborted: false, abort: () => void (t.aborted = true) };
    t.objectStore = (n) => {
      if (!list.includes(n)) throw new Error(`NotFoundError: ${n}`);
      return storeApi(n, t);
    };
    const before = () => list.map((n) => [n, new Map(stores.get(n).rows)]);
    chain = chain.then(async () => {
      const saved = before();
      const undo = () => saved.forEach(([n, rows]) => void (stores.get(n).rows = rows));
      for (let op = t.ops.shift(); op && !t.aborted; op = t.ops.shift()) {
        try {
          op.req.result = op.fn();
        } catch (err) {
          undo();
          op.req.error = t.error = err;
          t.onerror?.();
          t.onabort?.();
          return;
        }
        op.req.onsuccess?.();
        await null;
      }
      if (t.aborted) {
        undo();
        t.onabort?.();
      } else t.oncomplete?.();
    });
    void mode;
    return t;
  }

  const db = {
    objectStoreNames: { contains: (n) => stores.has(n) },
    createObjectStore: (name, { keyPath, autoIncrement = false }) => {
      stores.set(name, { keyPath, auto: autoIncrement, next: 1, rows: new Map(), indexes: {} });
      return storeApi(name, { ops: [] });
    },
    transaction,
    close: () => {},
  };
  return {
    rows: (name) => [...(stores.get(name)?.rows.values() ?? [])],
    open: () => {
      const req = { result: db };
      later(() => {
        if (stores.size === 0) req.onupgradeneeded?.();
        req.onsuccess?.();
      });
      return req;
    },
  };
}
