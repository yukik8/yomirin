// 核の fetch を、殻の通信(Mac は URLSession)に通す(#74)。WebView の yomirin://app からサーバへ直に送ると CORS で
// 断られる(サーバは chrome-extension:// にだけ返す)ので、サーバは変えずに殻から送る。殻はよみりんのサーバ以外へは
// 送らない(送り先の許可の表は殻が持つ。mac/Sources/YomirinKit/ServerFetch.swift)。
// 核が使う分だけ: method・headers・文字列の body・signal(切れたら AbortError)。返事は Response。

import { call } from './native.js';

const NULL_BODY = new Set([101, 103, 204, 205, 304]);

const aborted = () => new DOMException('The operation was aborted.', 'AbortError');

export async function nativeFetch(input, init = {}) {
  const signal = init.signal;
  if (signal?.aborted) throw aborted();
  const req = {
    url: String(input?.url ?? input),
    method: String(init.method ?? 'GET').toUpperCase(),
    headers: Object.fromEntries(new Headers(init.headers ?? {})),
    body: init.body == null ? null : String(init.body),
  };
  const pending = call('fetch', req);
  const res = signal
    ? await Promise.race([
        pending,
        new Promise((_, reject) => signal.addEventListener('abort', () => reject(aborted()), { once: true })),
      ])
    : await pending;
  const status = Number(res?.status) || 0;
  if (status < 200 || status > 599) throw new TypeError('Failed to fetch');
  return new Response(NULL_BODY.has(status) ? null : (res.body ?? ''), { status, headers: res.headers ?? {} });
}
