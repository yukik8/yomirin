import AppKit
import Foundation
import Network
import Synchronization
import Testing
import WebKit
@testable import YomirinKit

/// 外へ出ようとするページの束。行き先は全部、手元の受け口の /<名前>
struct Hostile {
  var out: String
  init(_ port: UInt16) { out = "http://127.0.0.1:\(port)" }

  /// 守りの無い窓で、受け口に届くはずのもの
  static let reached: Set<String> = ["img", "srcset", "css", "import", "font", "background", "inline", "frame", "object", "embed", "poster", "svg", "onerror", "script", "fetch", "preload", "input"]
  /// 音と動画(窓に入れて開いたとき)。再生リストは中身を返し、そこから切れ端と鍵へ進む
  static let media: Set<String> = ["video", "audio", "track", "list.m3u8", "key", "piece"]
  static let list = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXT-X-KEY:METHOD=AES-128,URI=\"OUT/key\"\n#EXTINF:4,\nOUT/piece\n#EXT-X-ENDLIST\n"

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
    case "text/media.xhtml":
      return page("", """
        <p id="p">音と動画</p><video src="\(out)/video" preload="auto" autoplay="autoplay" muted="muted"></video><audio src="\(out)/audio" preload="auto"></audio>
        <video src="\(out)/list.m3u8" preload="auto" autoplay="autoplay" muted="muted"></video><video src="../own.m3u8" preload="auto" autoplay="autoplay" muted="muted"></video>
        <video crossorigin="anonymous"><track default="default" kind="subtitles" srclang="ja" src="\(out)/track"/></video>
        """)
    case "own.m3u8": return .init(data: Data(Self.list.replacing("OUT", with: out + "/own").utf8), mime: "application/vnd.apple.mpegurl") // 束の中の再生リストが、外の切れ端を指す
    case "text/shadow.html":
      return .init(data: Data("<!doctype html><p id=p>影</p><div id=host><template shadowrootmode=open><a href='\(out)/shadow' style='display:block;width:200px;height:40px'>影の中</a></template></div>".utf8), mime: "text/html")
    case "text/long.xhtml": return page("", "<p id=\"p\">長いページ</p>" + String(repeating: "<p>朝の駅で、古い傘を一本ひろった。</p>", count: 20_000))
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
    c.setURLSchemeHandler(EPUBPage.Files(id: "x", book: .init(source: h.find, sizes: { _ in nil }), headers: headers), forURLScheme: EPUBPage.scheme)
    if let rules { c.userContentController.add(rules) }
    view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: c)
  }
  func load(_ path: String) { view.load(URLRequest(url: URL(string: "\(EPUBPage.scheme)://x/\(path)")!)) }
}

/// 画面に出さない窓に入れる(音と動画は、窓に入っていないと読み込まれない)
@MainActor func framed(_ v: WKWebView) -> NSWindow {
  let w = NSWindow(contentRect: v.frame, styleMask: [.titled], backing: .buffered, defer: false)
  w.isReleasedWhenClosed = false
  w.contentView = v
  return w
}

/// この Mac から出た、名前の問い合わせを聞く(.local の名前を引こうとすると、手元の網へ出る)
final class NameEar: Sendable {
  private let fd = socket(AF_INET, SOCK_DGRAM, 0)
  private let got = Mutex(Data())

  init() {
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, 4)
    var at = sockaddr_in()
    at.sin_family = UInt8(AF_INET)
    at.sin_port = UInt16(5353).bigEndian
    withUnsafePointer(to: &at) { _ = $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, 16) } }
    var group = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr("224.0.0.251")), imr_interface: in_addr(s_addr: INADDR_ANY))
    setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &group, UInt32(MemoryLayout<ip_mreq>.size))
    Thread.detachNewThread { [self] in
      var b = [UInt8](repeating: 0, count: 9000)
      while case let n = recv(fd, &b, b.count, 0), n > 0 { got.withLock { $0 += b[..<n] } }
    }
  }
  static func name() -> String { "y" + UUID().uuidString.prefix(12).lowercased() }
  func heard(_ name: String) -> Bool { got.withLock { $0.range(of: Data(name.utf8)) != nil } }
  func stop() { shutdown(fd, SHUT_RDWR); close(fd) }
}

