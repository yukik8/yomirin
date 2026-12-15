// 制御層の state(単一レコード)の形と初期値(#73)。記録の表の中身(拡張は IndexedDB、アプリは SQLite)が、
// 同じ初期値を使う。

import { THETA_MAX } from './config.js';

export const STATE_KEY = 'singleton';

export const DEFAULT_STATE = Object.freeze({
  key: STATE_KEY,
  theta: THETA_MAX, // 連続値[0, THETA_MAX]。Levelは廃止(2026-08-16)
  success_streak: 0,
  fail_streak: 0,
  day: null, // 1日の総変化上限の判定用
  day_start_theta: null,
  diag_answers: null,
  theta0: null, // 診断で置いた θ の初期値(使われ方の要約の hello に載せるだけ。制御器は読まない)
  goal: null, // 週次目標のキー(GOALS)。評価レイヤー専用 — 制御器は読まない
  onboarded_at: null, // 初回診断+目標選択の完了時刻。nullの間はpopupがオンボーディングへ誘導
  updated_at: null,
});

/** 表から読んだ行に初期値を重ねる。無ければ初期値。v1(Level制)からの移行: theta はそのまま生かし、level は無視する。 */
export function withDefaults(row) {
  return row ? { ...DEFAULT_STATE, ...row } : { ...DEFAULT_STATE };
}
