// 本人が選んだ本を読む窓(#75)。1ページずつ窓に収めて見せ、← → ・スペース・左右の端のクリックでめくる。
// 見た目は docs/style.md の「静」。まわりには、計測中の演出(重ねる窓)が本文の外に描ける余白を残す。
// ダッシュボードの窓(PageWindow)とは分ける。ここから核や記録には触らない。

import AppKit

@MainActor
public final class BookWindowController: NSObject, NSWindowDelegate {
  public let book: PDFBook
  public var onClose: (() -> Void)?
  let window: NSWindow
  let view: BookPageView
  private var showing: Task<Void, Never>?
  private var finding: Task<Void, Never>?
  /// 作った絵(いまのページと、その前後)
  private var made: [Int: PDFPictures.Picture] = [:]
  private var madeFor = CGSize.zero
  /// 描き終えたページ(テスト用)
  private(set) var shown: Int?

  public init(_ book: PDFBook) {
    self.book = book
    let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
    let size = CGSize(width: min(820, screen.width * 0.9), height: min(1000, screen.height * 0.9))
    view = BookPageView(frame: CGRect(origin: .zero, size: size))
    window = Window(contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
    super.init()
    window.title = book.title
    window.contentView = view
    window.contentMinSize = CGSize(width: 360, height: 420)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.appearance = NSAppearance(named: .aqua) // 紙の色は、暗い画面でも変えない
    window.backgroundColor = BookPageView.ground
    window.titlebarAppearsTransparent = true
    window.delegate = self
    window.center()
    view.onTurn = { [weak self] in self?.turn($0) }
    view.step = { [weak book] in book?.step(left: $0) ?? 0 }
    view.onResize = { [weak self] in self?.show() }
    finding = Task { [book] in await book.findDirection() }
    show()
  }

  public func open() {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(view)
  }

  func turn(_ step: Int) {
    if book.turn(step) { show() }
  }

  /// いまのページを描く。絵ができるまでは前のページを残す(白く光らせない)。続けてめくったら、途中の絵は作らない。
  private func show() {
    let box = BookPageView.room(in: view.bounds.size), scale = window.backingScaleFactor
    let want = CGSize(width: box.width * scale, height: box.height * scale)
    if want != madeFor { (made, madeFor) = ([:], want) }
    let i = book.index
    view.place = (i + 1, book.count)
    made = made.filter { abs($0.key - i) <= 1 }
    if let p = made[i] { put(i, p) }
    showing?.cancel()
    showing = Task { [weak self, pictures = book.pictures, count = book.count] in
      // 先に、いまのページ。次に、次のページと前のページを作っておく
      for k in [i, i + 1, i - 1] where (0..<count).contains(k) {
        if self?.made[k] != nil { continue }
        let p = await pictures.picture(k, in: box.size, scale: scale)
        guard !Task.isCancelled, let self else { return }
        made[k] = p
        if k == i { put(i, p) }
      }
    }
  }

  private func put(_ i: Int, _ p: PDFPictures.Picture?) {
    view.picture = p
    shown = i
  }

  public func windowDidChangeBackingProperties(_ notification: Notification) { show() }

  public func windowWillClose(_ notification: Notification) {
    showing?.cancel()
    finding?.cancel()
    made = [:]
    onClose?()
  }

  /// メニューバーに常駐するアプリには「閉じる」のメニューが無いので、⌘W をここで受ける。
  private final class Window: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
        performClose(nil)
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }
}

/// 地の上に紙を1枚置き、下に「N / M」を出す。
final class BookPageView: NSView {
  static let ground = NSColor(srgbRed: 0xf6 / 255, green: 0xf0 / 255, blue: 0xe6 / 255, alpha: 1)
  static let paper = NSColor(srgbRed: 0xfd / 255, green: 0xfa / 255, blue: 0xf3 / 255, alpha: 1)
  static let ink = NSColor(srgbRed: 79 / 255, green: 58 / 255, blue: 44 / 255, alpha: 1)
  /// 押すとめくれる、左右の端の幅(窓の幅に対する割合)
  static let edge: CGFloat = 0.18

