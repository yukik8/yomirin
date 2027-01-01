// MV3 Service Worker。
// リスナー登録はすべてこのファイルのトップレベルで同期的に行う(MV3の再起動要件)。
// tabs系のハンドラはsession.jsの中で必ずセッションの存在を確認し、
// セッションが無いときは何も読まず何も書かずに戻る — 「計測はセッション中のみ」。
// セッションが無いときにするのは、Play ブックスの本を開いたタブに「計測しますか?」を出すこと
// (prompt.js の offerStart・#32)だけ。そこでも計測はしない。

import '../shell/ports.js';
import '../shell/db.js';
import { Msg, EndReason } from '../core/events.js';
import { IS_STORE_BUILD } from '../shell/build.js';
import { createHandlers } from '../core/handlers.js';
import {
  onSessionEnded,
  onTabActivated,
  onWindowFocusChanged,
  onTabRemoved,
  onTabUpdated,
  onWatchdog,
  recoverSession,
  WATCHDOG_ALARM,
} from './session.js';
import { offerStart, markAsked, forgetAsked, isPromptSender } from './prompt.js';

/** 拡張自身のページ(popup・ダッシュボード・オンボーディング)からのメッセージか。 */
function fromExtensionPage(sender) {
  return sender.id === chrome.runtime.id && (sender.url ?? '').startsWith(chrome.runtime.getURL(''));
}

// 頼みごとの中身は核(core/handlers.js)。ここは送り元を見分けて渡すだけ
const { handle, sendTelemetryLater } = createHandlers({ store: IS_STORE_BUILD });

// セッションを閉じたあと(終える・タブを閉じた・無操作・取り残されていた、のどれでも)。
// 無操作で閉じたときは「計測しますか?」の印を外す — 席を外して戻り、めくったときにまたたずねる(#32)
onSessionEnded((session, reason) => {
  if (reason === EndReason.IDLE) forgetAsked(session.tab_id).catch(() => {});
  sendTelemetryLater();
});

// 新規インストール時だけオンボーディング(診断+目標選択)を開く。更新では開かない。
// 更新のときは、ページに残った古い content script はもう SW と話せないので、進行中の
// セッションを最後の記録の時点で閉じる。送り待ちがあれば送り直す(版が変わったので hello も)。
chrome.runtime.onInstalled.addListener((details) => {
  if (details.reason === 'install') {
    chrome.tabs.create({ url: chrome.runtime.getURL('src/onboarding/onboarding.html') });
  } else if (details.reason === 'update') {
    recoverSession().finally(sendTelemetryLater);
  }
});

// ブラウザの起動: 前回ブラウザを閉じたときに読んでいたセッションが残っていれば閉じる。送り待ちを送り直す
chrome.runtime.onStartup.addListener(() => {
  recoverSession().finally(sendTelemetryLater);
});

chrome.tabs.onActivated.addListener((activeInfo) => {
  onTabActivated(activeInfo);
});

chrome.windows.onFocusChanged.addListener((windowId) => {
  onWindowFocusChanged(windowId);
});

chrome.tabs.onRemoved.addListener((tabId) => {
  onTabRemoved(tabId);
  forgetAsked(tabId).catch(() => {});
});

// セッションのハンドラのあとで「計測しますか?」を考える: 同じタブで別の本へ移ってセッションが
// 閉じたときも、新しい本でたずねられるように
chrome.tabs.onUpdated.addListener((tabId, changeInfo, tab) => {
  onTabUpdated(tabId, changeInfo).finally(() => offerStart(tabId, changeInfo, tab).catch(() => {}));
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === WATCHDOG_ALARM) onWatchdog();
});

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  handle(msg, {
    // 拡張のページ(popup・ダッシュボード・オンボーディング)からか。content script からは全消去やθの書き換えを受けない
    page: fromExtensionPage(sender),
    // 本の上の絵(content script)からなら、そのタブ。生成の依頼と報告は計測中のタブからだけ受ける
    from: sender.tab?.id ?? null,
    // 「計測しますか?」の「はい」は、Play ブックスのリーダーの最上位のフレームの自分の content script からだけ
    prompted: msg?.type === Msg.START_PROMPTED && isPromptSender(sender, chrome.runtime.id),
    // 始めた本は、終えたあとにめくっても「計測しますか?」とたずねない
    onStarted: (session) => markAsked(session.tab_id, session.page_url),
  }).then(sendResponse);
  return true; // 非同期応答
});
