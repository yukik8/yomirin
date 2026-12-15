// セッションの拡張の殻(#73)。状態機械・記録・制御は核(core/session.js)にあり、ここは chrome に触る所だけ:
//   - 本の窓の口(host): タブが Play ブックスの本かを見分け、loader を差し込み、合図を送り、見張りの alarm とバッジを出す
//   - 拡大の口(zoom): background/zoom.js
//   - タブの出来事(切替・フォーカス・閉じる・遷移・再読み込み)を、核の離脱・戻り・めくり・終わりに直す
// タブの出来事も核と同じ1本の列(serial)に並べる(currentSession を古い写しで上書きし合わないように)。
// Service Worker の入口(service-worker.js)は、いままでどおりこのファイルから読む。

import '../chrome/ports.js';
import '../chrome/db.js';
import { EndReason, SessionState } from '../core/events.js';
import { SESSION } from '../core/config.js';
import { installPorts } from '../core/ports.js';
import {
  inner,
  serial,
  startSession,
  startSessionIfIdle,
  endSession,
  onReport as onReportCore,
  onWatchdog,
  recoverSession,
  setTheta,
  getCurrent,
  getBookPosition,
  onSessionEnded,
} from '../core/session.js';
import { applyZoom, retuneZoom, reapplyZoom, restoreZoom, restoreZoomLater, flushZoomRestore } from './zoom.js';

export {
  startSession,
  startSessionIfIdle,
  endSession,
  onWatchdog,
  recoverSession,
  setTheta,
  getCurrent,
  getBookPosition,
  onSessionEnded,
};

export const WATCHDOG_ALARM = 'rs-watchdog';

function domainOf(url) {
  try {
    return new URL(url).hostname;
  } catch {
    return null;
  }
}

/** Google Play ブックスのリーダー(本文は books.googleusercontent.com のフレームの中にある)。 */
function isPlayBooksReader(url) {
  try {
    const u = new URL(url);
    return u.hostname === 'play.google.com' && u.pathname.startsWith('/books/reader');
  } catch {
    return false;
  }
}

/**
 * 「同じ読み物か」を判定するキー。Play ブックスはページを送るたびに pg= が変わるので、
 * 本の id= だけで識別する(ページ送りでセッションを切らない・本ごとに記録を分ける)。
 */
function pageKey(url) {
  if (isPlayBooksReader(url)) {
    const u = new URL(url);
    const id = u.searchParams.get('id');
    if (id) return `${u.origin}${u.pathname}?id=${id}`;
  }
  return url.split('#')[0];
}

/** Play ブックスのタブのタイトル「書名 - Google Play Books」から書名だけを取り出す。 */
function bookTitle(tabTitle) {
  return tabTitle.replace(/\s*[-–—|]\s*Google\s*Play\s*(?:Books|ブックス)\s*$/i, '').trim();
}

const BOOK_FRAME_HOST = 'books.googleusercontent.com';

/**
 * loader を全フレームに入れる。本文のフレームに入ったら true(本文のフレームがまだ無ければ false)。
 * loader は文書ごとに版で二重注入を止めるので、何度入れても1回だけ動く。結果は loader の最後の式(location.hostname)
 */
async function injectLoader(tabId) {
  const results = await chrome.scripting.executeScript({
    target: { tabId, allFrames: true },
    files: ['src/content/loader.js'],
  });
  return results.some((r) => r.result === BOOK_FRAME_HOST);
}

/**
 * 本文のフレームに入るまで、少し待っては loader を入れ直す(#38)。列の外で走らせる(待つ間に報告を止めない)。
 * 待つたびに同じセッションが続いているかを確かめ、終わっていたらやめる。入ったら true。
 */
