// 画面を撮る、ただ1つの入口(#74・#75)。撮れるのは、本人が「読む」か「はい」を押してから、計測が終わるまで
// (不変条件 2)。その間だけ通る印(Pass)を出し、終わったら閉じる。印が古ければ撮らず、撮っている間に閉じたら
// 絵を渡さずに捨てる。ScreenCaptureKit を呼ぶのはこのファイルだけ(tests/apps/mac-capture.test.mjs で見る)。

import CoreGraphics
import Foundation
import ScreenCaptureKit

/// 窓のどこを撮るか(窓の中の pt)。
public enum ShotArea: Equatable, Sendable {
  /// 上から h pt / 下から h pt の帯
  case top(CGFloat)
  case bottom(CGFloat)
  /// 窓全体。pxPerPt が nil なら画面の細かさのまま
  case whole(pxPerPt: CGFloat?)

  func rect(in size: CGSize) -> CGRect {
    switch self {
    case .top(let h): CGRect(x: 0, y: 0, width: size.width, height: min(h, size.height))
    case .bottom(let h): CGRect(x: 0, y: max(0, size.height - h), width: size.width, height: min(h, size.height))
    case .whole: CGRect(origin: .zero, size: size)
    }
  }

  var pxPerPt: CGFloat? { if case .whole(let s) = self { s } else { nil } }
}

/// 撮った絵(メモリの中だけ)。
public struct Shot: Sendable {
  public let image: CGImage
  /// 窓の大きさ(pt)と、撮った所(窓の中の pt)
  public let window: CGSize
  public let rect: CGRect
  /// pt あたりの px
  public let scale: CGFloat

  public init(image: CGImage, window: CGSize, rect: CGRect, scale: CGFloat) {
    self.image = image
    self.window = window
    self.rect = rect
    self.scale = scale
  }

  /// 窓全体の絵から、窓の中の所を切り出す。
  func crop(_ area: ShotArea) -> Shot? { crop(area.rect(in: window)) }

  func crop(_ r: CGRect) -> Shot? {
    let r = r.intersection(rect)
    guard !r.isEmpty else { return nil }
    let px = CGRect(x: (r.minX - rect.minX) * scale, y: (r.minY - rect.minY) * scale, width: r.width * scale, height: r.height * scale)
    return image.cropping(to: px).map { Shot(image: $0, window: window, rect: r, scale: scale) }
  }

  /// 文字認識にかける細かさ(1pt あたりの px)
  static let readable: CGFloat = 2

  /// 文字認識にかける前に、2px/pt より粗い絵(Retina でないディスプレイ)を広げる。細かい絵はそのまま。
  /// 1倍のままだと、書名は9ページのうち2ページで外れ、本文の字の誤りは 1.08%。2倍に広げると 0 ページと 0.63%(3倍でも 0.62%・#75)
  func enlarged() -> Shot {
    let f = Self.readable / scale
    guard f > 1 else { return self }
    let w = Int((CGFloat(image.width) * f).rounded()), h = Int((CGFloat(image.height) * f).rounded())
    guard let ctx = CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return self }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage().map { Shot(image: $0, window: window, rect: rect, scale: Self.readable) } ?? self
  }
}

/// 撮る所(テストでは作りものに替える)。allowed は、待ったあと、本当に撮る直前に確かめる。
public protocol ScreenSource {
  @MainActor func shoot(windowID: Int, area: ShotArea, allowed: @MainActor () -> Bool) async throws -> Shot
}

@MainActor
public final class CaptureGate {
  /// 1回の計測の印。開くたびに新しい番号になる(同じ窓で始め直しても、前の印は通らない)。
  public struct Pass: Equatable, Sendable {
    let number: Int
    public let windowID: Int
    /// 撮ってよいか(よみりんの窓で開いた本の計測では、1枚も撮らない)
    var shoots = true
  }

  public enum Refused: Error, Equatable { case closed, noPermission, noWindow }

  private let source: any ScreenSource
  /// 撮るのを待つ長さ。ふつうは 0.2 秒もかからない。返ってこなければ諦め、次の見回りで撮り直す
  var limit: Duration = .seconds(5)
  private var number = 0
  public private(set) var current: Pass?

  public init(source: any ScreenSource = LiveScreen()) {
    self.source = source
  }

  /// 本人が始めた。前の印はここで通らなくなる。
  public func open(windowID: Int, shoots: Bool = true) -> Pass {
    number += 1
    let pass = Pass(number: number, windowID: windowID, shoots: shoots)
    current = pass
    return pass
  }