/// つなごうとしている跡のある口の番号(ports のうち)。相手の側の列だけを見る(ほかのアプリが、たまたま同じ番号で待ち受けていることがある)
func reaching(_ ports: [Int]) -> Set<Int> {
  let p = Process(), out = Pipe()
  p.executableURL = URL(filePath: "/usr/sbin/netstat")
  p.arguments = ["-anW", "-p", "tcp"]
  p.standardOutput = out
  try? p.run()
  let d = out.fileHandleForReading.readDataToEndOfFile()
  p.waitUntilExit()
  let far = String(decoding: d, as: UTF8.self).split(separator: "\n").compactMap { l in
    let c = l.split(separator: " ")
    return c.count > 4 && c[0].hasPrefix("tcp") ? c[4].split(separator: ".").last.flatMap { Int($0) } : nil
  }
  return Set(ports).intersection(far)
}

/// 閉じた窓。CI が混むと、開くだけで 20 秒を超えることがあるので、待つ上限だけを長くする
@MainActor func opened(_ source: @escaping EPUBPage.Source) async throws -> EPUBPage {
  try await EPUBPage.open(source, limit: .seconds(300))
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
    for _ in 0..<1200 where !Hostile.reached.isSubset(of: names(s)) { try await Task.sleep(for: .milliseconds(100)) }
    #expect(Hostile.reached.subtracting(names(s)) == [], "届いた: \(names(s).sorted())")
    for p in ["base", "refresh"] {
      o.load("text/\(p).xhtml")
      for _ in 0..<1200 where !names(s).contains(p) { try await Task.sleep(for: .milliseconds(100)) }
      #expect(names(s).contains(p))
    }
  }

  @Test("閉じた窓では、つながれもしない。束の中の様式と絵は出る")
  func closed() async throws {
    let s = try LocalServer()
    let h = Hostile(try await s.start())
    defer { s.stop() }
    let e = try await opened(h.find)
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

  @Test("音・動画・字幕・再生リストの切れ端と鍵: 守りの無い窓では届き、閉じた窓ではつながれもしない", arguments: [false, true])
  func media(_ closed: Bool) async throws {
    let s = try LocalServer(["/list.m3u8": Hostile.list.replacing("OUT/", with: "")])
    let h = Hostile(try await s.start())
    defer { s.stop() }
    if closed {
      let e = try await opened(h.find)
      let w = framed(e.view)
      try await e.show("text/media.xhtml")
      try await Task.sleep(for: .seconds(4))
      #expect(s.connections == 0, "\(s.requests.map { $0.prefix(40) })")
      withExtendedLifetime(w) {}
    } else {
      let o = OpenPage(h), w = framed(o.view)
      o.load("text/media.xhtml")
      for _ in 0..<1200 where !Hostile.media.isSubset(of: names(s)) { try await Task.sleep(for: .milliseconds(100)) }
      #expect(Hostile.media.subtracting(names(s)) == [], "届いた: \(names(s).sorted())")
      withExtendedLifetime(w) {}
    }
  }

  @Test("影の木の中のリンクを押しても、つながれない")
  func shadow() async throws {
    let s = try LocalServer()
    let h = Hostile(try await s.start())
    defer { s.stop() }
    let e = try await opened(h.find)
    try await e.show("text/shadow.html")
    #expect(try await e.run("const a = document.getElementById('host').shadowRoot?.querySelector('a'); a?.click(); return a != null") as? Bool == true)
    try await Task.sleep(for: .milliseconds(800))
    #expect(s.connections == 0)
  }

  @Test("続けて開いたら、前のページは取り消しで終わり、次のページが開いてから「開けた」と答える。同じページを続けて開いてもよい")
  func inARow() async throws {
    let e = try await opened(Hostile(1).find)
    for ms in stride(from: 0, through: 120, by: 15) {
      let first = Task { try await e.show("text/long.xhtml") }
      try await Task.sleep(for: .milliseconds(ms))
      let done = e.view.url?.path() == "/text/long.xhtml" && !e.view.isLoading
      try await e.show("text/other.xhtml")
      #expect(try await e.run("return document.getElementById('p').textContent") as? String == "次のページ", "\(ms)")
      if !done { _ = await first.result }
    }
    let first = Task { try await e.show("text/other.xhtml") }
    await Task.yield()
    try await e.show("text/other.xhtml")
    await #expect(throws: CancellationError.self) { try await first.value }
  }

  @Test("上限までに開き終えなければ、読めない中身とは別の理由で断る。上限は、ふつうは 20 秒")
  func tooLong() async throws {
    let e = try await EPUBPage.open(Hostile(1).find, limit: .milliseconds(1))
    await #expect(throws: EPUBPage.Refused.tooLong) { try await e.show("text/long.xhtml") }
    #expect(try await EPUBPage.open(Hostile(1).find).limit == .seconds(20))
  }

  @Test("時間切れと答えたページは、あとから出てこない")
  func late() async throws {
    var cut = 0
    for ms in [5, 10, 15, 20, 30, 40, 60, 80, 120] {
      let e = try await EPUBPage.open(Hostile(1).find, limit: .milliseconds(ms))
      do { try await e.show("text/long.xhtml") } catch {
        #expect(error as? EPUBPage.Refused == .tooLong)
        cut += 1
        let had = try await e.run("return document.querySelectorAll('p').length") as? Int ?? 0 // 途中まで届いた分は、そのまま
        try await Task.sleep(for: .milliseconds(1500))
        #expect(try await e.run("return document.querySelectorAll('p').length") as? Int ?? 0 == had, "\(ms)")
      }
    }
    #expect(cut > 0)
  }

  /// 絵を count 回、? だけ変えて頼む章。絵は広げるのに少しかかる 1MB
  final class Heavy: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0, onMain = false
    let count: Int
    init(_ n: Int) { count = n }
    var state: (calls: Int, onMain: Bool) { lock.withLock { (calls, onMain) } }
    func find(_ path: String) -> EPUBPage.Resource? {
      if path == "b.png" {
        lock.withLock { calls += 1; onMain = onMain || Thread.isMainThread }
        Thread.sleep(forTimeInterval: 0.03)
        return .init(data: Data(count: 1 << 20), mime: "image/png")
      }
      let imgs = path == "a.xhtml" ? (0..<count).map { "<img src=\"b.png?\($0)\" alt=\"\"/>" }.joined() : ""
      return .init(data: Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><p id=\"p\">\(path)</p>\(imgs)</body></html>".utf8), mime: "application/xhtml+xml")
    }
  }

  @Test("同じ絵を何度も頼む章: 画面の列を止めず、返す量の上限で広げるのをやめる。次のページでは、また返す")
  func heavy() async throws {
    let h = Heavy(60), e = try await EPUBPage.open(h.find, limit: .seconds(300), size: 10 << 20)
    try await e.show("a.xhtml")
    #expect((5...11).contains(h.state.calls) && !h.state.onMain, "\(h.state)")
    #expect(try await e.run("return document.getElementById('p').textContent") as? String == "a.xhtml")
    let before = h.state.calls
    try await e.show("a.xhtml")
    #expect(h.state.calls > before)
    #expect(EPUBPage.sizeLimit == 256 << 20)
  }

  @Test("時間切れのあと・次のページを頼んだあとは、前のページのものを広げない")
  func heavyStops() async throws {
    let h = Heavy(200), e = try await EPUBPage.open(h.find, limit: .milliseconds(600))
    await #expect(throws: EPUBPage.Refused.tooLong) { try await e.show("a.xhtml") }
    let cut = h.state.calls
    try await Task.sleep(for: .seconds(1))
    #expect(h.state.calls <= cut + 1 && cut < 200)
    let h2 = Heavy(200), e2 = try await opened(h2.find)
    let first = Task { try await e2.show("a.xhtml") }
    for _ in 0..<1200 where h2.state.calls == 0 { try await Task.sleep(for: .milliseconds(10)) }
    try await e2.show("b.xhtml")
    await #expect(throws: CancellationError.self) { try await first.value }
    let left = h2.state.calls
    try await Task.sleep(for: .seconds(1))
    #expect(h2.state.calls <= left + 1 && left < 200)
    #expect(try await e2.run("return document.getElementById('p').textContent") as? String == "b.xhtml")
  }

  @Test("大きさが分かっていれば、上限を超えるものは広げずに断る")
  func sized() async throws {
    let h = Heavy(30), e = try await EPUBPage.open(h.find, sizes: { $0 == "b.png" ? 1 << 20 : 100 }, limit: .seconds(300), size: 5 << 20)
    try await e.show("a.xhtml")
    #expect(h.state.calls == 4) // 章の分(16KB と数える)を引いた残りに、1MB が4つ
  }

  @Test("待つのを取り消すか、窓を捨てたら、残りを広げない", arguments: [true, false])
  func dropped(_ cancel: Bool) async throws {
    let h = Heavy(200)
    var e: EPUBPage? = try await opened(h.find)
    weak let gone = e
    if cancel {
      let first = Task { [weak e] in try await e?.show("a.xhtml") }
      for _ in 0..<1200 where h.state.calls < 2 { try await Task.sleep(for: .milliseconds(10)) }
      first.cancel()
      await #expect(throws: CancellationError.self) { try await first.value }
    } else {
      try await e?.show("b.xhtml")
      _ = try await e?.run("for (let i = 0; i < 200; i += 1) { const m = new Image(); m.src = 'b.png?' + i; document.body.append(m) }")
      for _ in 0..<1200 where h.state.calls < 2 { try await Task.sleep(for: .milliseconds(10)) }
      e = nil
      for _ in 0..<1200 where gone != nil { try await Task.sleep(for: .milliseconds(10)) }
      #expect(gone == nil)
    }
    let left = h.state.calls
    try await Task.sleep(for: .seconds(1))
    #expect(h.state.calls <= left + 1 && left < 200, "\(left) → \(h.state.calls)")
  }

  /// 無音の wav(1秒 88,200 バイト)
  static func silence(_ bytes: Int) -> Data {
    var d = Data("RIFF".utf8)
    d += MadeZip.le(36 + bytes, 4)
    d += Data("WAVEfmt ".utf8)
    for (v, n) in [(16, 4), (1, 2), (1, 2), (44_100, 4), (88_200, 4), (2, 2), (16, 2)] { d += MadeZip.le(v, n) }
    d += Data("data".utf8)
    d += MadeZip.le(bytes, 4)
    return d + Data(count: bytes)
  }

  final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
  }

  @Test("音は、範囲を分けて何度も頼まれても開ける。広げるのは1回だけ")
  func ranges() async throws {
    let sound = Self.silence(2 << 20), c = Count()
    let e = try await EPUBPage.open({ path in
      if path == "a.wav" {
        c.add()
        return .init(data: sound, mime: "audio/wav")
      }
      return .init(data: Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body><audio id=\"a\" src=\"a.wav\" preload=\"auto\"></audio></body></html>".utf8), mime: "application/xhtml+xml")
    }, limit: .seconds(300), size: 8 << 20)
    let w = framed(e.view)
    try await e.show("a.xhtml")
    var r: [Double] = []
    for _ in 0..<600 {
      r = try #require(try await e.run("const a = document.getElementById('a'); return [a.readyState, a.error ? a.error.code : 0, a.duration || 0]") as? [Double])
      if r[0] >= 1 || r[1] > 0 { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(r[0] >= 1 && r[1] == 0 && Int(r[2]) == (2 << 20) / 88_200, "\(r)")
    #expect(c.value == 1)
    withExtendedLifetime(w) {}
  }

  @Test("1つの章に音がいくつあっても、返せる量までなら全部開ける。広げるのは1本に1回ずつ")
  func sounds() async throws {
    let sound = Self.silence(5 << 19), c = Count()
    let e = try await EPUBPage.open({ path in
      if path.hasSuffix(".wav") {
        c.add()
        return .init(data: sound, mime: "audio/wav")
      }
      return .init(data: Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><body>\((0..<3).map { "<audio src=\"\($0).wav\" preload=\"auto\"></audio>" }.joined())</body></html>".utf8), mime: "application/xhtml+xml")
    }, limit: .seconds(300), size: 12 << 20)
    let w = framed(e.view)
    try await e.show("a.xhtml")
    var r: [[Double]] = []
    for _ in 0..<600 {
      r = try #require(try await e.run("return [...document.querySelectorAll('audio')].map((a) => [a.readyState, a.error ? a.error.code : 0])") as? [[Double]])
      if r.allSatisfy({ $0[0] >= 1 || $0[1] > 0 }) { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(r.count == 3 && r.allSatisfy { $0[0] >= 1 && $0[1] == 0 }, "\(r)")
    #expect(c.value == 3)
    withExtendedLifetime(w) {}
  }

  @Test("範囲の読み方")
  func part() {
    for (range, want) in [("bytes=0-7", 0..<8), ("bytes=90-", 90..<100), ("bytes=90-999", 90..<100), ("bytes=-5", 95..<100), ("bytes=-500", 0..<100), ("bytes=99-99", 99..<100),
                          ("bytes=100-", nil), ("bytes=7-3", nil), ("bytes=-0", nil), ("bytes=-", nil), ("bytes=0-1,5-6", nil), ("items=0-7", nil), ("bytes=99999999999999999999-", nil)] as [(String, Range<Int>?)] {
      #expect(EPUBPage.Files.part(range, of: 100) == want, "\(range)")
    }
    #expect(EPUBPage.Files.part("bytes=-5", of: 0) == nil)
  }

  @Test("止める決まりを組めなければ、開かない")
  func noRules() async {
    await #expect(throws: EPUBPage.Refused.noRules) { _ = try await EPUBPage.open({ _ in nil }, rules: "[{", limit: .seconds(20)) }
  }

  @Test("リンクを押しても・フォームを送っても、外へも束の別のページへも移らない")
  func stays() async throws {
    let s = try LocalServer()
    let h = Hostile(try await s.start())
    defer { s.stop() }
    let e = try await opened(h.find)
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
    for _ in 0..<1200 where s.requests.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!s.requests.isEmpty && s.requests.allSatisfy { $0.hasPrefix("CONNECT yomirin.invalid:80 ") }, "\(s.requests.map { $0.prefix(40) })")
    let e = try await opened(h.find)
    let walls = e.view.configuration.websiteDataStore.proxyConfigurations
    #expect(walls.count == 1 && !walls[0].allowFailover && walls[0].matchDomains.isEmpty && walls[0].excludedDomains.isEmpty)
  }

  /// 行き止まりの中継を通らず、直接つながる番号(127.0.0.1 の書き方)
  static let near = ["127.0.0.1", "localhost", "LOCALHOST.", "127.1", "2130706433", "0x7f000001", "0177.0.0.1", "[::ffff:127.0.0.1]", "[::ffff:7f00:1]"]

  @Test("この Mac あての番号は、どう書いても中継を通らない。閉じた窓では、どの形でもつながれない")
  func near() async throws {
    let s = try LocalServer()
    let port = try await s.start()
    defer { s.stop() }
    let e = try await opened(books(Self.near.map { "http://\($0):\(port)" })), w = framed(e.view)
    for k in Self.near.indices {
      for p in ["refresh", "base", "media", "all"] {
        try await e.show("\(k)/text/\(p).xhtml")
        try await Task.sleep(for: .milliseconds(100))
      }
      for js in ["document.getElementById('link').click()", "document.getElementById('form').submit()", "location.href = document.getElementById('link').href"] { _ = try? await e.run(js) }
      try await Task.sleep(for: .milliseconds(200))
      #expect(s.connections == 0, "\(Self.near[k])")
    }
    withExtendedLifetime(w) {}
    for host in Self.near { // 中継だけの窓では届く(上の 0 が、書き方のせいでない証拠)
      var h = Hostile(port)
      h.out = "http://\(host):\(port)"
      let before = s.connections, o = OpenPage(h, store: EPUBPage.sealed())
      o.load("text/all.xhtml")
      for _ in 0..<1200 where s.connections == before { try await Task.sleep(for: .milliseconds(100)) }
      #expect(s.connections > before, "\(h.out)")
    }
  }

  /// 番号 → ページの束。道の先頭の数字で分ける
  func books(_ out: [String]) -> EPUBPage.Source {
    let all = out.map { o in var h = Hostile(1); h.out = o; return h }
    return { path in
      let parts = path.split(separator: "/")
      guard let k = parts.first.flatMap({ Int($0) }), all.indices.contains(k) else { return nil }
      return all[k].find(parts.dropFirst().joined(separator: "/"))
    }
  }

  @Test("となりの機器あての番号(169.254.…・fe80::…)も中継を通らない。閉じた窓では、つなごうともしない")
  func linkLocal() async throws {
    // 一度つながらなかった番号は、しばらく試されずに断られるので、毎回違う番号にする
    func hosts() -> [String] {
      let n = (0..<5).map { _ in (Int.random(in: 2...250), Int.random(in: 2...250)) }, hex = n.map { String(format: "%02x%02x", $0.0, $0.1) }
      return ["169.254.\(n[0].0).\(n[0].1)", "\(0xa9fe_0000 + n[1].0 << 8 + n[1].1)", "0xa9fe\(hex[2])", "[::ffff:169.254.\(n[3].0).\(n[3].1)]", "[fe80::\(hex[4]):1]"]
    }
    let ports = Array(Set((0..<40).map { _ in Int.random(in: 20_000...60_000) }).prefix(11))
    /// ports の口に跡が出るまで見る(times を決めなければ、取り消すまで)
    func watch(_ ports: [Int], _ times: Int = .max) async -> Set<Int> {
      var seen: Set<Int> = []
      var n = 0
      while n < times, seen.count < ports.count, !Task.isCancelled { seen.formUnion(reaching(ports)); n += 1; try? await Task.sleep(for: .milliseconds(50)) }
      return seen
    }
    // 閉じた窓: 5つの番号を続けて開き、その間ずっと見張る
    let mine = Array(ports[0..<5]), e = try await opened(books(zip(hosts(), mine).map { "http://\($0):\($1)" })), w = framed(e.view)
    let guardian = Task { await watch(mine + [0]) } // 0 は出ないので、取り消すまで見続ける
    for k in 0..<5 {
      for p in ["refresh", "media", "all"] {
        try await e.show("\(k)/text/\(p).xhtml")
        try await Task.sleep(for: .milliseconds(150))
      }
      _ = try? await e.run("document.getElementById('link').click()")
      try await Task.sleep(for: .milliseconds(150))
    }
    guardian.cancel()
    let seen = await guardian.value.union(reaching(mine))
    #expect(seen == [], "\(seen.map { mine.firstIndex(of: $0) ?? -1 })")
    withExtendedLifetime(w) {}

    // 中継だけの窓では出る(上の 0 が、番号のせいでない証拠)
    let theirs = Array(ports[5..<10]), open = zip(hosts(), theirs).map { host, port in var h = Hostile(1); h.out = "http://\(host):\(port)"; let o = OpenPage(h, store: EPUBPage.sealed()); o.load("text/all.xhtml"); return o }
    var out = await watch(Array(theirs[0..<4]), 400)
    #expect(out == Set(theirs[0..<4]), "169.254 の形は、どの機械でも出る")
    // fe80:: へ出る口の無い機械(仮の機械など)がある。WebKit を通さない素の接続でも跡が出ないときだけ、飛ばす
    let plain = NWConnection(host: NWEndpoint.Host(String(hosts()[4].dropFirst().dropLast())), port: NWEndpoint.Port(rawValue: UInt16(ports[10]))!, using: .tcp)
    plain.start(queue: .global())
    let can = await watch([ports[10]], 60) != []
    plain.cancel()
    if can {
      out = await watch([theirs[4]], 200)
      #expect(out == [theirs[4]], "fe80:: の形")
    } else {
      print("この機械では、素の接続でも fe80:: へ出ないので、fe80:: が中継を通らないことの確かめを飛ばす")
    }
    withExtendedLifetime(open) {}
  }

  @Test("名前も引かない。dns-prefetch は CSP でも中継でも止まらず、止める決まりだけが止めている")
  func names() async throws {
    let ear = NameEar(), plain = NameEar.name()
    defer { ear.stop() }
    Thread.detachNewThread { _ = gethostbyname(plain + ".local") }
    for _ in 0..<50 where !ear.heard(plain) { try await Task.sleep(for: .milliseconds(100)) }
    guard ear.heard(plain) else { return print("名前の問い合わせを聞けない機械なので、飛ばす") }
    for form in ["dns-prefetch", "preconnect", "preload"] {
      for closed in [true, false] {
        let name = NameEar.name()
        let d = Data("<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><link rel=\"\(form)\" as=\"image\" href=\"http://\(name).local/a\"/></head><body><p>あ</p><img src=\"http://\(name).local/b\" alt=\"\"/></body></html>".utf8)
        let find: EPUBPage.Source = { $0 == "a.xhtml" ? .init(data: d, mime: "application/xhtml+xml") : nil }
        if closed {
          let e = try await opened(find)
          try await e.show("a.xhtml")
          try await Task.sleep(for: .seconds(2))
          #expect(!ear.heard(name), "\(form)")
          _ = e
        } else {
          let c = WKWebViewConfiguration()
          c.websiteDataStore = form == "dns-prefetch" ? EPUBPage.sealed() : .nonPersistent()
          c.setURLSchemeHandler(EPUBPage.Files(id: "x", book: .init(source: find, sizes: { _ in nil }), headers: form == "dns-prefetch" ? EPUBPage.headers("x") : [:]), forURLScheme: EPUBPage.scheme)
          let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: c)
          v.load(URLRequest(url: URL(string: "\(EPUBPage.scheme)://x/a.xhtml")!))
          for _ in 0..<300 where !ear.heard(name) { try await Task.sleep(for: .milliseconds(100)) }
          #expect(ear.heard(name), "\(form)")
        }
      }
    }
  }

  @Test("束に無い道・束の外を指す道・別の id は開かない")
  func missing() async throws {
    let e = try await opened { ["a.xhtml", "../a.xhtml", "b/../../a.xhtml"].contains($0) ? .init(data: Data("<html xmlns='http://www.w3.org/1999/xhtml'><body/></html>".utf8), mime: "application/xhtml+xml") : nil }
    try await e.show("a.xhtml")
    for p in ["none.xhtml", "", "../a.xhtml", "b/../../a.xhtml", "b/../a.xhtml", "./a.xhtml", "a.xhtml?"] {
      await #expect(throws: EPUBPage.Refused.notShown) { try await e.show(p) }
    }
    let f = EPUBPage.Files(id: "one", book: .init(source: { _ in .init(data: Data(), mime: "text/plain") }, sizes: { _ in nil }), headers: [:])
    #expect(f.path(URL(string: "yomirin-epub://one/a")!) != nil)
    #expect(f.path(URL(string: "yomirin-epub://two/a")!) == nil)
    #expect(f.path(URL(string: "yomirin://one/a")!) == nil)
  }

  @Test("何も残さず、開くたびに別の id になる")
  func leavesNothing() async throws {
    let h = Hostile(1)
    let a = try await opened(h.find), b = try await opened(h.find)
    try await a.show("text/other.xhtml")
    try await b.show("text/other.xhtml")
    #expect(a.view.url?.host() != b.view.url?.host())
    #expect(!a.view.configuration.defaultWebpagePreferences.allowsContentJavaScript && !a.view.configuration.preferences.isFraudulentWebsiteWarningEnabled)
    #expect(EPUBPage.headers("x")["X-DNS-Prefetch-Control"] == "off")
    #expect(!a.view.configuration.websiteDataStore.isPersistent && !b.view.configuration.websiteDataStore.isPersistent)
  }
}
