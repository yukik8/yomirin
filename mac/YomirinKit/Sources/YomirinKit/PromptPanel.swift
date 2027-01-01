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
    let label = NSTextField(wrappingLabelWithString: "「\(Self.short(title))」を計測しますか?")
    label.font = .systemFont(ofSize: 13)
    // 文の幅に合わせる(長ければ折り返す)。幅を決めないと、板が狭くなって両端が切れる
    let fit = label.sizeThatFits(NSSize(width: Self.maxTextWidth, height: .greatestFiniteMagnitude))
    let width = ceil(min(fit.width, Self.maxTextWidth))
    label.preferredMaxLayoutWidth = width
    label.translatesAutoresizingMaskIntoConstraints = false
    label.widthAnchor.constraint(equalToConstant: width).isActive = true
    let yes = NSButton(title: "はい", target: self, action: #selector(answerYes))
    yes.keyEquivalent = "\r"
    let no = NSButton(title: "いいえ", target: self, action: #selector(answerNo))
    let buttons = NSStackView(views: [no, yes])
    buttons.spacing = 8
    let stack = NSStackView(views: [label, buttons])
    stack.orientation = .vertical
    stack.alignment = .trailing
    stack.spacing = 10
    // 余白は外の箱で取る(NSStackView の edgeInsets は、右寄せのとき左の余白が効かず、文が切れる)
    stack.translatesAutoresizingMaskIntoConstraints = false
    let box = NSView()
    box.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 14),
      stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14),
    ])

    let size = box.fittingSize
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
    p.contentView = box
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

  static let maxTextWidth: CGFloat = 280

  /// 長い書名は後ろを省く(板が本を覆わないように)。
  static func short(_ title: String) -> String {
    title.count > 40 ? String(title.prefix(39)) + "…" : title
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
