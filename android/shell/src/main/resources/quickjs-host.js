// QuickJS に殻(CoreHost.kt)が置く小さな関数の上に、前置き(apps/shared/shell/jsc-prelude.js)が使う __host を作る(#78)。
// Kotlin へは JS の関数を渡さず、番号で対にする: __ask(番号, 何を, 引数の JSON) → あとで __reply(番号, 返事の JSON, エラー)。
(function (g) {
  'use strict';
  const { __setTimer, __clearTimer, __uuid, __sha256, __ask, __done } = g;
  const asked = new Map();
  let next = 1;
  g.__host = Object.freeze({
    setTimer: (id, ms) => void __setTimer(id, ms),
    clearTimer: (id) => void __clearTimer(id),
    uuid: () => __uuid(),
    sha256: (bytes) => __sha256(bytes.join(',')).split(',').map(Number),
    call: (method, args, resolve, reject) => {
      const id = next++;
      asked.set(id, [resolve, reject]);
      __ask(id, method, args);
    },
  });
  g.__reply = (id, json, error) => {
    const pair = asked.get(id);
    if (!pair) return;
    asked.delete(id);
    if (error == null) pair[0](json);
    else pair[1](error);
  };
  g.__start = (id, fn, args) => g.__invoke(fn, args, (error, json) => void __done(id, error ?? null, json ?? null));
})(globalThis);
undefined;
