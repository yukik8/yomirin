// 核の記録の表と設定の置き場(apps/shared/sqlite-ports.js)が使う、SQL を1本通す口(#74)。
// JS からは sql(statement, params, mode) で呼ばれる。mode が "all" なら行の配列([[列: 値]])、"run" なら
// ["changes": 件数] を返す。値は JSON にできるもの(文字・数・null)だけを通す。
// 表の作り方・鍵・索引は JS 側(sqlite-ports.js)が決める。ここは SQL を流すだけ。

import Foundation
import SQLite3

public enum SQLiteError: Error, CustomStringConvertible, Sendable {
  case open(String)
  case prepare(String, String)
  case step(String, String)
  case bind(String)

  public var description: String {
    switch self {
    case .open(let m): "SQLite を開けない: \(m)"
    case .prepare(let m, let s): "SQL を読めない: \(m) — \(s)"
    case .step(let m, let s): "SQL が通らない: \(m) — \(s)"
    case .bind(let m): "値を渡せない: \(m)"
    }
  }
}

/// SQLite の1つのファイル。呼ぶのは1本の列から(JS の口は1つずつ呼ぶ)。
public final class SQLiteBridge: @unchecked Sendable {
  private var db: OpaquePointer?
  private let lock = NSLock()

  /// path が nil ならメモリの中(テスト用)。
  public init(path: String?) throws {
    let target = path ?? ":memory:"
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    if sqlite3_open_v2(target, &db, flags, nil) != SQLITE_OK {
      let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "?"
      sqlite3_close(db)
      throw SQLiteError.open(message)
    }
    // 書き込みの途中で落ちても壊れないように(WAL)。端末の外へは出さない
    _ = try? execute("PRAGMA journal_mode = WAL", params: [], mode: .run)
  }

  deinit { sqlite3_close(db) }

  public enum Mode: String, Sendable { case all, run }

  /// 1本の SQL を流す。params は文字・数(Int・Double)・真偽・NSNull。
  @discardableResult
  public func execute(_ statement: String, params: [Any], mode: Mode) throws -> Any {
    lock.lock()
    defer { lock.unlock() }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, statement, -1, &stmt, nil) == SQLITE_OK else {
      throw SQLiteError.prepare(errmsg, statement)
    }
    defer { sqlite3_finalize(stmt) }
    for (i, value) in params.enumerated() {
      try bind(stmt, Int32(i + 1), value)
    }
    var rows: [[String: Any]] = []
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_DONE { break }
      guard rc == SQLITE_ROW else { throw SQLiteError.step(errmsg, statement) }
      if mode == .all { rows.append(row(stmt)) }
    }
    return mode == .all ? rows : ["changes": Int(sqlite3_changes(db))]
  }

  /// まとめて書いている途中か(BEGIN から COMMIT・ROLLBACK まで)
  var inTransaction: Bool {
    lock.lock()
    defer { lock.unlock() }
    return sqlite3_get_autocommit(db) == 0
  }

  private var errmsg: String { db.map { String(cString: sqlite3_errmsg($0)) } ?? "?" }

  // SQLite に渡した文字は、呼び終わるまで持っていてもらう(SQLITE_TRANSIENT)
  private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  private func bind(_ stmt: OpaquePointer?, _ index: Int32, _ value: Any) throws {
    let rc: Int32
    switch value {
    case is NSNull:
      rc = sqlite3_bind_null(stmt, index)
    case let b as Bool:
      rc = sqlite3_bind_int64(stmt, index, b ? 1 : 0)
    case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID():
      rc = sqlite3_bind_int64(stmt, index, n.boolValue ? 1 : 0)
    case let i as Int:
      rc = sqlite3_bind_int64(stmt, index, Int64(i))
    case let i as Int64:
      rc = sqlite3_bind_int64(stmt, index, i)
    case let d as Double:
      // JS の数は Double で来る。整数ならそのまま整数で(鍵の比べ方を IndexedDB とそろえる)
      if d.rounded() == d, abs(d) < 9.0e15 {
        rc = sqlite3_bind_int64(stmt, index, Int64(d))
      } else {
        rc = sqlite3_bind_double(stmt, index, d)
      }
    case let s as String:
      rc = sqlite3_bind_text(stmt, index, s, -1, Self.transient)
    default:
      throw SQLiteError.bind("\(type(of: value))")
    }
    if rc != SQLITE_OK { throw SQLiteError.bind(errmsg) }
  }

  private func row(_ stmt: OpaquePointer?) -> [String: Any] {
    var out: [String: Any] = [:]
    for c in 0..<sqlite3_column_count(stmt) {
      let name = String(cString: sqlite3_column_name(stmt, c))
      switch sqlite3_column_type(stmt, c) {
      case SQLITE_INTEGER: out[name] = Int(sqlite3_column_int64(stmt, c))
      case SQLITE_FLOAT: out[name] = sqlite3_column_double(stmt, c)
      case SQLITE_TEXT: out[name] = String(cString: sqlite3_column_text(stmt, c))
      case SQLITE_NULL: out[name] = NSNull()
      default: out[name] = NSNull() // BLOB は使わない
      }
    }
    return out
  }
}

/// 核と画面(ダッシュボードなど)は別の JS から、同じ接続に SQL を流す。核がまとめて書いている途中に画面の書き込みが挟まると、
/// 同じ transaction に入り、核のほうが失敗したときに一緒に戻る(画面には、書けたと返したあとで)。画面の SQL は、核が書き終えるまで待たせる。
/// まとめて書けるのは核だけ(画面に許すと、途中で窓を閉じたときに開いたまま残る)。画面からは、読む・入れる・消す・表を作る、の4種だけを通す。
@MainActor
final class SharedSQL {
  struct OnlyCore: Error { let statement: String }

  private let db: SQLiteBridge
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// 画面の SQL の順番(来た順に流す。待っているものを、あとから来たものが追い越さない)
  private var tickets = (next: 0, serving: 0)

  init(_ db: SQLiteBridge) { self.db = db }

  func core(_ statement: String, params: [Any], mode: SQLiteBridge.Mode) throws -> Any {
    defer { if !db.inTransaction { wake() } }
    return try db.execute(statement, params: params, mode: mode)
  }

  func page(_ statement: String, params: [Any], mode: SQLiteBridge.Mode) async throws -> Any {
    guard statement.firstMatch(of: /(?i)^\s*(select|insert|delete|create)\b/) != nil else { throw OnlyCore(statement: statement) }
    let ticket = tickets.next
    tickets.next += 1
    while db.inTransaction || tickets.serving != ticket { await withCheckedContinuation { waiting.append($0) } } // 起きるまでに、次のまとめ書きが始まっていることがある
    defer {
      tickets.serving += 1
      wake()
    }
    return try db.execute(statement, params: params, mode: mode)
  }

  private func wake() {
    for w in waiting { w.resume() }
    waiting = []
  }
}
