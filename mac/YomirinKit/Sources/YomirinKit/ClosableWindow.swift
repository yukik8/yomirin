import AppKit

/// ⌘W で閉じる窓。メニューバーに常駐するアプリには「閉じる」のメニューが無いので、ここで受ける。
final class ClosableWindow: NSWindow {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
      performClose(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}
