// よみりんの窓に1枚ずつ見せる本(#75)。PDF(PDFBook)と EPUB(EPUBPager)が従う。
// 窓(BookWindowController)と計測(BookFlow)は、本の種類を知らない。知っているのは「いまの1枚」だけ。

import AppKit
import CryptoKit

/// 窓に見せる1枚
struct Leaf {
  /// どの1枚か。窓の大きさを替えて組み直しても同じ
  var id: Int
  /// 組み直すと替わる(同じ1枚でも、見えている字が替わった)
  var form = 0
  /// nil なら白い紙(絵にできないページ)
  var image: CGImage?
  /// 白い紙の真ん中に出す一言(開けなかったとき)
  var note: String?
  /// 紙の大きさ(pt)。読めないページは nil
  var size: CGSize?
  /// 本の終わりの1枚か
  var isLast: Bool
}

/// 紙を置ける広さ(pt)と、1pt あたりの画素
struct Fit: Equatable {
  var box: CGSize
  var scale: CGFloat
}

/// 本のどこにいるか(紙の下に出す)
enum BookPosition: Equatable {
  /// N ページ中の M ページ目
  case page(Int, of: Int)
  /// 本の何 %(EPUB は、窓の大きさで枚数が替わるので)
  case percent(Int)

  var shown: String { switch self { case .page(let n, let all): "\(n) / \(all)"; case .percent(let p): "\(p)%" } }
  var spoken: String { switch self { case .page(let n, let all): "\(all) ページ中の \(n) ページ目"; case .percent(let p): "本の \(p)% のところ" } }
}

@MainActor
protocol WindowBook: AnyObject {
  var title: String { get }
  /// 本の鍵の元(「file:」+ 中身の SHA-256)。できるまで nil で、その間は計測を始められない
  var key: String? { get }
  /// 右へめくって戻る本か(まだ分からなければ nil)。本人が選んでいれば、それ
  var rightToLeft: Bool? { get }
  /// 本人が選んだ向き
  var chosen: Bool? { get set }
  /// 鍵を作る・めくる向きを調べる(どちらも、開いたあとに1回)
  func findKey() async
  func findDirection() async

  /// いまの所(まだ分からなければ nil)
  var position: BookPosition? { get }
  /// 戻る先が無いか
  var isFirst: Bool { get }
  /// いまの1枚の id(まだ決まらなければ nil)
  var here: Int? { get }
  /// 進む(戻る)。本の端なら false
  func turn(_ step: Int) -> Bool
  /// いまの1枚が、この大きさでもうできていれば、それ
  func ready(_ fit: Fit) -> Leaf?
  /// いまの1枚を作る。取り消されたら nil
  func make(_ fit: Fit) async -> Leaf?
  /// 次と前の1枚を作っておく
  func prepare(_ fit: Fit) async
  /// その1枚の字。箱は、紙の左上が原点の pt
  func read(_ leaf: Leaf) async throws -> ReadPage?
}

extension WindowBook {
  /// 左(右)の端を押した・← (→)を押したときに、進むなら 1、戻るなら -1。
  /// 向きがまだ分からない間は、最初の1枚ではどちらも進む(戻る先が無い)。
  func step(left: Bool) -> Int {
    guard let rightToLeft else { return left && !isFirst ? -1 : 1 }
    return left == rightToLeft ? 1 : -1
  }
}

enum BookTitle {
  /// 窓の題や「計測しますか?」に出せる形にする: 200 字まで。制御文字と、字の向きを替える文字(まわりの字まで並びが変わる)は除く
  static func clean(_ title: String) -> String {
    var out = String.UnicodeScalarView()
    for c in title.unicodeScalars {
      switch c.value {
      case 0x61C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: continue
      default: break
      }
      switch c.properties.generalCategory {
      case .lineSeparator, .paragraphSeparator: out.append(" ")
      case .control: if c.properties.isWhitespace, c.value != 0x85 { out.append(" ") }
      default: out.append(c)
      }
      if out.count >= 200 { break }
    }
    return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

enum BookKey {
  /// 中身から作る鍵(画面の列の外で。数百 MB で 0.2〜0.4 秒)
  @concurrent static func make(_ d: Data) async -> String {
    "\(ReadingApps.own):" + SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
  }
}
