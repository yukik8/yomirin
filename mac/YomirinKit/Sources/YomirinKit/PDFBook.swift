// 本人が選んだ PDF を、よみりんの窓で読むための本(#75)。いまのページ・めくる向き・ページの絵を持つ。
// PDF に触るのは、字を取る PDFText と、絵を作る PDFPictures の2つの actor の中だけ(それぞれ自分の PDFDocument を持つ)。
// 重いページや壊れたページでも、画面の列は止まらない。本は写さず、書き込まない。

import CoreGraphics
import CryptoKit
import Foundation
import PDFKit

/// ページの絵を作る。
actor PDFPictures {
  struct Picture: Sendable {
    var image: CGImage
    /// 切り抜きと回転を済ませたページの大きさ(pt)
    var page: CGSize
  }

  private let document: PDFDocument

  init(data: Data) throws { document = try PDFText.open(data) }

  /// i 枚目(0 から)を、box(pt)に収まる大きさの絵にする。読めない大きさのページは nil。待っている間に要らなくなったものは作らない。
  func picture(_ i: Int, in box: CGSize, scale: CGFloat) -> Picture? {
    guard !Task.isCancelled, let p = document.page(at: i) else { return nil }
    let size = PDFText.size(p)
    guard PDFText.isSane(size), box.width >= 1, box.height >= 1 else { return nil }
    let fit = min(box.width / size.width, box.height / size.height) * scale
    let limit = min(PDFText.sideLimit / max(size.width, size.height), (PDFText.pixelLimit / (size.width * size.height)).squareRoot())
    return PDFText.image(p, size, scale: min(fit, limit), notes: true).map { Picture(image: $0, page: size) }
  }
}

/// 絵を作る係を2つ持ち、空いているほうに頼む。重いページ(数十秒かかることがある)を通り過ぎても、次のページを待たせない。
@MainActor
final class PagePictures {
  private struct Want: Hashable {
    var page: Int
    var box: CGSize
    var scale: CGFloat
  }
  private var idle: [PDFPictures]
  private var making: [Want: Task<PDFPictures.Picture?, Never>] = [:]
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// 絵を作り始める前に待つ所(テストで、絵ができる時を決める)
  var hold: ((Int) async -> Void)?

  init(_ workers: [PDFPictures]) { idle = workers }

  /// 取り消されたら nil(作り始めたものは、途中で止められない)。
  func picture(_ i: Int, in box: CGSize, scale: CGFloat) async -> PDFPictures.Picture? {
    await hold?(i)
    let want = Want(page: i, box: box, scale: scale)
    while !Task.isCancelled {
      if let t = making[want] { return await t.value }
      if let worker = idle.popLast() {
        let t = Task {
          let p = await worker.picture(i, in: box, scale: scale)
          idle.append(worker)
          making[want] = nil
          let w = waiting
          waiting = []
          w.forEach { $0.resume() }
          return p
        }
        making[want] = t
        return await t.value
      }
      await withCheckedContinuation { waiting.append($0) }
    }
    return nil
  }
}

@MainActor
public final class PDFBook {
  public let title: String
  public let count: Int
  /// いまのページ(0 から)
  public private(set) var index = 0
  /// 右へめくって戻る本か(まだ分からなければ nil)。本人が選んでいれば、それ
  public var rightToLeft: Bool? { chosen ?? found }
  /// 本人が選んだ向き
  public var chosen: Bool?
  private var found: Bool?
  /// 本の鍵の元(「file:」+ 中身の SHA-256)。できるまで nil で、その間は計測を始められない
  public private(set) var key: String?
  let text: PDFText
  let pictures: PagePictures
  private let data: Data

  private init(title: String, data: Data, text: PDFText, pictures: [PDFPictures]) {
    self.title = title
    self.data = data
    self.text = text
    self.pictures = PagePictures(pictures)
    count = text.count
  }

  /// 開く(画面の列の外で読む)。断るときは PDFText.Refused。
  public static func open(_ url: URL) async throws -> PDFBook {
    let (data, text, pictures) = try await load(url)
    guard text.count > 0 else { throw PDFText.Refused.unreadable }
    return PDFBook(title: url.deletingPathExtension().lastPathComponent, data: data, text: text, pictures: pictures)
  }

  @concurrent private static func load(_ url: URL) async throws -> (Data, PDFText, [PDFPictures]) {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw PDFText.Refused.unreadable }
    return (data, try PDFText(data: data), try (0..<2).map { _ in try PDFPictures(data: data) })
  }

  /// めくる向きを調べる(開いたあとに1回)。
  func findDirection() async { found = await text.rightToLeft() ?? false }

  /// 本の鍵を作る(開いたあとに1回。数百 MB で 0.2〜0.4 秒)。
  func findKey() async { key = await Self.hash(data) }

  @concurrent private static func hash(_ d: Data) async -> String {
    "\(ReadingApps.own):" + SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
  }

  /// 進む(戻る)。動けなければ false。
  @discardableResult
  public func turn(_ step: Int) -> Bool {
    let to = index + step
    guard step != 0, (0..<count).contains(to) else { return false }
    index = to
    return true
  }

  /// 左(右)の端を押した・← (→)を押したときに、進むなら 1、戻るなら -1。
  /// 向きがまだ分からない間は、最初のページではどちらも進む(戻る先が無い)。
  func step(left: Bool) -> Int {
    guard let rightToLeft else { return left && index > 0 ? -1 : 1 }
    return left == rightToLeft ? 1 : -1
  }
}
