// アプリの殻の差し込み口(apps/shared/shell/・#74)。殻の __native.call だけで、核の口(db・kv・env・ui)がそろう。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';

test('__native.call だけで、記録の表・設定・素性・画面からの頼みごとが核の口に入る', async () => {
  const db = new DatabaseSync(':memory:');
  const calls = [];
  globalThis.__yomirin = { version: '0.1.0', store: true, userAgent: 'yomirin-mac' };
  globalThis.__native = {
    call: async (method, ...args) => {
      if (method === 'sql') {
        const [statement, params, mode] = args;
        return mode === 'all' ? db.prepare(statement).all(...params) : db.prepare(statement).run(...params);
      }
      calls.push([method, ...args]);
      return { ok: true };
    },
  };
  await import('../../apps/shared/shell/ports.js');
  await import('../../apps/shared/shell/db.js');
  const { IS_STORE_BUILD } = await import('../../apps/shared/shell/build.js');
  const { ports } = await import('../../extension/src/core/ports.js');
  const { readTelemetryConsent, writeTelemetryConsent } = await import('../../extension/src/core/config.js');

  assert.equal(IS_STORE_BUILD, true);
  assert.equal(ports.env.version(), '0.1.0');
  assert.equal(await readTelemetryConsent(), false);
  await writeTelemetryConsent(true);
  assert.equal(await readTelemetryConsent(), true);
  assert.equal((await ports.db.getState()).theta, 8);
  assert.deepEqual(await ports.ui.send({ type: 'x' }), { ok: true });
  await ports.ui.openPage('onboarding');
  assert.deepEqual(calls, [['ui.send', { type: 'x' }], ['ui.openPage', 'onboarding']]);
});
