// 「計測しますか?」(#74・#32)。本の窓の右上に、前のアプリを奪わない小さな板を出す。はい・いいえのどちらかで消える。
// 始まりは本人の操作だけ(不変条件 2)。

import AppKit

@MainActor
public final class PromptPanel {
  private var panel: NSPanel?
  private var onAnswer: ((Bool) -> Void)?
  /// いま出している本の窓 id(出していなければ nil)。
  public private(set) var isShowingFor: Int?

  public init() {}

  /// bounds は本の窓の位置(CGWindowList の座標・左上が原点)。
  public func show(title: String, near bounds: CGRect, for windowID: Int, onAnswer: @escaping (Bool) -> Void) {
    close()
    self.onAnswer = onAnswer
    isShowingFor = windowID
    let label = NSTextField(wrappingLabelWithString: "「\(title)」を計測しますか?")
    label.font = .systemFont(ofSize: 13)
    label.preferredMaxLayoutWidth = 260
    let yes = NSButton(title: "はい", target: self, action: #selector(answerYes))
    yes.keyEquivalent = "\r"
    let no = NSButton(title: "いいえ", target: self, action: #selector(answerNo))
    let buttons = NSStackView(views: [no, yes])
    buttons.spacing = 8
    let stack = NSStackView(views: [label, buttons])
    stack.orientation = .vertical
    stack.alignment = .trailing
    stack.spacing = 10
    stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)

    let size = stack.fittingSize
    let p = NSPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
      backing: .buffered, defer: false
    )
    p.titleVisibility = .hidden
    p.titlebarAppearsTransparent = true
    p.isFloatingPanel = true
    p.level = .floating
    p.hidesOnDeactivate = false
    p.becomesKeyOnlyIfNeeded = true
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    p.contentView = stack
    p.setFrameOrigin(Self.origin(for: size, near: bounds))
    p.orderFrontRegardless()
    panel = p
  }

  public func close() {
    panel?.orderOut(nil)
    panel = nil
    onAnswer = nil
    isShowingFor = nil
  }

  /// 本の窓の右上(少し内側)。CG の座標(左上が原点)を AppKit の座標(左下が原点)に直す。
  static func origin(for size: CGSize, near bounds: CGRect) -> NSPoint {
    let height = NSScreen.screens.first?.frame.height ?? 0
    return NSPoint(x: bounds.maxX - size.width - 24, y: height - bounds.minY - size.height - 48)
  }

  @objc private func answerYes() { answer(true) }
  @objc private func answerNo() { answer(false) }

  private func answer(_ yes: Bool) {
    let fn = onAnswer
    close()
    fn?(yes)
  }
}
