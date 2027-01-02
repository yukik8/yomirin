// 本人が選んだ本を読む窓(#75)。1ページずつ窓に収めて見せ、← → ・スペース・左右の端のクリックでめくる。
// 見た目は docs/style.md の「静」。まわりには、計測中の演出(重ねる窓)が本文の外に描ける余白を残す。
// ダッシュボードの窓(PageWindow)とは分ける。ここから核や記録には触らない(計測とのつなぎは BookFlow)。

import AppKit

@MainActor
public final class BookWindowController: NSObject, NSWindowDelegate {
  let book: any WindowBook
  public var onClose: (() -> Void)?
  /// 窓が前に来た・外れた、本の鍵ができた
  public var onFront: (() -> Void)?
  /// 本人がめくる向きを選んだ
  public var onDirection: (() -> Void)?
  /// 計測中だけ(BookFlow)
  var onEvent: ((BookFlow.Event) -> Void)?
  let window: NSWindow
  let view: BookPageView
  private var showing: Task<Void, Never>?
  private var blanking: Task<Void, Never>?
  private var finding: Task<Void, Never>?
  private var speaking: Task<Void, Never>?
  /// 読み上げを使っているか(テストで替える)
  var speaks = { NSWorkspace.shared.isVoiceOverEnabled }
  /// いま絵が出ている1枚。めくって絵を待つ間は nil
  private(set) var leaf: Leaf?
  var shown: Int? { leaf?.id }
  /// その絵を出したときの紙の場所
  private var placed: CGRect?
  /// 絵が来るまで、前のページを残しておく長さ。過ぎたら白い紙にする(番号と違うページを見せ続けない)
  static let patience: Duration = .milliseconds(300)

  init(_ book: any WindowBook) {
    self.book = book
    let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
    let size = CGSize(width: min(1000, screen.width * 0.9), height: min(1000, screen.height * 0.9))
    view = BookPageView(frame: CGRect(origin: .zero, size: size))
    window = ClosableWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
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
    view.onMenu = { [weak self] in self?.menu() }
    finding = Task { [weak self, book] in
      await book.findKey() // 先に作る。向きを調べるのは、重い本では1分を超える
      guard !Task.isCancelled else { return }
      self?.onFront?()
      await book.findDirection()
      guard !Task.isCancelled, book.rightToLeft == true else { return }
      self?.onEvent?(.moved)
    }
    show()
  }

  public func open() {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(view)
  }

  /// 前の窓の見張り(FrontWindowWatcher)に渡す形。鍵ができるまでは、本とみない。
  public var front: FrontState {
    guard let key = book.key else { return .none }
    let top = NSScreen.screens.first?.frame.height ?? 0, f = window.frame
    return .book(BookWindow(site: ReadingApps.own, title: book.title, windowID: window.windowNumber, bounds: CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height), key: key))
  }

  /// いまの紙の場所(題の帯も入れた、窓の左上が原点の pt。重ねる窓の座標と同じ)
  var sheet: CGRect { view.paper.offsetBy(dx: 0, dy: window.frame.height - view.frame.height) }

  func turn(_ step: Int) {
    if book.turn(step) {
      show()
    } else if step > 0, leaf?.isLast == true {
      onEvent?(.past)
    }
  }

  /// 本人がめくる向きを替える。
  public func flip() {
    book.chosen = !(book.rightToLeft ?? false)
    onDirection?()
    onEvent?(.moved)
  }

  /// 「← で進む」。印が付いていれば、いまその向き。
  public func directionItem() -> NSMenuItem {
    let i = NSMenuItem(title: "← で進む", action: #selector(flipFromMenu), keyEquivalent: "")
    i.target = self
    i.state = book.rightToLeft == true ? .on : .off
    return i
  }

  private func menu() -> NSMenu {
    let m = NSMenu()
    m.addItem(directionItem())
    return m
  }

  @objc private func flipFromMenu() { flip() }

  /// いまの1枚を描く。続けてめくったら、途中の絵は待たない。
  private func show() {
    let fit = Fit(box: BookPageView.room(in: view.bounds.size).size, scale: window.backingScaleFactor)
    showing?.cancel()
    blanking?.cancel()
    if let l = book.ready(fit) {
      put(l)
    } else if shown == nil || shown != book.here {
      leaf = nil
      blanking = Task { [weak self] in
        try? await Task.sleep(for: Self.patience)
        guard !Task.isCancelled else { return }
        self?.view.image = nil
        self?.view.note = nil
        self?.view.spoken = nil
        self?.onEvent?(.blank)
      }
    }
    view.position = book.position ?? view.position
    showing = Task { [weak self, book] in
      guard let l = await book.make(fit), !Task.isCancelled else { return }
      self?.put(l)
      await book.prepare(fit)
    }
  }

  /// 絵が出た(絵にできないページは、白い紙が出た)。
  private func put(_ l: Leaf) {
    blanking?.cancel()
    if let size = l.size { view.page = size }
    view.image = l.image
    view.note = l.note
    view.position = book.position ?? view.position
    let same = shown == l.id, again = same && leaf?.form == l.form, moved = placed != sheet
    (leaf, placed) = (l, sheet)
    if !again { speak(l) }
    if !same { onEvent?(.shown(l.id)) } else if moved || !again { onEvent?(.moved) }
  }

  /// 絵だけの窓なので、読み上げ(VoiceOver)には、いまの1枚の字を渡す。字を取るのに時間のかかる本もあるので、使っているときだけ。
  private func speak(_ l: Leaf) {
    speaking?.cancel()
    view.spoken = l.note
    guard l.note == nil, speaks() else { return }
    speaking = Task { [weak self, book] in
      let p = try? await book.read(l)
      guard !Task.isCancelled, let p else { return }
      // 行の変わり目は、英字が続くときだけ空ける
      self?.view.spoken = p.lines.reduce("") { $0 + ($0.last?.isASCII == true && $1.text.first?.isASCII == true ? " " : "") + $1.text }
    }
  }

  public func windowDidChangeBackingProperties(_ notification: Notification) { show() }
  public func windowDidBecomeMain(_ notification: Notification) { onFront?() }
  public func windowDidResignMain(_ notification: Notification) { onFront?() }

  public func windowWillClose(_ notification: Notification) {
    showing?.cancel()
    blanking?.cancel()
    finding?.cancel()
    speaking?.cancel()
    onClose?()
  }
}