export async function injectUntilBook(tabId, sessionId, waits = SESSION.injectRetryMs) {
  for (const ms of waits) {
    await new Promise((r) => setTimeout(r, ms));
    const current = await inner.getCurrent();
    if (current?.session_id !== sessionId || current.state === SessionState.ENDED) return false;
    try {
      if (await injectLoader(tabId)) return true;
    } catch {
      return false; // タブが閉じた・別のページへ移った(セッションのハンドラが閉じる)
    }
  }
  return false;
}

/** Play ブックスのタブを、核が読む本の見分けにする(host.open)。本でなければ投げる。 */
async function openTab(tabId) {
  const tab = await chrome.tabs.get(tabId);
  if (!tab.url || !isPlayBooksReader(tab.url)) {
    throw new Error('Play ブックスで本を開いてから押してください');
  }
  const playBooks = isPlayBooksReader(tab.url);
  // 記録層: URL正規化(クエリ・フラグメント除去。Play ブックスは本の id= だけ残す)→ 核が page_id にする
  const u = new URL(tab.url);
  return {
    key: playBooks ? pageKey(tab.url) : u.origin + u.pathname,
    page_url: pageKey(tab.url),
    title: tab.title ? (playBooks && bookTitle(tab.title)) || tab.title : null,
    domain: domainOf(tab.url),
    site: playBooks ? 'play_books' : 'web',
    window_id: tab.windowId,
  };
}

installPorts({
  host: {
    open: openTab,
    // モジュールを直接注入できないためローダーを挟む。Play ブックスは本文が別ドメインのフレームにあるので
    // 全フレームへ入れ、本文のないフレームではローダーが何もせずに戻る。
    // 本文のフレームがまだ無かった(読み込み直後の「計測しますか?」ですぐ「はい」を押した等)ら、列の外で入れ直す
    attach: async (tabId, sessionId) => {
      const inBook = await injectLoader(tabId);
      if (!inBook) injectUntilBook(tabId, sessionId).catch(() => {});
    },
    send: (tabId, msg) => chrome.tabs.sendMessage(tabId, msg),
    alive: (tabId) => chrome.tabs.get(tabId).then(() => true, () => false),
    // 無操作・未復帰の監視。SWが止まってもalarmで起こされる(service-worker.js が onWatchdog を呼ぶ)
    watchdog: (on) =>
      on ? chrome.alarms.create(WATCHDOG_ALARM, { periodInMinutes: 0.5 }) : chrome.alarms.clear(WATCHDOG_ALARM),
    indicator: (on) => chrome.action.setBadgeText({ text: on ? '●' : '' }),
  },
  zoom: {
    apply: applyZoom,
    retune: retuneZoom,
    reapply: reapplyZoom,
    restore: restoreZoom,
    restoreLater: restoreZoomLater,
    flushRestore: flushZoomRestore,
  },
});

/** content scriptからの計測報告。送信元がセッションのタブであることは核が確かめる。 */
export const onReport = async (event, payload, sender) => onReportCore(event, payload, sender.tab?.id);

/** タブ切替。セッションタブへ戻れば復帰、別タブへ移れば離脱。 */
async function onTabActivatedImpl(activeInfo) {
  const session = await inner.getCurrent();
  if (!session || session.state === SessionState.ENDED) return;

  if (activeInfo.tabId === session.tab_id) {
    await inner.returnFromEscape(session);
  } else {
    // 行き先は見ない(tabs 権限を持たないので、Play ブックス以外のタブの URL は読めない)。
    // 行き先が別の Play ブックスのときだけドメインが残る
    let toDomain = null;
    try {
      const tab = await chrome.tabs.get(activeInfo.tabId);
      toDomain = domainOf(tab.url);
    } catch {
      /* 取得できなければ行き先なしで記録 */
    }
    await inner.escape(session, toDomain);
  }
}

