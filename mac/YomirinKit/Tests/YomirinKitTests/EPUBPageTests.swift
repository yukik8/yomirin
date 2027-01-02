import Foundation
import Testing
import WebKit
@testable import YomirinKit

/// 外へ出ようとするページの束。行き先は全部、手元の受け口の /<名前>
struct Hostile {
  var out: String
  init(_ port: UInt16) { out = "http://127.0.0.1:\(port)" }

  /// 守りの無い窓で、受け口に届くはずのもの
  static let reached: Set<String> = ["img", "srcset", "css", "import", "font", "background", "inline", "frame", "object", "embed", "poster", "svg", "onerror", "script", "fetch", "preload", "input"]

  static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKCAYAAACNMs+9AAAAFUlEQVR42mNk+M9Qz0AEYBxVSF+FABJADveWkH6oAAAAAElFTkSuQmCC")!

  func find(_ path: String) -> EPUBPage.Resource? {
    let page = { (head: String, body: String) in
      EPUBPage.Resource(data: Data("""
        <?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:xlink="http://www.w3.org/1999/xlink"><head><title>t</title>\(head)</head><body>\(body)</body></html>
        """.utf8), mime: "application/xhtml+xml")
    }
    switch path {
    case "text/all.xhtml":
      return page("""
        <link rel="stylesheet" href="\(out)/css"/><link rel="stylesheet" href="../own.css"/>
        <link rel="preload" as="image" href="\(out)/preload"/><link rel="prefetch" href="\(out)/prefetch"/><link rel="preconnect" href="\(out)"/>
        <link rel="icon" href="\(out)/icon"/>
        <style>@font-face { font-family: x; src: url(\(out)/font) } .f { font-family: x } .b { background: url(\(out)/background); width: 9px; height: 9px }</style>
        <script>document.title = 'ran'; fetch('\(out)/fetch', { mode: 'no-cors' })</script><script src="\(out)/script"></script>
        """, """
        <p id="p">朝の駅</p><p class="f">書体</p><div class="b">背景</div><div style="background: url(\(out)/inline); width: 9px; height: 9px">地</div>
        <img id="own" src="../pic%20a.png" alt=""/><img src="\(out)/img" alt=""/><img srcset="\(out)/srcset 1x" alt=""/>
        <img src="none.png" onerror="new Image().src='\(out)/onerror'" alt=""/><input type="image" src="\(out)/input" alt=""/>
        <iframe src="\(out)/frame"></iframe><object data="\(out)/object" type="text/html"></object><embed src="\(out)/embed" type="text/html"/>
        <video src="\(out)/video" poster="\(out)/poster" preload="auto"></video><audio src="\(out)/audio" preload="auto"></audio>
        <svg xmlns="http://www.w3.org/2000/svg" width="9" height="9"><image width="9" height="9" xlink:href="\(out)/svg"/></svg>
        <a id="link" href="\(out)/link" ping="\(out)/ping">外</a><a id="other" href="other.xhtml">次</a>
        <form id="form" action="\(out)/form"><input name="a" value="b"/></form>
        """)
    case "text/refresh.xhtml": return page("<meta http-equiv=\"refresh\" content=\"0;url=\(out)/refresh\"/>", "<p>移る</p>")
    case "text/hop.xhtml": return page("<meta http-equiv=\"refresh\" content=\"0;url=other.xhtml\"/>", "<p id=\"p\">とどまる</p>")
    case "text/base.xhtml": return page("<base href=\"\(out)/\"/>", "<img src=\"base\" alt=\"\"/>")
    case "text/other.xhtml": return page("", "<p id=\"p\">次のページ</p>")
    case "own.css": return .init(data: Data("@import url(\(out)/import); #p { color: rgb(1, 2, 3) }".utf8), mime: "text/css")
    case "pic a.png": return .init(data: Self.png, mime: "image/png")
    default: return nil
    }
  }
}

/// 守りの無い窓(比べるため): 読み込み口だけを同じにする
@MainActor final class OpenPage {
  let view: WKWebView
  init(_ h: Hostile, headers: [String: String] = [:], rules: WKContentRuleList? = nil, store: WKWebsiteDataStore = .nonPersistent()) {
    let c = WKWebViewConfiguration()
    c.websiteDataStore = store
    c.setURLSchemeHandler(EPUBPage.Files(id: "x", source: h.find, headers: headers), forURLScheme: EPUBPage.scheme)
    if let rules { c.userContentController.add(rules) }
    view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: c)
  }
  func load(_ path: String) { view.load(URLRequest(url: URL(string: "\(EPUBPage.scheme)://x/\(path)")!)) }
}

@MainActor
@Suite("EPUB の閉じた窓", .serialized)
struct EPUBPageTests {
  func names(_ s: LocalServer) -> Set<String> {
    Set(s.requests.compactMap { $0.split(separator: " ").dropFirst().first.map { String($0.dropFirst()) } })
  }

  @Test("守りの無い窓では、外へ届く(このテストの束が効いている証拠)")
  func open() async throws {
    let s = try LocalServer()
    let h = Hostile(try await s.start())
    defer { s.stop() }
    let o = OpenPage(h)
    o.load("text/all.xhtml")
    for _ in 0..<100 where !Hostile.reached.isSubset(of: names(s)) { try await Task.sleep(for: .milliseconds(100)) }
    #expect(Hostile.reached.subtracting(names(s)) == [], "届いた: \(names(s).sorted())")
    for p in ["base", "refresh"] {
      o.load("text/\(p).xhtml")
      for _ in 0..<100 where !names(s).contains(p) { try await Task.sleep(for: .milliseconds(100)) }
      #expect(names(s).contains(p))
    }
  }

