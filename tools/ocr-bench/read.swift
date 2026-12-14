// OCR の比べ(#68)の読み取り役。bench.py から呼ぶ。
//
// 標準入力: [{"path": 画像, "crop": [x0, y0, x1, y1] か null(割合・左上が 0), "live": 真偽, "legacy": 真偽}]
// 標準出力: [{"path", "crop", "ms", "W", "H", "lines": [{"t", "x", "y", "w", "h"}], "live", "liveMs", "legacy", "legacyMs"}]
//   lines は Vision の文書読み取り(RecognizeDocumentsRequest・macOS 26 から)の行。箱はページ全体での割合で、左上が 0
//   live は Live Text(VisionKit の ImageAnalyzer)の本文、legacy は Vision の文字認識(VNRecognizeTextRequest)の本文
//
// 画像も本文も端末の外へ出さない。

import AppKit
import Foundation
import Vision
import VisionKit

struct Job: Codable {
  let path: String
  let crop: [Double]?
  let live: Bool?
  let legacy: Bool?
}

struct Line: Codable {
  let t: String
  let x: Double
  let y: Double
  let w: Double
  let h: Double
}

struct Result: Codable {
  let path: String
  let crop: [Double]?
  let ms: Int
  let W: Int
  let H: Int
  let lines: [Line]
  let live: String?
  let liveMs: Int?
  let legacy: String?
  let legacyMs: Int?
}

func load(_ path: String) -> CGImage? {
  guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
  return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

func millis(since t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }

/// 文書読み取りの行。箱は切り出しの中での割合(左下が 0)から、ページ全体での割合(左上が 0)に直す
func documentLines(_ img: CGImage, crop: CGRect) async -> (lines: [Line], ms: Int) {
  var req = RecognizeDocumentsRequest()
  req.textRecognitionOptions.recognitionLanguages = [Locale.Language(identifier: "ja-JP")]
  req.textRecognitionOptions.automaticallyDetectLanguage = false
  let t0 = Date()
  let docs = (try? await req.perform(on: img)) ?? []
  let ms = millis(since: t0)
  var lines: [Line] = []
  for d in docs {
    for p in d.document.paragraphs {
      for l in p.lines {
        let b = l.boundingBox
        lines.append(Line(
          t: l.topCandidates(1).first?.string ?? "",
          x: crop.minX + b.origin.x * crop.width,
          y: crop.minY + (1 - b.origin.y - b.height) * crop.height,
          w: b.width * crop.width,
          h: b.height * crop.height))
      }
    }
  }
  return (lines, ms)
}

@MainActor
func liveText(_ img: CGImage) async -> (text: String?, ms: Int) {
  let analyzer = ImageAnalyzer()
  var conf = ImageAnalyzer.Configuration([.text])
  conf.locales = ["ja-JP"]
  let ns = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
  let t0 = Date()
  let a = try? await analyzer.analyze(ns, orientation: .up, configuration: conf)
  return (a?.transcript, millis(since: t0))
}

func legacyText(_ img: CGImage) -> (text: String, ms: Int) {
  let req = VNRecognizeTextRequest()
  req.recognitionLevel = .accurate
  req.recognitionLanguages = ["ja-JP"]
  req.usesLanguageCorrection = true
  let t0 = Date()
  try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
  let ms = millis(since: t0)
  let text = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
  return (text, ms)
}

@main
struct Main {
  @MainActor
  static func main() async {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard let jobs = try? JSONDecoder().decode([Job].self, from: input) else {
      FileHandle.standardError.write("読めない入力\n".data(using: .utf8)!)
      exit(2)
    }
    var out: [Result] = []
    for j in jobs {
      guard let full = load(j.path) else {
        FileHandle.standardError.write("開けない画像: \(j.path)\n".data(using: .utf8)!)
        exit(1)
      }
      let W = Double(full.width), H = Double(full.height)
      var img = full
      var crop = CGRect(x: 0, y: 0, width: 1, height: 1)
      if let c = j.crop {
        crop = CGRect(x: c[0], y: c[1], width: c[2] - c[0], height: c[3] - c[1])
        img = full.cropping(to: CGRect(x: crop.minX * W, y: crop.minY * H, width: crop.width * W, height: crop.height * H))!
      }
      let (lines, ms) = await documentLines(img, crop: crop)
      var live: String? = nil, liveMs: Int? = nil
      if j.live == true { (live, liveMs) = await liveText(img) }
      var legacy: String? = nil, legacyMs: Int? = nil
      if j.legacy == true {
        let r = legacyText(img)
        legacy = r.text
        legacyMs = r.ms
      }
      out.append(Result(
        path: j.path, crop: j.crop, ms: ms, W: full.width, H: full.height, lines: lines,
        live: live, liveMs: liveMs, legacy: legacy, legacyMs: legacyMs))
    }
    FileHandle.standardOutput.write(try! JSONEncoder().encode(out))
  }
}
