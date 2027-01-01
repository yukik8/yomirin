// 拡張の保存先(IndexedDB と chrome.storage)で、書き込みの失敗を見る(#87。中身は tests/lib/session-writes.mjs)。

import { fakeChrome } from './lib/fake-chrome.mjs';
import { fakeIndexedDb } from './lib/fake-idb.mjs';
import { sessionWriteTests } from '../lib/session-writes.mjs';

let copies = 0;
sessionWriteTests('拡張', async () => {
  let at = Infinity;
  let n = 0;
  const write = () => {
    if (++n === at) throw new Error('書けない');
  };
  globalThis.indexedDB = fakeIndexedDb({ beforeWrite: write });
  globalThis.IDBKeyRange = { upperBound: () => null };
  const chrome = fakeChrome();
  const { local } = chrome.storage;
  for (const name of ['set', 'remove']) {
    const real = local[name];
    local[name] = async (arg) => {
      write();
      return real(arg);
    };
  }
  globalThis.chrome = chrome;
  const db = await import(`../../extension/src/background/store.js?copy=${++copies}`);
  return { db, kv: local, atomic: false, fail: (k) => void ((at = k), (n = 0)), writes: () => n };
});
