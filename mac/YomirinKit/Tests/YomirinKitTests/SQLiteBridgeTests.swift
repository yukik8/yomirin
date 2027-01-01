import Foundation
import Testing
@testable import YomirinKit

@Suite("SQL を1本通す口")
struct SQLiteBridgeTests {
  @Test("行を返す・件数を返す・値の型を保つ")
  func roundTrip() throws {
    let db = try SQLiteBridge(path: nil)
    try db.execute("CREATE TABLE t (k INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT NOT NULL)", params: [], mode: .run)
    let ins = try db.execute("INSERT INTO t (v) VALUES (?) RETURNING k", params: [#"{"a":1.5,"b":"字"}"#], mode: .all) as! [[String: Any]]
    #expect(ins.first?["k"] as? Int == 1)
    let rows = try db.execute("SELECT k, json_extract(v, '$.a') AS a, json_extract(v, '$.b') AS b, NULL AS n FROM t", params: [], mode: .all) as! [[String: Any]]
    #expect(rows.count == 1)
    #expect(rows[0]["a"] as? Double == 1.5)
    #expect(rows[0]["b"] as? String == "字")
    #expect(rows[0]["n"] is NSNull)
    let del = try db.execute("DELETE FROM t WHERE k = ?", params: [1.0], mode: .run) as! [String: Any]
    #expect(del["changes"] as? Int == 1)
  }

  @Test("JS の整数の Double は整数として比べる")
  func integerDoubles() throws {
    let db = try SQLiteBridge(path: nil)
    try db.execute("CREATE TABLE t (k TEXT PRIMARY KEY, v TEXT)", params: [], mode: .run)
    try db.execute("INSERT INTO t VALUES ('x', '{\"n\":5}')", params: [], mode: .run)
    let rows = try db.execute("SELECT k FROM t WHERE json_extract(v, '$.n') = ?", params: [5.0], mode: .all) as! [[String: Any]]
    #expect(rows.count == 1)
  }

  @Test("核がまとめて書いている間、画面の SQL は待つ。続けて次のまとめ書きが始まっても、途中には入らない。画面はまとめて書けない")
  @MainActor func pageWaits() async throws {
    let db = try SQLiteBridge(path: nil), sql = SharedSQL(db)
    let core = { (s: String) in _ = try sql.core(s, params: [], mode: .run) }
    try core("CREATE TABLE t (v TEXT)")
    try core("BEGIN")
    try core("INSERT INTO t VALUES ('核1')")
    var seen: [String]?
    let page = Task {
      _ = try await sql.page("INSERT INTO t VALUES ('画面')", params: [], mode: .run)
      seen = (try await sql.page("SELECT v FROM t ORDER BY rowid", params: [], mode: .all) as! [[String: Any]]).map { $0["v"] as! String }
    }
    for _ in 0..<20 { await Task.yield() }
    #expect(seen == nil)
    try core("ROLLBACK")
    try core("BEGIN") // 起きる前に次が始まる
    try core("INSERT INTO t VALUES ('核2')")
    for _ in 0..<20 { await Task.yield() }
    #expect(seen == nil)
    try core("COMMIT")
    try await page.value
    #expect(seen == ["核2", "画面"])
    for s in ["BEGIN", " begin immediate", "SAVEPOINT a", "ROLLBACK"] {
      await #expect(throws: SharedSQL.OnlyCore.self) { try await sql.page(s, params: [], mode: .run) }
    }
  }

  @Test("読めない SQL は投げる")
  func errors() throws {
    let db = try SQLiteBridge(path: nil)
    #expect(throws: SQLiteError.self) { try db.execute("SELEC 1", params: [], mode: .all) }
  }
}