  public func close() { current = nil }

  public func isOpen(_ pass: Pass) -> Bool { current == pass }

  /// 撮る。閉じていれば撮らずに投げ、撮っている間に閉じたら絵を捨てて投げる。
  public func shoot(_ pass: Pass, _ area: ShotArea) async throws -> Shot {
    guard isOpen(pass), pass.shoots else { throw Refused.closed }
    let source = self.source
    let shot = try await within(limit) { [weak self] in
      try await source.shoot(windowID: pass.windowID, area: area) { self?.isOpen(pass) ?? false }
    }
    guard isOpen(pass) else { throw Refused.closed }
    return shot
  }
}

struct TimedOut: Error {}

/// 時間までに終わらなければ TimedOut を投げて先へ進む。撮影や文字認識の中で止まったものは取り消しても返らないことがあるので、
/// 終わるのは待たない(遅れて届いた結果は捨てる)。cancelled: 呼んだ側が取り消されたら、これだけ待ってやめる(nil なら時間まで待つ)。
/// halt: 止まったら、時間を待たずに、その理由を投げる。
@MainActor
func within<T: Sendable>(_ limit: Duration, cancelled: Duration? = nil, halt: Halt? = nil, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
  if let why = halt?.why { throw why }
  let race = Race<T>(), id = halt?.add { race.finish(.failure($0)) }
  defer { if let id { halt?.remove(id) } }
  return try await withTaskCancellationHandler {
    try await withCheckedThrowingContinuation { c in
      race.waiting = c
      race.work = Task { do { race.finish(.success(try await work())) } catch { race.finish(.failure(error)) } }
      race.clock = Task {
        guard (try? await Task.sleep(for: limit)) != nil else { return }
        race.finish(.failure(TimedOut()))
      }
    }
  } onCancel: {
    guard let cancelled else { return }
    Task { @MainActor in
      try? await Task.sleep(for: cancelled)
      race.finish(.failure(CancellationError()))
    }
  }
}

/// もう答えが来ないと分かったとき、待っているものを全部やめさせる(相手のプロセスが落ちたとき)
@MainActor
final class Halt {
  private(set) var why: (any Error)?
  private var waiting: [Int: (any Error) -> Void] = [:]
  private var next = 0

  func add(_ stop: @escaping (any Error) -> Void) -> Int {
    next += 1
    waiting[next] = stop
    return next
  }
  func remove(_ id: Int) { waiting[id] = nil }
  func stop(_ error: any Error) {
    why = error
    let all = waiting.values
    waiting = [:]
    for f in all { f(error) }
  }
  func reset() { why = nil }
}

@MainActor
private final class Race<T: Sendable> {
  var waiting: CheckedContinuation<T, any Error>?
  var work: Task<Void, Never>?
  var clock: Task<Void, Never>?

  func finish(_ r: Result<T, any Error>) {
    guard let c = waiting else { return }
    waiting = nil
    work?.cancel()
    clock?.cancel()
    c.resume(with: r)
  }
}

/// 本物の画面(ScreenCaptureKit)。本の窓1枚だけ・カーソルなし。ほかの窓は写らない。
public struct LiveScreen: ScreenSource {
  public init() {}

  @MainActor
  public func shoot(windowID: Int, area: ShotArea, allowed: @MainActor () -> Bool) async throws -> Shot {
    // 許可が無ければ何も呼ばない(説明なしにシステムの許可の窓を出さない。許可はメニューから本人が出す)
    guard CGPreflightScreenCaptureAccess() else { throw CaptureGate.Refused.noPermission }
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    guard allowed() else { throw CaptureGate.Refused.closed }
    guard let window = content.windows.first(where: { Int($0.windowID) == windowID }) else { throw CaptureGate.Refused.noWindow }
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let size = window.frame.size
    let rect = area.rect(in: size)
    let scale = area.pxPerPt ?? CGFloat(filter.pointPixelScale)
    let config = SCStreamConfiguration()
    if case .whole = area {} else { config.sourceRect = rect } // 窓全体は切り出しを指定しない(本物の Kindle で確かめた撮り方・#75)
    config.width = max(1, Int(rect.width * scale))
    config.height = max(1, Int(rect.height * scale))
    config.showsCursor = false
    config.includeChildWindows = false // 全画面の Kindle は上の帯の窓を子に持つ。一緒に撮ると、中身がその分だけ下へずれる
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    return Shot(image: image, window: size, rect: rect, scale: scale)
  }
}