/** ウィンドウのフォーカス移動。全ウィンドウ非フォーカス=OSの別アプリへの離脱。 */
async function onWindowFocusChangedImpl(windowId) {
  const session = await inner.getCurrent();
  if (!session || session.state === SessionState.ENDED) return;

  if (windowId === chrome.windows.WINDOW_ID_NONE) {
    await inner.escape(session, null);
    return;
  }
  try {
    const [active] = await chrome.tabs.query({ active: true, windowId });
    if (active?.id === session.tab_id) {
      await inner.returnFromEscape(session);
    } else {
      await inner.escape(session, domainOf(active?.url));
    }
  } catch {
    /* ウィンドウが消えた等は次のイベントに任せる */
  }
}

async function onTabRemovedImpl(tabId) {
  const session = await inner.getCurrent();
  if (!session || tabId !== session.tab_id) return;
  await inner.endSession(EndReason.CLOSE);
}

/**
 * セッションタブ内の別ページへの遷移。v0は1セッション=1記事なので終了扱い。
 * ハッシュだけの変化(記事内の脚注・目次ジャンプ)は遷移とみなさない。
 * Play ブックスのページ送り(pg= の変化)は同じ本の中の移動として、終了ではなく
 * page_turn として記録する。
 */
async function onTabUpdatedImpl(tabId, changeInfo) {
  const session = await inner.getCurrent();
  if (!session || session.state === SessionState.ENDED || tabId !== session.tab_id) return;
  // 同じ本を読み込み直し終えた(#38)。ページに入れていたものを入れ直す
  if (changeInfo.status === 'complete' && session.reloading) {
    await resumeAfterReload(session);
    return;
  }
  let url = changeInfo.url;
  if (!url) {
    // Play ブックスの外へ移ると、host 権限が無いので changeInfo に URL が載らない。
    // 読み込みが始まったらタブの URL を確かめ、読めなければ本から離れたとみなす
    if (changeInfo.status !== 'loading') return;
    try {
      url = (await chrome.tabs.get(tabId)).url ?? null;
    } catch {
      url = null;
    }
    if (url && pageKey(url) === session.page_url) {
      // 同じ本の再読み込み。終わりにはしない。読み込み終わり(status=complete)で入れ直す(#38)
      session.reloading = true;
      await inner.setCurrent(session);
      return;
    }
    if (!url) {
      await inner.endSession(EndReason.CLOSE);
      return;
    }
  }
  if (pageKey(url) === session.page_url) {
    // URL が変わる知らせはページ送りとして扱い、入れ直さない(めくるたびに入れ直すと、本人が途中で変えた
    // 倍率まで掛け直してしまう)。入れ直すのは、URL が変わらない読み込み(再読み込み)だけ(#38)
    if (session.site === 'play_books') await inner.pageTurn(session);
    return;
  }
  await inner.endSession(EndReason.CLOSE);
}

/**
 * 計測中のタブで、同じ本を読み込み直した(再読み込み・#38)。ページに入れていたもの(計測の鼓動・くま・話・
 * ページ表示の見張り)は前の文書と一緒に消え、倍率は Chrome が戻している。同じセッションのまま(θ も数も
 * 引き継ぐ)、倍率を掛け直して loader を入れ直す。入れ直しは列の外で、本文のフレームに入るまで。
 * main.js は resumed_at を見て、開始の合図を「計測を続けています」にする。
 */
async function resumeAfterReload(session) {
  session.reloading = false;
  session.resumed_at = Date.now();
  session.last_event_at = session.resumed_at; // 読み込み直したのは本人の操作。無操作に数えない
  await inner.setCurrent(session);
  const { tab_id: tabId, session_id: sessionId, zoom } = session;
  (async () => {
    await reapplyZoom(tabId, zoom);
    await injectUntilBook(tabId, sessionId, [0, ...SESSION.injectRetryMs]);
  })().catch(() => {});
}

export const onTabActivated = serial(onTabActivatedImpl);
export const onWindowFocusChanged = serial(onWindowFocusChangedImpl);
export const onTabRemoved = serial(onTabRemovedImpl);
export const onTabUpdated = serial(onTabUpdatedImpl);