/// 地の上に紙を1枚置き、下に「N / M」を出す。
final class BookPageView: NSView {
  static let ground = NSColor(srgbRed: 0xf6 / 255, green: 0xf0 / 255, blue: 0xe6 / 255, alpha: 1)
  static let paper = NSColor(srgbRed: 0xfd / 255, green: 0xfa / 255, blue: 0xf3 / 255, alpha: 1)
  static let ink = NSColor(srgbRed: 79 / 255, green: 58 / 255, blue: 44 / 255, alpha: 1)
  /// 押すとめくれる、左右の端の幅(窓の幅に対する割合)
  static let edge: CGFloat = 0.18

  /// いまのページの絵。nil なら白い紙
  var image: CGImage? { didSet { needsDisplay = true } }
  /// 紙の形(絵が出たページの大きさ・pt)
  var page: CGSize? { didSet { needsDisplay = true; needsLayout = true } }
  /// いまの紙の場所(pt・左上が原点)
  var paper: CGRect { page.map { Self.sheet($0, in: bounds.size) } ?? Self.room(in: bounds.size) }
  /// 白い紙の真ん中に出す一言(本の字ではない。計測にも入れない)
  var note: String? { didSet { if note != oldValue { noteLabel.stringValue = note ?? ""; needsLayout = true } } }
  var position: BookPosition? { didSet { if position != oldValue { updateLabel() } } }
  /// 読み上げ(VoiceOver)に渡す、いまの1枚の字
  var spoken: String? {
    didSet {
      guard spoken != oldValue else { return }
      setAccessibilityRole(spoken == nil ? .image : .staticText)
      setAccessibilityValue(spoken)
      NSAccessibility.post(element: self, notification: .valueChanged)
    }
  }
  var onTurn: ((Int) -> Void)?
  /// 左(true)・右のとき、進むか戻るか
  var step: ((Bool) -> Int)?
  var onResize: (() -> Void)?
  var onMenu: (() -> NSMenu?)?
  private var pressed: CGPoint?
  private let label = NSTextField(labelWithString: "")
  private let noteLabel = NSTextField(labelWithString: "")

  override init(frame: NSRect) {
    super.init(frame: frame)
    let font = NSFont(name: "HiraMaruProN-W4", size: 12.5) ?? .systemFont(ofSize: 12.5)
    label.font = NSFont(descriptor: font.fontDescriptor.addingAttributes([.featureSettings: [[
      NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType, .selectorIdentifier: kMonospacedNumbersSelector,
    ]]]), size: 12.5) ?? font
    label.textColor = Self.ink.withAlphaComponent(0.68)
    label.alignment = .center
    addSubview(label)
    noteLabel.font = NSFont(name: "HiraMaruProN-W4", size: 15) ?? .systemFont(ofSize: 15)
    noteLabel.textColor = Self.ink.withAlphaComponent(0.68)
    noteLabel.alignment = .center
    addSubview(noteLabel)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    updateLabel()
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError("使わない") }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  /// 紙を置ける所。左右は広めに空け(計測中の小さな話は、余白が 110pt あれば置ける)、下には番号を置く。
  static func room(in size: CGSize) -> CGRect {
    let side = min(120, size.width * 0.12)
    return CGRect(x: side, y: 20, width: max(1, size.width - side * 2), height: max(1, size.height - 20 - 44))
  }

  /// ページを収めた紙の場所(pt・左上が原点)
  static func sheet(_ page: CGSize, in size: CGSize) -> CGRect {
    let r = room(in: size), k = min(r.width / page.width, r.height / page.height)
    let w = page.width * k, h = page.height * k
    return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
  }

  func updateLabel() {
    label.stringValue = position?.shown ?? ""
    setAccessibilityLabel(position?.spoken ?? "")
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let h = label.intrinsicContentSize.height
    label.frame = CGRect(x: 0, y: bounds.height - 22 - h / 2, width: bounds.width, height: h)
    let n = noteLabel.intrinsicContentSize.height
    noteLabel.frame = CGRect(x: 0, y: paper.midY - n / 2, width: bounds.width, height: n)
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
    let sheet = paper
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: Self.ink.withAlphaComponent(0.10).cgColor)
    c.setFillColor(Self.paper.cgColor)
    c.fill(sheet)
    c.restoreGState()
    guard let image else { return }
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

  override func mouseDown(with event: NSEvent) { pressed = event.locationInWindow }

  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil }
    // 引きずったあとは、めくらない
    guard let p = pressed, hypot(event.locationInWindow.x - p.x, event.locationInWindow.y - p.y) < 5 else { return }
    let x = convert(event.locationInWindow, from: nil).x
    if x < bounds.width * Self.edge { onTurn?(step?(true) ?? 0) } else if x > bounds.width * (1 - Self.edge) { onTurn?(step?(false) ?? 0) }
  }

  override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }
}