  var picture: PDFPictures.Picture? { didSet { needsDisplay = true } }
  var place = (page: 1, total: 1) { didSet { updateLabel() } }
  var onTurn: ((Int) -> Void)?
  /// 左(true)・右のとき、進むか戻るか
  var step: ((Bool) -> Int)?
  var onResize: (() -> Void)?
  private let label = NSTextField(labelWithString: "")

  override init(frame: NSRect) {
    super.init(frame: frame)
    let font = NSFont(name: "HiraMaruProN-W4", size: 12.5) ?? .systemFont(ofSize: 12.5)
    label.font = NSFont(descriptor: font.fontDescriptor.addingAttributes([.featureSettings: [[
      NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector,
    ]]]), size: 12.5) ?? font
    label.textColor = Self.ink.withAlphaComponent(0.68)
    label.alignment = .center
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    updateLabel()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("使わない") }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  /// 紙を置ける所。左右は広めに空け、下には番号を置く。
  static func room(in size: CGSize) -> CGRect {
    let side = min(64, size.width * 0.08)
    return CGRect(x: side, y: 20, width: max(1, size.width - side * 2), height: max(1, size.height - 20 - 44))
  }

  /// ページを収めた紙の場所(pt・左上が原点)
  static func sheet(_ page: CGSize, in size: CGSize) -> CGRect {
    let r = room(in: size), k = min(r.width / page.width, r.height / page.height)
    let w = page.width * k, h = page.height * k
    return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
  }

  func updateLabel() {
    label.stringValue = "\(place.page) / \(place.total)"
    setAccessibilityLabel("\(place.total) ページ中の \(place.page) ページ目")
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let h = label.intrinsicContentSize.height
    label.frame = CGRect(x: 0, y: bounds.height - 22 - h / 2, width: bounds.width, height: h)
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsDisplay = true
    if !inLiveResize { onResize?() }
  }

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    onResize?()
  }

  override func draw(_ dirtyRect: NSRect) {
    Self.ground.setFill()
    bounds.fill()
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    let sheet = picture.map { Self.sheet($0.page, in: bounds.size) } ?? Self.room(in: bounds.size)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: Self.ink.withAlphaComponent(0.10).cgColor)
    c.setFillColor(Self.paper.cgColor)
    c.fill(sheet)
    c.restoreGState()
    guard let image = picture?.image else { return }
    c.saveGState()
    c.interpolationQuality = .high
    c.translateBy(x: sheet.minX, y: sheet.maxY)
    c.scaleBy(x: 1, y: -1)
    c.draw(image, in: CGRect(origin: .zero, size: sheet.size))
    c.restoreGState()
  }

  override func keyDown(with event: NSEvent) {
    let m = event.modifierFlags.intersection([.command, .control, .option])
    guard m.isEmpty else { return super.keyDown(with: event) }
    switch event.specialKey {
    case .leftArrow?: onTurn?(step?(true) ?? 0)
    case .rightArrow?: onTurn?(step?(false) ?? 0)
    case .pageDown?: onTurn?(1)
    case .pageUp?: onTurn?(-1)
    default:
      guard event.charactersIgnoringModifiers == " " else { return super.keyDown(with: event) }
      onTurn?(event.modifierFlags.contains(.shift) ? -1 : 1)
    }
  }

  override func mouseDown(with event: NSEvent) {} // 押した所で mouseUp を受ける

  override func mouseUp(with event: NSEvent) {
    guard event.clickCount > 0 else { return } // 引きずったあとは、めくらない
    let x = convert(event.locationInWindow, from: nil).x
    if x < bounds.width * Self.edge { onTurn?(step?(true) ?? 0) } else if x > bounds.width * (1 - Self.edge) { onTurn?(step?(false) ?? 0) }
  }
}
