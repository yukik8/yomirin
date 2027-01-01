// 記録の表の口(#73)。核はここを通して記録を読み書きする。中身は殻が差し込む ports.db
// (拡張は background/store.js の IndexedDB、アプリは SQLite)。関数の名前と形は store.js と同じ。
// 表と列は docs/design.md §8。

import { ports } from './ports.js';

// まとめて書く。{ events, sessions, pages, readings, state, kv } を、全部入るか何も入らないかで(kv は値が null なら消す)。
// 拡張の kv(chrome.storage)は IndexedDB の外なので、記録の表が入ったあとに書く
export const commit = (...args) => ports.db.commit(...args);
export const appendEvent = (...args) => ports.db.appendEvent(...args);
export const pruneEvents = (...args) => ports.db.pruneEvents(...args);
export const putSession = (...args) => ports.db.putSession(...args);
export const getSession = (...args) => ports.db.getSession(...args);
export const getAllSessions = (...args) => ports.db.getAllSessions(...args);
export const getEventsBySession = (...args) => ports.db.getEventsBySession(...args);
export const getState = (...args) => ports.db.getState(...args);
export const putState = (...args) => ports.db.putState(...args);
export const getPage = (...args) => ports.db.getPage(...args);
export const putPage = (...args) => ports.db.putPage(...args);
export const addQuiz = (...args) => ports.db.addQuiz(...args);
export const getQuizByHash = (...args) => ports.db.getQuizByHash(...args);
export const addQuizAttempt = (...args) => ports.db.addQuizAttempt(...args);
export const getAllPages = (...args) => ports.db.getAllPages(...args);
export const getAllQuizzes = (...args) => ports.db.getAllQuizzes(...args);
export const getAllEvents = (...args) => ports.db.getAllEvents(...args);
export const getAllQuizAttempts = (...args) => ports.db.getAllQuizAttempts(...args);
export const addQuestion = (...args) => ports.db.addQuestion(...args);
export const getAllQuestions = (...args) => ports.db.getAllQuestions(...args);
export const putReading = (...args) => ports.db.putReading(...args);
export const getAllReadings = (...args) => ports.db.getAllReadings(...args);
export const addMark = (...args) => ports.db.addMark(...args);
export const getAllMarks = (...args) => ports.db.getAllMarks(...args);
export const getMemoryItem = (...args) => ports.db.getMemoryItem(...args);
export const putMemoryItem = (...args) => ports.db.putMemoryItem(...args);
export const getAllMemoryItems = (...args) => ports.db.getAllMemoryItems(...args);
export const addRecall = (...args) => ports.db.addRecall(...args);
export const getAllRecalls = (...args) => ports.db.getAllRecalls(...args);
export const wipeAll = (...args) => ports.db.wipeAll(...args);
