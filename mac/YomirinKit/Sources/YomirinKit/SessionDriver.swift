// 計測の始まりから終わりまでの境(#74)。前の窓の知らせ・「読む」「はい」・鼓動・終わりを、核に渡す前にここで受け、
//   - 本人が始めるまで撮らない・終えたらすぐ撮るのをやめる(CaptureGate の印を出す・閉じるのはここだけ)
//   - 計測中の窓の本が、始めた本のままかを確かめてから核へ渡す(BookIdentity)。確かめられない間は記録を止める
//   - 待っている間に、終わった・前の窓が替わった結果は捨てる
// 画面にも WebView にも触らないので、作りものの画面と本物の核でテストできる。

import CoreGraphics
import Foundation

@MainActor
public final class SessionDriver {
  public typealias Core = @MainActor (_ fn: String, _ args: [Any]) async throws -> Any?

  /// 「読む」の結果。
  public enum Start: Equatable, Sendable {
    case started
    case needsOnboarding
    /// 本のアプリの窓が前に無い
    case noBook
    /// 本を開いていない・書名が読めない(推し量って始めない)
    case unreadable
    case noPermission
    case busy
    case failed(String)
  }

  struct Live {
    let pass: CaptureGate.Pass
    let book: BookWindow
    /// 窓の題では本が分からず、帯を読んで確かめる(Kindle)
    let byBands: Bool
    var identity: BookIdentity
    var sessionID: String?
  }

  /// 核に最後に伝えた、計測中の窓のようす
  private enum Told { case here, unsure, away }

  public let gate: CaptureGate
  let reader: BookBands.Reader
  private let core: Core
  private let liveFront: @MainActor () -> FrontState
  private let now: @MainActor () -> Date
  /// 決まった間隔で繰り返す。返したものを呼ぶとやめる(テストでは作りものに替える)
  public typealias Every = @MainActor (_ interval: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> () -> Void
  private let every: Every
  /// 鼓動の間隔(秒。核の SESSION.dwellTickMs)。時計は計測ごとに、始めたときから数える
  public var tickInterval: TimeInterval?
  private var stopTicking: (() -> Void)?

  public private(set) var front: FrontState = .none
  public private(set) var measuring = false
  private(set) var live: Live?
  private var told = Told.here
  /// 書き込みの失敗などで、核に伝わっていない計測中の窓の知らせ(古い順)。見回りのたびに伝え直す
  private var untold: [(number: Int, fn: String, args: [Any])] = []
  private var reports = 0
  private var starting = false
  /// 前の窓が替わるたびに増やす(待っている間に替わった結果を捨てる)
  private var frontNumber = 0
  private var checking: Task<BookVerdict?, Never>?
  private var checkedAt = Date.distantPast
  static let checkInterval: TimeInterval = 2
  /// めくりの動きの途中なら見回りを待つ長さ(動きが続いても、これより先へは延ばさない)
  static let movingGrace: TimeInterval = 2

  /// 「計測しますか?」を出す(nil なら引っ込める)。
  public var onPrompt: ((BookWindow?) -> Void)?
  /// 撮るのをやめた(終わり・始められなかった)。
  public var onStop: (() -> Void)?
  /// 始めた本の画面だと言えなくなった(離れた・確かめられない)。いまのページを読む速さの標本にしない。
  public var onLost: (() -> Void)?
  /// ページがめくりの動きの途中か(途中の絵では帯を読めないことがある)。
  public var isMoving: (() -> Bool)?
  /// その窓が見えなくなったが、戻るのか閉じたのか、まだ分からないか(FrontWindowWatcher.isAwaited)。
  public var isAwaited: ((Int) -> Bool)?
  /// 帯を読めた(ページ表示)。
  public var onBands: ((BookBands.Info) -> Void)?

  public init(
    gate: CaptureGate, reader: BookBands.Reader? = nil, core: @escaping Core,
    liveFront: @escaping @MainActor () -> FrontState = { FrontWindowWatcher.liveFront() },
    now: @escaping @MainActor () -> Date = { Date() },
    every: @escaping Every = { interval, fire in
      let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { fire() } }
      return { t.invalidate() }
    }
  ) {
    self.gate = gate
    self.reader = reader ?? BookBands.Reader(gate: gate)
    self.core = core
    self.liveFront = liveFront
    self.now = now
    self.every = every
  }

  public var sessionID: String? { live?.sessionID }

  // MARK: 始める