  @Test("閉じた窓では、つながれもしない。束の中の様式と絵は出る")
  func closed() async throws {
    let s = try LocalServer()
    let h = Hostile(try await s.start())
    defer { s.stop() }
    let e = try await EPUBPage.open(h.find)
    for p in ["refresh", "base", "all"] {
      try await e.show("text/\(p).xhtml")
      try await Task.sleep(for: .seconds(1))
    }
    #expect(s.connections == 0, "\(s.requests.map { $0.prefix(40) })")
    let seen = try #require(try await e.run("""
      const p = document.getElementById('p')
      return [document.title, p.textContent, getComputedStyle(p).color, String(document.getElementById('own').naturalWidth)]
      """) as? [String])
    #expect(seen == ["t", "朝の駅", "rgb(1, 2, 3)", "10"])
  }

  @Test("リンクを押しても・フォームを送っても、外へも束の別のページへも移らない")
  func stays() async throws {
    let s = try LocalServer()
    let h = Hostile(try await s.start())
    defer { s.stop() }
    let e = try await EPUBPage.open(h.find)
    try await e.show("text/all.xhtml")
    let at = e.view.url
    for js in ["document.getElementById('link').click()", "document.getElementById('other').click()", "document.getElementById('form').submit()",
               "location.href = document.getElementById('link').href", "window.open(document.getElementById('link').href)"] {
      _ = try? await e.run(js)
      try await Task.sleep(for: .milliseconds(400))
      #expect(e.view.url == at, "\(js)")
    }
    try await e.show("text/hop.xhtml")
    try await Task.sleep(for: .milliseconds(600))
    #expect(try await e.run("return document.getElementById('p').textContent") as? String == "とどまる")
    #expect(s.connections == 0)
    try await e.show("text/other.xhtml")
    #expect(try await e.run("return document.getElementById('p').textContent") as? String == "次のページ")
  }

  @Test("守りは1枚ずつでも効く: CSP だけ・止める決まりだけ", arguments: [true, false])
  func layers(_ csp: Bool) async throws {
    let s = try LocalServer()
    let h = Hostile(try await s.start())
    defer { s.stop() }
    let rules = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "yomirin-epub-test", encodedContentRuleList: EPUBPage.rules)
    let o = OpenPage(h, headers: csp ? EPUBPage.headers("x") : [:], rules: csp ? nil : rules)
    o.load("text/all.xhtml")
    try await Task.sleep(for: .seconds(3))
    #expect(names(s) == [], "\(names(s).sorted())")
  }

  @Test("外あての通信は、リンクを押したときの先回りの接続も、全部が中継へ向かう。閉じた窓の中継は行き止まり")
  func wall() async throws {
    let s = try LocalServer()
    let port = try await s.start()
    defer { s.stop() }
    var h = Hostile(port)
    h.out = "http://yomirin.invalid" // 実在しない名前
    let o = OpenPage(h, store: EPUBPage.sealed(port: port))
    o.load("text/other.xhtml")
    try await Task.sleep(for: .milliseconds(500))
    #expect(s.connections == 0)
    _ = try? await o.view.evaluateJavaScript("const a = document.createElement('a'); a.href = '\(h.out)/link'; a.addEventListener('click', e => 0); document.body.append(a); a.click()")
    for _ in 0..<50 where s.requests.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!s.requests.isEmpty && s.requests.allSatisfy { $0.hasPrefix("CONNECT yomirin.invalid:80 ") }, "\(s.requests.map { $0.prefix(40) })")
    let e = try await EPUBPage.open(h.find)
    let walls = e.view.configuration.websiteDataStore.proxyConfigurations
    #expect(walls.count == 1 && !walls[0].allowFailover && walls[0].matchDomains.isEmpty && walls[0].excludedDomains.isEmpty)
  }

  @Test("束に無い道・束の外を指す道・別の id は開かない")
  func missing() async throws {
    let e = try await EPUBPage.open { ["a.xhtml", "../a.xhtml", "b/../../a.xhtml"].contains($0) ? .init(data: Data("<html xmlns='http://www.w3.org/1999/xhtml'><body/></html>".utf8), mime: "application/xhtml+xml") : nil }
    try await e.show("a.xhtml")
    for p in ["none.xhtml", "", "../a.xhtml", "b/../../a.xhtml"] {
      await #expect(throws: EPUBPage.Refused.notShown) { try await e.show(p) }
    }
    let f = EPUBPage.Files(id: "one", source: { _ in .init(data: Data(), mime: "text/plain") }, headers: [:])
    #expect(f.find(URL(string: "yomirin-epub://one/a")!) != nil)
    #expect(f.find(URL(string: "yomirin-epub://two/a")!) == nil)
    #expect(f.find(URL(string: "yomirin://one/a")!) == nil)
  }

  @Test("何も残さず、開くたびに別の id になる")
  func leavesNothing() async throws {
    let h = Hostile(1)
    let a = try await EPUBPage.open(h.find), b = try await EPUBPage.open(h.find)
    try await a.show("text/other.xhtml")
    try await b.show("text/other.xhtml")
    #expect(a.view.url?.host() != b.view.url?.host())
    #expect(!a.view.configuration.defaultWebpagePreferences.allowsContentJavaScript)
    #expect(!a.view.configuration.websiteDataStore.isPersistent && !b.view.configuration.websiteDataStore.isPersistent)
  }
}
