import AppKit

/// Native confirmation UI shared by temporary previews and default settings.
/// The helper owns the monotonic deadline and the independent watchdog.
@MainActor struct PreviewConfirmation {
  static let seconds = 15
  let alert = NSAlert()
  private let label = NSTextField(labelWithString: "")

  init(initial: String, target: String, forStartup: Bool) {
    alert.alertStyle = .informational
    alert.messageText = "保留新的显示设置吗？"
    alert.informativeText = "预览　\(target)\n原来　\(initial)"
    if forStartup { alert.informativeText += "\n确认后将应用并保存默认设置。" }
    alert.addButton(withTitle: "恢复原样").keyEquivalent = "\r"
    alert.addButton(withTitle: forStartup ? "确认并继续" : "保留至注销").keyEquivalent = ""
    label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    label.textColor = .secondaryLabelColor
    label.alignment = .center
    update(Self.seconds)
    label.frame = NSRect(x: 0, y: 0, width: 232, height: ceil(label.intrinsicContentSize.height))
    alert.accessoryView = label
    alert.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
  }

  func update(_ remaining: Int) {
    label.stringValue = "\(remaining) 秒后自动恢复"
    label.setAccessibilityLabel(label.stringValue)
  }
}
