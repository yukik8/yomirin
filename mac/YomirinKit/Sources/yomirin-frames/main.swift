// 録ったコマを流す道具(#75・開発用)。本の窓を撮った画像を順に流し、アプリと同じ決まりで
// めくり・本文の枠・列・読みを出す。本物の画面なしで、決まりを直したときに確かめる。
//
//   swift run yomirin-frames [--app kindle|play_books|default] [--out 道] 画像...
//
// 画像は本の中身なので repo に入れない(tools/ocr-bench/work/ など手元に置く)。--out には読んだ本文を
// 1ページ1ファイルで書く(ocr-bench の bench.py の text/ と比べられる)。アプリにはこの道具は入らない。

import AppKit
import Foundation
import YomirinKit

@main
struct Frames {
  static func main() async throws {
    var args = Array(CommandLine.arguments.dropFirst())
    var app = "kindle"
    var out: URL?
    while let a = args.first, a.hasPrefix("--") {
      args.removeFirst()
      switch a {
      case "--app": app = args.removeFirst()
      case "--out": out = URL(fileURLWithPath: args.removeFirst())
      default: fatalError("知らない指定: \(a)")
      }
    }
    guard !args.isEmpty else {
      print("使い方: yomirin-frames [--app kindle|play_books|default] [--out 道] 画像...")
      return
    }
    if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
    let insets = ReadingApps.all.first { $0.site == app }?.bodyInsets ?? BodyInsets(top: 52, bottom: 0)
    var detector = TurnDetector()
    var prev: GrayFrame?
    var t = Date(timeIntervalSince1970: 0)
    print("| 画像 | めくり | 縦書き | 本文の枠(pt) | 列 | ふりがな | 列に入らない行 | 読み直し | 字 | 秒 |")
    print("|---|---|---|---|---|---|---|---|---|---|")
    for path in args {
      guard let src = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("| \(path) | 読めない |")
        continue
      }
      // 画像は Retina の窓(2px = 1pt)とみなす
      let scale: CGFloat = 2
      guard let full = PageFrames.gray(src, scale: scale) else { continue }
      // めくり: アプリと同じく小さなコマ(0.5px/pt)で比べる。動いた → 落ち着いた、を1枚ずつ流す
      let small = PageFrames.gray(resized(src, by: 0.25) ?? src, scale: 0.5)
      var turned = false
      if let p = prev, let s = small {
        let c = PageFrames.change(p, s, insets: insets)
        t += 1
        _ = detector.feed(max(c, 0.05), at: t) // 違う画像なら動いたとみなす
        t += 1
        turned = detector.feed(0, at: t) && c >= 0.004
      }
      prev = small
      guard let rect = PageFrames.textRect(full, insets: insets) else {
        print("| \(name(path)) | \(turned) | - | 字が無い |")
        continue
      }
      let pad: CGFloat = 12
      let w: CGFloat = rect.right - rect.left + pad * 2
      let h: CGFloat = rect.bottom - rect.top + pad * 2
      let bounds = CGRect(x: 0, y: 0, width: CGFloat(src.width) / scale, height: CGFloat(src.height) / scale)
      let r = CGRect(x: rect.left - pad, y: rect.top - pad, width: w, height: h).intersection(bounds)
      let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
      guard let crop = src.cropping(to: px) else { continue }
      let page = try await PageReader.read(image: crop, scale: scale, vertical: rect.vertical, origin: r.origin)
      let text = page.lines.map { (l: ReadLine) in l.text }.joined(separator: "\n")
      print("| \(name(path)) | \(turned) | \(rect.vertical) | \(Int(rect.left))-\(Int(rect.right)) × \(Int(rect.top))-\(Int(rect.bottom)) | \(page.columns) | \(page.ruby) | \(page.missed) | \(page.reread) | \(text.count) | \(String(format: "%.2f", Double(page.ms) / 1000)) |")
      if let out { try text.write(to: out.appending(path: name(path) + ".txt"), atomically: true, encoding: .utf8) }
    }
  }

  static func name(_ path: String) -> String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

  static func resized(_ image: CGImage, by f: CGFloat) -> CGImage? {
    let w = max(1, Int(CGFloat(image.width) * f)), h = max(1, Int(CGFloat(image.height) * f))
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.interpolationQuality = .medium
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage()
  }
}
