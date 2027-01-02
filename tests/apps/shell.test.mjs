// アプリの殻の差し込み口(apps/shared/shell/・#74)。殻の __native.call だけで、核の口(db・kv・env・ui)がそろう。

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { readFileSync } from 'node:fs';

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
  assert.equal(ports.env.app(), 'mac', '名乗らない殻は Mac');
  globalThis.__yomirin = { ...globalThis.__yomirin, app: 'android' };
  assert.equal(ports.env.app(), 'android');
  assert.equal(await readTelemetryConsent(), false);
  await writeTelemetryConsent(true);
  assert.equal(await readTelemetryConsent(), true);
  assert.equal((await ports.db.getState()).theta, 8);
  assert.deepEqual(await ports.ui.send({ type: 'x' }), { ok: true });
  await ports.ui.openPage('onboarding');
  assert.deepEqual(calls, [['ui.send', { type: 'x' }], ['ui.openPage', 'onboarding']]);
});

const page = (name) => readFileSync(new URL(`../../extension/src/${name}/${name}.html`, import.meta.url), 'utf8');

test('案内の言葉は、自分の端末の版だけを見せる', async () => {
  const { showForApp } = await import('../../extension/src/shell/for-app.js');
  const { ports } = await import('../../extension/src/core/ports.js');
  const els = ['extension', 'mac', 'android'].map((app) => ({ dataset: { app }, hidden: true }));
  const was = ports.env;
  for (const app of ['extension', 'mac', 'android']) {
    ports.env = { ...was, app: () => app };
    showForApp({ querySelectorAll: () => els });
    assert.deepEqual(els.filter((e) => !e.hidden).map((e) => e.dataset.app), [app]);
  }
  const both = [{ dataset: { app: 'extension mac' }, hidden: true }];
  for (const app of ['extension', 'mac', 'android']) {
    ports.env = { ...was, app: () => app };
    showForApp({ querySelectorAll: () => both });
    assert.equal(both[0].hidden, app === 'android', '並べて書いた版');
  }
  ports.env = was;
});

test('アプリの画面に、拡張の案内(拡張・ツールバー・画面の右下・ブラウザ)を出さない', () => {
  for (const name of ['onboarding', 'dashboard']) {
    const html = page(name).replace(/<!--[\s\S]*?-->/g, '');
    for (const tag of html.match(/<[^>]*data-app=[^>]*>/g)) assert.match(tag, / hidden>/, `分かるまで見せない: ${tag}`);
    const rest = html.replace(/<(span|p)[^>]*data-app="extension"[^>]*>[\s\S]*?<\/\1>/g, '');
    assert.doesNotMatch(rest, /拡張|ツールバー|画面の右下|ブラウザ/, name);
  }
  const intro = page('onboarding').match(/<p[^>]*data-app="android"[^>]*>([\s\S]*?)<\/p>/)[1];
  assert.match(intro, /補助は、まだありません/, 'Android は、まだ補助を出さない(出せるようになったら戻す・#78)');
  const done = [...page('onboarding').matchAll(/<p[^>]*data-app="android"[^>]*>([\s\S]*?)<\/p>/g)].at(-1)[1];
  for (const word of ['Kindle', 'Google Play ブックス', '許可', 'いま読む本', '見張り']) assert.ok(done.includes(word), word);
});