  /// メニューの「読む」。Kindle は、ここで初めて窓の帯を撮って書名を読む。
  /// asked: 始める相手。渡したら、前にあるのがその本の窓のときだけ始める。
  public func read(_ asked: FrontState? = nil) async -> Start {
    guard !starting, live == nil else { return .busy }
    starting = true
    defer { starting = false }
    onPrompt?(nil)
    guard await onboarded() else { return .needsOnboarding } // 最初の設定の前は、撮りも測りもしない
    let front = liveFront()
    if let asked, !asked.isSameBook(front) { return .noBook }
    switch front {
    case .none:
      return .noBook
    case .book(let b):
      open(b, byBands: false)
      return await begin("fromMenu", [Self.dict(b)])
    case .unnamed(let w):
      let pass = gate.open(windowID: w.windowID)
      let info: BookBands.Info
      do { info = try await reader.read(pass) } catch {
        if gate.isOpen(pass) { stop() }
        return (error as? CaptureGate.Refused) == .noPermission ? .noPermission : .unreadable
      }
      guard gate.isOpen(pass) else { return .failed("始める前に終えた") }
      guard info.isBook, let title = info.title, liveFront().windowID == w.windowID else {
        stop()
        return .unreadable
      }
      let b = BookWindow(site: w.site, title: title, windowID: w.windowID, bounds: w.bounds)
      live = Live(pass: pass, book: b, byBands: true, identity: BookIdentity(title: title))
      told = .here
      checkedAt = now()
      return await begin("fromMenu", [Self.dict(b)])
    }
  }

  /// 本の窓を前へ戻したあとの「読む」。前に来るまで待ち(tries 回・0.05 秒おき)、来なければ始めない
  /// (待つ間に本人が別の本を前に出したら、そちらを測り始めてしまう)。
  func readWhenFront(_ asked: FrontState, tries: Int = 60) async -> Start {
    for _ in 0..<tries where !asked.isSameBook(liveFront()) { try? await Task.sleep(for: .milliseconds(50)) }
    return await read(asked)
  }

  /// 「計測しますか?」の「はい」。たずねた本が、まだ前にあるときだけ。
  public func answeredYes(_ book: BookWindow) async -> Start {
    guard !starting, live == nil else { return .busy }
    starting = true
    defer { starting = false }
    guard await onboarded() else { return .needsOnboarding }
    guard case .book(let b) = liveFront(), b.windowID == book.windowID, b.key == book.key else { return .noBook }
    open(b, byBands: false)
    return await begin("fromPrompt", [b.windowID, b.key])
  }

  private func open(_ b: BookWindow, byBands: Bool) {
    live = Live(pass: gate.open(windowID: b.windowID, shoots: b.site != ReadingApps.own), book: b, byBands: byBands, identity: BookIdentity(title: b.title))
    told = .here
  }

  private func begin(_ fn: String, _ args: [Any]) async -> Start {
    let pass = live?.pass
    do {
      let r = try await core(fn, args) as? [String: Any]
      if r?["ok"] as? Bool == true { return .started }
      if live?.pass == pass { stop() }
      return .failed(r?["error"] as? String ?? "?")
    } catch {
      if live?.pass == pass { stop() }
      return .failed(String(describing: error))
    }
  }

  public func onboarded() async -> Bool {
    let r = try? await core("fromPage", [["type": "get_status"]]) as? [String: Any]
    return ((r?["state"] as? [String: Any])?["onboarded_at"] as? NSNumber) != nil
  }

  /// 核が、本の上の絵をつなげと言ってきた(セッションを作ったところ)。本人が始めた窓でなければ断る。
  public func attach(windowID: Int, sessionID: String) throws {
    guard let l = live, l.book.windowID == windowID, gate.isOpen(l.pass) else { throw CaptureGate.Refused.closed }
    live?.sessionID = sessionID
    // 鼓動は1回で 20 秒ぶん。アプリを開いたときからの時計だと、始めて数秒で1回入る
    stopTicking?()
    stopTicking = tickInterval.map { every($0) { [weak self] in Task { await self?.tick() } } }
  }

  // MARK: 終わる

  /// 「終える」。核の片付けを待たずに、撮るのは先にやめる。
  public func end() async {
    stop()
    _ = try? await core("end", [])
  }

