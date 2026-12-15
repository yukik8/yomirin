// 拡張の書き出し(ダッシュボードの「書き出す」の JSON)を、アプリの記録の表に入れる(#74・アーキテクチャの ㉗)。
// - 入れるのは、アプリにまだ読書の記録が無いときだけ(鍵をそのまま使うので、混ぜると鍵がぶつかる)
// - Play ブックスの本は、拡張と同じ鍵(URL のハッシュ)のまま入れる。アプリで読んだ同じ本とそろえるかは決めていない
// - 設定(同意など)は書き出しに入っていない。アプリの「はじめに」で選び直す
// 本文はどこへも送らない(端末の中で表から表へ写すだけ)。

const TABLES = ['sessions', 'events', 'pages', 'readings', 'quizzes', 'quiz_attempts', 'questions', 'marks', 'memory_items', 'recalls'];
const KEY = {
  sessions: 'session_id',
  events: 'id',
  pages: 'page_id',
  readings: 'session_id',
  quizzes: 'quiz_id',
  quiz_attempts: 'attempt_id',
  questions: 'question_id',
  marks: 'mark_id',
  memory_items: 'item_id',
  recalls: 'recall_id',
};

/**
 * @param {{ db: object, restore: (table: string, rows: object[]) => Promise<number> }} store
 * @param {object} data 拡張の書き出し
 * @returns {Promise<{ ok: true, counts: Record<string, number> } | { ok: false, error: string }>}
 */
export async function importExtensionExport(store, data) {
  if (data?.format !== 'reading-scaffold-export') return { ok: false, error: 'not-export' };
  if ((await store.db.getAllSessions()).length > 0) return { ok: false, error: 'not-empty' };
  const tables = {};
  for (const t of TABLES) {
    const rows = data[t] ?? [];
    if (!Array.isArray(rows) || rows.some((r) => !r || typeof r !== 'object' || r[KEY[t]] == null)) {
      return { ok: false, error: `bad-${t}` };
    }
    tables[t] = rows;
  }
  const counts = {};
  for (const t of TABLES) counts[t] = await store.restore(t, tables[t]);
  if (data.state && typeof data.state === 'object') {
    const { key: _key, updated_at: _at, ...state } = data.state;
    await store.db.putState({ ...(await store.db.getState()), ...state });
  }
  return { ok: true, counts };
}
