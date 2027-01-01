// JavaScriptCore(Mac の JSContext・#74)と QuickJS(Android・#78)を素のまま使うときの前置き。ふつうのスクリプト(モジュールではない)で、核をまとめた
// スクリプト(tools/apps/bundle.mjs)より先に読む。核が使う Web の標準の機能のうち、素のままでは無いものを、
// 殻が置く __host の小さな関数の上に作る:
//   setTimeout・clearTimeout       __host.setTimer(id, ms)・__host.clearTimer(id) → 殻が時間に __fireTimer(id) を呼ぶ
//   crypto.randomUUID              __host.uuid()
//   crypto.subtle.digest(SHA-256)  __host.sha256(バイトの配列) → バイトの配列
//   TextEncoder(UTF-8)・AbortController  ここで作る
//   __native.call(method, ...args) __host.call(method, 引数の JSON, 返す, 投げる) → Promise(返事は JSON)
//   __invoke(fn, 引数の JSON, done) 殻から yomirin[fn](...) を呼ぶ。done(エラー, 返事の JSON)
(function (g) {
  'use strict';
  const host = g.__host;

  const timers = new Map();
  let nextTimer = 1;
  g.setTimeout = (fn, ms = 0, ...args) => {
    const id = nextTimer++;
    timers.set(id, () => fn(...args));
    host.setTimer(id, Math.max(0, Number(ms) || 0));
    return id;
  };
  g.clearTimeout = (id) => {
    if (timers.delete(id)) host.clearTimer(id);
  };
  g.__fireTimer = (id) => {
    const fn = timers.get(id);
    if (!fn) return;
    timers.delete(id);
    fn();
  };

  class TextEncoder {
    get encoding() {
      return 'utf-8';
    }
    encode(input = '') {
      const out = [];
      for (const ch of String(input)) {
        let c = ch.codePointAt(0);
        if (c >= 0xd800 && c <= 0xdfff) c = 0xfffd; // 対のない代理
        if (c < 0x80) out.push(c);
        else if (c < 0x800) out.push(0xc0 | (c >> 6), 0x80 | (c & 63));
        else if (c < 0x10000) out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
        else out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
      }
      return new Uint8Array(out);
    }
  }
  g.TextEncoder = TextEncoder;

  const bytesOf = (data) =>
    data instanceof ArrayBuffer ? new Uint8Array(data) : new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
  g.crypto = Object.freeze({
    randomUUID: () => String(host.uuid()),
    subtle: Object.freeze({
      digest: async (algorithm, data) => {
        const name = String(algorithm?.name ?? algorithm).toUpperCase();
        if (name !== 'SHA-256') throw new Error(`${name} は使えない(SHA-256 だけ)`);
        return new Uint8Array(host.sha256(Array.from(bytesOf(data)))).buffer;
      },
    }),
  });

  class AbortSignal {
    constructor() {
      this.aborted = false;
      this.reason = undefined;
      this.onabort = null;
      this._listeners = [];
    }
    addEventListener(type, fn) {
      if (type === 'abort') this._listeners.push(fn);
    }
    removeEventListener(type, fn) {
      this._listeners = this._listeners.filter((f) => f !== fn);
    }
    throwIfAborted() {
      if (this.aborted) throw this.reason;
    }
  }
  class AbortController {
    constructor() {
      this.signal = new AbortSignal();
    }
    abort(reason) {
      const s = this.signal;
      if (s.aborted) return;
      s.aborted = true;
      s.reason = reason ?? Object.assign(new Error('The operation was aborted.'), { name: 'AbortError' });
      const event = { type: 'abort', target: s };
      if (typeof s.onabort === 'function') s.onabort(event);
      for (const fn of s._listeners.splice(0)) fn(event);
    }
  }
  g.AbortController = AbortController;
  g.AbortSignal = AbortSignal;

  g.__native = Object.freeze({
    call: (method, ...args) =>
      new Promise((resolve, reject) =>
        host.call(
          String(method),
          JSON.stringify(args),
          (json) => resolve(json == null ? undefined : JSON.parse(json)),
          (error) => reject(new Error(String(error))),
        ),
      ),
  });

  g.__invoke = (fn, argsJson, done) => {
    Promise.resolve()
      .then(() => g.yomirin[fn](...JSON.parse(argsJson)))
      .then(
        (value) => done(null, JSON.stringify(value === undefined ? null : value)),
        (error) => done(String(error?.message ?? error), null),
      );
  };
})(globalThis);