  /// 核から: 計測中の印。
  public func indicator(_ on: Bool) {
    measuring = on
    // 始めている途中(まだセッションが無い)に届いた「終わった」は、前の計測の片付け。開けたばかりの入口を閉じない
    if !on, !(starting && live?.sessionID == nil) { stop() }
  }

  /// 撮るのをやめ、撮ったもの・読んだものを捨てる。待っているものは、印が閉じるので届かない。
  func stop() {
    gate.close()
    stopTicking?()
    stopTicking = nil
    reader.forget()
    live = nil
    untold = []
    checking = nil
    onStop?()
  }

  /// at: 閉じた時刻(閉じたと言えるまで待った分を、記録に入れない)
  public func windowClosed(_ id: Int, at: Date = Date()) async {
    if live?.book.windowID == id { stop() }
    _ = try? await core("onClosed", [id, (at.timeIntervalSince1970 * 1000).rounded()])
  }

  // MARK: 計測の間

  /// 前の窓が替わった。
  public func frontChanged(_ state: FrontState) async {
    front = state
    frontNumber += 1
    onPrompt?(nil) // たずねている本が前から外れた(同じ窓で本が替わった)
    if let l = live, state.windowID == l.book.windowID {
      await check(fresh: true) // 窓は同じ。本が同じかを確かめてから伝える
      return
    }
    if live != nil, told != .away {
      AppModel.debug("本: 前から外れた")
      told = .away
      onLost?()
    }
    await tell(state)
  }

  /// 前の窓を核へ伝え、たずねるなら「計測しますか?」を出す。書名の分からない窓は、本でないのと同じに伝える。
  private func tell(_ state: FrontState) async {
    let n = frontNumber
    var arg: Any = NSNull()
    if case .book(let b) = state { arg = Self.dict(b) }
    if live != nil { return await report("onFront", [arg]) } // 計測中はたずねない
    let r = try? await core("onFront", [arg]) as? [String: Any]
    guard r?["prompt"] is [String: Any], n == frontNumber, live == nil, !starting, case .book(let b) = state else { return }
    onPrompt?(b)
  }

  /// 計測中の窓の知らせを核へ。失敗したら取っておく(消えると、離脱が記録から抜けたり、戻ったのに離れたままになって鼓動が入らなくなる)。
  private func report(_ fn: String, _ args: [Any]) async {
    guard let pass = live?.pass else { return }
    reports += 1
    let n = reports
    guard untold.isEmpty else {
      untold.append((n, fn, args))
      return await retell()
    }
    do { _ = try await core(fn, args) } catch {
      // 待っている間に次の知らせが出ていたら、古いほうは伝え直さない(順が逆になる)
      if live?.pass == pass, n == reports { untold.append((n, fn, args)) }
    }
  }

  private func retell() async {
    while let r = untold.first {
      do { _ = try await core(r.fn, r.args) } catch { return }
      if untold.first?.number == r.number { untold.removeFirst() }
    }
  }

  /// 1 秒ごとの見回り。帯で確かめる本は 2 秒ごと(確かめられない間は毎回)に読み直す。
  public func poll() async {
    await retell()
    guard let l = live, l.sessionID != nil, front.windowID == l.book.windowID else { return }
    // 窓の題で分かる本は、題が替われば前の窓の知らせで来る。離れたと伝えたあと、知らせの前に戻っていたときだけ見直す
    guard l.byBands || told != .here else { return }
    let since = now().timeIntervalSince(checkedAt)
    guard told == .unsure || since >= Self.checkInterval else { return }
    if told == .here, since < Self.checkInterval + Self.movingGrace, isMoving?() == true { return }
    await check()
  }

  /// 鼓動の見回り。始めた本のままだと確かめてから、核に数えさせる。
  public func tick() async {
    guard measuring, live?.sessionID != nil else { return }
    let n = frontNumber
    guard await check() == .same, n == frontNumber, live != nil else { return }
    // 前の鼓動から今までに別の本らしい書名が見えていたら、この回は数えない(別の本の時間が混じる)
    if live?.identity.takeDoubt() == true {
      AppModel.debug("鼓動を数えない(前の鼓動から今までに、違うかもしれない書名が見えた)")
      return
    }
    _ = try? await core("tick", [])
  }

