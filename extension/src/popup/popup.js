import '../chrome/ports.js';
import '../chrome/db.js';
import { Msg } from '../core/events.js';
import { getPage } from '../background/store.js';
import { addClaim } from '../core/memory.js';
import { bearImg, showBear } from '../content/bear.js';

const $ = (id) => document.getElementById(id);

function send(type, extra = {}) {
  return chrome.runtime.sendMessage({ type, ...extra });
}

// 案内役のくま(docs/style.md §6)。状態で絵が替わるだけで、動かない・育たない・要求しない:
// はじめ=正面 / ふだん=読む / 計測中=集中中 / 終えた直後=本の上で寝る / 記録がまだ無い=箱の中
const mascot = (pose) => showBear($('mascot'), pose);
mascot('read');
$('empty').insertAdjacentHTML('afterbegin', bearImg('box', 'empty-bear'));

function showError(message) {
  $('error').textContent = message;
  $('error').hidden = false;
}

// 開始は必ずユーザージェスチャー。popupを開いた時点でactiveTabが付与されている。
$('start').addEventListener('click', async () => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  const res = await send(Msg.START_SESSION, { tabId: tab.id });
  if (res?.ok) {
    window.close();
  } else {
    showError(res?.error ?? '開始できませんでした');
  }
});

$('end').addEventListener('click', async () => {
  const res = await send(Msg.END_SESSION, { reason: 'manual' });
  if (!res?.ok) {
    showError(res?.error ?? '終了できませんでした');
    return;
  }
  // 記憶の層: 成功セッションの終わりに一度だけ、主張を残すカード(本の読書だけ)
  const ended = res.session;
  if (ended?.success && ended.site === 'play_books' && ended.page_id) {
    await showClaimCard(ended);
  } else {
    window.close();
  }
});

let claimFor = null;
async function showClaimCard(ended) {
  claimFor = { page_id: ended.page_id, session_id: ended.session_id };
  const page = await getPage(ended.page_id).catch(() => null);
  $('claim-title').textContent = page?.title ? `『${page.title}』` : '';
  $('controls').hidden = true;
  $('mirror').hidden = true;
  $('library-sec').hidden = true;
  $('claim').hidden = false;
  mascot('sleep-book');
  $('claim-text').focus();
}

async function saveClaim() {
  const text = $('claim-text').value.trim();
  if (!text || !claimFor) {
    window.close();
    return;
  }
  try {
    await addClaim({ ...claimFor, text });
  } catch {
    /* 残せなくても読書は終わっている。静かに閉じる */
  }
  window.close();
}
$('claim-save').addEventListener('click', saveClaim);
$('claim-text').addEventListener('keydown', (e) => {
  if (e.key === 'Enter' && !e.isComposing) saveClaim();
});
$('claim-skip').addEventListener('click', () => window.close());

$('open-dashboard').addEventListener('click', () => {
  chrome.tabs.create({ url: chrome.runtime.getURL('src/dashboard/dashboard.html') });
});

$('open-onboarding').addEventListener('click', () => {
  chrome.tabs.create({ url: chrome.runtime.getURL('src/onboarding/onboarding.html') });
  window.close();
});

function drawChart(weeks) {
  const chart = $('chart');
  chart.textContent = '';
  const peak = Math.max(...weeks.map((w) => w.unassisted_min + w.assisted_min), 1);
  for (const w of weeks) {
    const col = document.createElement('div');
    col.className = 'col';

    const bar = document.createElement('div');
    bar.className = 'bar';
    const un = document.createElement('div');
    un.className = 'unassisted';
    un.style.height = `${(w.unassisted_min / peak) * 100}%`;
    const as = document.createElement('div');
    as.className = 'assisted';
    as.style.height = `${(w.assisted_min / peak) * 100}%`;
    bar.append(as, un);

    const value = document.createElement('span');
    value.className = 'value';
    const total = w.unassisted_min + w.assisted_min;
    value.textContent = total > 0 ? `${w.unassisted_min}` : '';

    const label = document.createElement('span');
    label.className = 'label';
    label.textContent = w.label;

    col.append(value, bar, label);
    chart.append(col);
  }
}

function shortDate(t) {
  if (!t) return '';
  const d = new Date(t);
  return `${d.getMonth() + 1}/${d.getDate()}`;
}

function drawLibrary(items) {
  const list = $('library');
  list.textContent = '';
  for (const item of items) {
    const li = document.createElement('li');
    li.title = item.url;

    const title = document.createElement('span');
    title.className = 'lib-title';
    title.textContent = item.title || item.domain;

    const meta = document.createElement('span');
    meta.className = 'lib-meta';
    const parts = [shortDate(item.last_read_at), item.domain, `${item.total_read_min}分`];
    if (item.best_completion_pct > 0) parts.push(`${item.best_completion_pct}%`);
    if (item.quiz.total > 0) parts.push(`クイズ ${item.quiz.correct}/${item.quiz.total}`);
    meta.textContent = parts.filter(Boolean).join(' · ');

    li.append(title, meta);
    // 記録は資産: クリックで読み直せる
    li.addEventListener('click', () => chrome.tabs.create({ url: item.url }));
    list.append(li);
  }
}

async function render() {
  const status = await send(Msg.GET_STATUS);

  // 診断+目標選択が済んでいなければ、通常UIの代わりに設定への誘導だけを出す。
  // (進行中セッションがある場合は例外 — 終了ボタンを奪わない)
  const onboarded = Boolean(status?.state?.onboarded_at);
  if (!onboarded && !status?.session) {
    mascot('front');
    $('onboard').hidden = false;
    $('controls').hidden = true;
    $('mirror').hidden = true;
    return;
  }

  const session = status?.session ?? null;
  mascot(session ? 'focus' : 'read');
  $('start').hidden = Boolean(session);
  $('end').hidden = !session;
  $('status').hidden = !session;
  if (session) {
    const min = Math.round(session.read_ms / 60_000);
    $('status').textContent = `計測中: ${session.domain}(${min}分)`;
  }

  const res = await send(Msg.GET_MIRROR);
  if (!res?.ok) return;
  const mirror = res.mirror;

  const hasData = mirror.total_sessions > 0;
  $('empty').hidden = hasData;
  $('chart').hidden = !hasData;
  if (hasData) drawChart(mirror.weeks);

  const lib = await send(Msg.GET_LIBRARY);
  const items = lib?.ok ? lib.library : [];
  $('library-sec').hidden = items.length === 0;
  if (items.length > 0) drawLibrary(items);

  $('sessions').textContent = String(mirror.this_week.sessions);
  $('read-min').textContent = `${mirror.this_week.read_min}分`;
  $('escape-rate').textContent =
    mirror.this_week.escape_rate === null
      ? '—'
      : `${Math.round(mirror.this_week.escape_rate * 100)}%`;
}

render();
