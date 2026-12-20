// 核の fetch を、殻の通信(Mac は URLSession)に通す(#74)。核を動かす JSContext には fetch が無い。WebView からでも
// yomirin://app からサーバへ直に送ると CORS で断られる(サーバは chrome-extension:// にだけ返す)ので、サーバは変えずに
// 殻から送る。殻はよみりんのサーバ以外へは送らない(送り先の許可の表は殻が持つ。mac/Sources/YomirinKit/ServerFetch.swift)。
// 核が使う分だけ: method・headers(素のオブジェクト)・文字列の body・signal(切れたら AbortError)。
// 返事は Response の核が使う分(ok・status・headers.get・json()・text())。Headers・Response・DOMException が無い所でも動く。

import { call } from './native.js';

const abortError = () => Object.assign(new Error('The operation was aborted.'), { name: 'AbortError' });

function response(status, headers, body) {
  const h = Object.fromEntries(Object.entries(headers ?? {}).map(([k, v]) => [k.toLowerCase(), String(v)]));
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: (name) => h[String(name).toLowerCase()] ?? null },
    text: async () => body ?? '',
    json: async () => JSON.parse(body ?? ''),
  };
}

export async function nativeFetch(input, init = {}) {
  const signal = init.signal;
  if (signal?.aborted) throw abortError();
  const headers = {};
  for (const [k, v] of Object.entries(init.headers ?? {})) headers[k.toLowerCase()] = String(v);
  const req = {
    url: String(input?.url ?? input),
    method: String(init.method ?? 'GET').toUpperCase(),
    headers,
    body: init.body == null ? null : String(init.body),
  };
  const pending = call('fetch', req);
  const res = signal
    ? await Promise.race([
        pending,
        new Promise((_, reject) => signal.addEventListener('abort', () => reject(abortError()), { once: true })),
      ])
    : await pending;
  const status = Number(res?.status) || 0;
  if (status < 200 || status > 599) throw new TypeError('Failed to fetch');
  return response(status, res.headers, res.body);
}
