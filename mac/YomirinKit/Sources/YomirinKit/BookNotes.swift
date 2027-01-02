// よみりんの窓で開いた本ごとに、本人が選んだこと(めくる向き)を覚える(#75)。記録と同じファイルの kv に置くので、
// ダッシュボードの「全消去」で一緒に消える。入るのは、ファイルの中身から作った鍵と向きと日時だけ(書名・場所は入れない)。

import Foundation

@MainActor
final class BookNotes {
  private struct Note: Codable {
    var rtl: Bool
    var at: Double
  }
  static let row = "mac_books"
  /// 覚えておく冊数(古いものから捨てる)
  static let most = 200
  private let db: SharedSQL

  init(_ db: SharedSQL) { self.db = db }

  private func all() async -> [String: Note] {
    let rows = try? await db.page("SELECT v FROM kv WHERE k = ?", params: [Self.row], mode: .all) as? [[String: Any]]
    return (rows?.first?["v"] as? String).flatMap { try? JSONDecoder().decode([String: Note].self, from: Data($0.utf8)) } ?? [:]
  }

  func rightToLeft(_ key: String) async -> Bool? { await all()[key]?.rtl }

  /// 鍵ができた本の向きをそろえる。鍵ができる前に本人が選んでいればそれを覚え、まだなら前に覚えたものにする。
  func settle(_ book: any WindowBook) async {
    guard let key = book.key else { return }
    if let rtl = book.chosen {
      await set(key, rightToLeft: rtl)
    } else if let rtl = await rightToLeft(key), book.chosen == nil { // 読んでいる間に選んだら、そちら
      book.chosen = rtl
    }
  }

  func set(_ key: String, rightToLeft: Bool) async {
    var notes = await all()
    notes[key] = Note(rtl: rightToLeft, at: Date().timeIntervalSince1970)
    if notes.count > Self.most { notes = Dictionary(uniqueKeysWithValues: notes.sorted { $0.value.at > $1.value.at }.prefix(Self.most).map { ($0.key, $0.value) }) }
    guard let d = try? JSONEncoder().encode(notes) else { return }
    _ = try? await db.page("INSERT INTO kv (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v", params: [Self.row, String(decoding: d, as: UTF8.self)], mode: .run)
  }
}
