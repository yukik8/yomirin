// yomirin://app/<道> を、.app の中の web/ から返す(#74)。拡張と同じ ES モジュールを、写したまま読む
// (コードはダウンロードしない。web/ は組むときに extension/ と apps/shared/ を写したもの・scripts/build-app.sh)。

import Foundation
import WebKit

public final class WebAssets: NSObject, WKURLSchemeHandler {
  public static let scheme = "yomirin"
  public static let origin = "\(scheme)://app"

  private let root: URL

  public init(root: URL) {
    self.root = root.standardizedFileURL
  }

  /// web/ の中のファイル。web/ の外(.. で抜ける)・無いファイルは nil。
  public func file(for url: URL) -> URL? {
    guard url.scheme == Self.scheme, url.host == "app" else { return nil }
    let file = root.appendingPathComponent(url.path).standardizedFileURL
    guard file.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: file.path) else { return nil }
    return file
  }

  public static func mime(_ file: URL) -> String {
    switch file.pathExtension.lowercased() {
    case "html": "text/html; charset=utf-8"
    case "js", "mjs": "text/javascript; charset=utf-8"
    case "css": "text/css; charset=utf-8"
    case "json": "application/json"
    case "svg": "image/svg+xml"
    case "png": "image/png"
    case "webp": "image/webp"
    case "jpg", "jpeg": "image/jpeg"
    case "gif": "image/gif"
    case "woff2": "font/woff2"
    default: "application/octet-stream"
    }
  }

  public func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url, let file = file(for: url), let data = try? Data(contentsOf: file) else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    let headers = ["Content-Type": Self.mime(file), "Content-Length": String(data.count), "Cache-Control": "no-cache"]
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
    task.didReceive(response)
    task.didReceive(data)
    task.didFinish()
  }

  public func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