  /// いまの本を確かめ、替わったことを核へ伝える。終わった・前の窓が替わったなら nil。
  /// fresh: 走っている確かめに相乗りしない(前の窓が替わる前に撮ったものかもしれない)。
  @discardableResult
  func check(fresh: Bool = false) async -> BookVerdict? {
    guard let l = live else { return nil }
    if let c = checking {
      let v = await c.value
      if !fresh { return v }
      if live?.pass != l.pass { return nil }
    }
    let n = frontNumber
    let task = Task { await self.verdict(l, n) }
    checking = task
    let v = await task.value
    if checking == task { checking = nil }
    return v
  }

  /// この1枚(窓全体)に写っているのが、始めた本か。本文を読む・めくりを数える前に、その本文と同じ1枚で確かめる。
  /// 窓の題で分かる本は、撮ったあとの窓の題で見る(題と中身が同じ瞬間に替わるかは、読書アプリしだい)。
  func verify(_ shot: Shot, _ pass: CaptureGate.Pass) async -> Bool {
    guard let l = live, l.pass == pass else { return false }
    return await verdict(l, frontNumber, shot: shot) == .same
  }

  /// いま、始めた本の窓が前にあり、本を確かめられているか(撮る前・読んだ字を渡す前に見る。何も撮らない)。
  func isHere(_ pass: CaptureGate.Pass) -> Bool {
    guard let l = live, l.pass == pass, gate.isOpen(pass), told == .here else { return false }
    switch liveFront() {
    case .none: return false
    case .book(let b): return b.windowID == l.book.windowID && b.key == l.book.key
    case .unnamed(let w): return l.byBands && w.windowID == l.book.windowID
    }
  }

  /// 始めた窓が前にあり、離れたとはまだ言えないか(本を確かめられない間も含む)。
  func isInFront(_ pass: CaptureGate.Pass) -> Bool {
    guard let l = live, l.pass == pass, gate.isOpen(pass), told != .away else { return false }
    return place(of: l) != .away
  }

  /// 始めた窓が前にあるか(.same)。見えないだけなら .unsure、前に無ければ .away
  private func place(of l: Live) -> BookVerdict {
    liveFront().windowID == l.book.windowID ? .same : isAwaited?(l.book.windowID) == true ? .unsure : .away
  }

  /// 同じ窓が前にあるまま、本を離れたか(Kindle の本の一覧に戻った)。
  var hasLeft: Bool { live != nil && told == .away }

  /// 始めた本の中で、ページの一覧・目次・検索を開いているか(離れてはいないが、本文は見えていない)。
  var isAside: Bool { live?.identity.aside ?? false }

  private func verdict(_ l: Live, _ n: Int, shot: Shot? = nil) async -> BookVerdict? {
    let state = liveFront()
    var v: BookVerdict
    if state.windowID != l.book.windowID {
      v = place(of: l)
    } else if case .book(let b) = state {
      v = b.key == l.book.key ? .same : .different
    } else if l.byBands {
      checkedAt = now()
      let info = if let shot { try? await reader.read(l.pass, whole: shot, book: l.book.title) } else { try? await reader.read(l.pass, book: l.book.title) }
      guard live?.pass == l.pass, gate.isOpen(l.pass), n == frontNumber else { return nil }
      v = place(of: l)
      if v == .same { v = live?.identity.judge(info, at: now()) ?? .unsure }
      if v == .same, let info { onBands?(info) }
    } else {
      v = .unsure
    }
    guard live?.pass == l.pass, n == frontNumber else { return nil }
    await settle(v, l)
    return v
  }

  /// 確かめた結果を核へ。替わったときだけ伝える。
  func settle(_ v: BookVerdict, _ l: Live) async {
    switch v {
    case .same:
      guard told != .here else { return }
      AppModel.debug("本: 確かめられた(続きから)")
      told = .here
      await report("onFront", [Self.dict(l.book)])
    case .unsure:
      guard told == .here else { return } // 離れている間は、離れたまま
      AppModel.debug("本: 確かめられない(数えずに待つ)")
      told = .unsure
      onLost?()
      await report("onUnsure", [l.book.windowID])
    case .away:
      guard told != .away else { return }
      AppModel.debug("本: 離れた")
      told = .away
      onLost?()
      await report("onFront", [NSNull()])
    case .different:
      // 前の本の計測を終える。新しい本は、本人がもう一度始めるまで測らない
      stop()
      _ = try? await core("onBookChanged", [l.book.windowID])
      if case .book = front { await tell(front) }
    }
  }

  static func dict(_ b: BookWindow) -> [String: Any] {
    ["window_id": b.windowID, "site": b.site, "title": b.title, "key": b.key]
  }
}
