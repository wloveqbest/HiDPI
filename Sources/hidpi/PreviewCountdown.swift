import AppKit
import HiDPICore

/// 临时切换和保存默认设置共用同一个系统确认框。
/// 这里只显示倒计时，截止时间和超时退出由预览进程单独控制。
@MainActor struct PreviewConfirmation {
  static let seconds = DisplayTiming.confirmationSeconds
  let alert = NSAlert()
  private let label = NSTextField(labelWithString: "")

  init(initial: String, target: String, forStartup: Bool, loginEnabled: Bool = true) {
    alert.alertStyle = .informational
    alert.messageText = forStartup ? "使用这个显示模式吗？" : "保留新的显示模式吗？"
    alert.informativeText = "预览　\(target)\n原先　\(initial)"
    if forStartup {
      alert.informativeText += "\n确认后将应用颜色选项并保存默认设置。"
      if !loginEnabled {
        alert.informativeText += "\n开机自启已关闭，下次登录需手动打开 HiDPI。"
      }
    }
    // 外屏暂时没有画面时仍可用回车恢复。只有明确选择第二个按钮才保留预览。
    let restore = alert.addButton(withTitle: "恢复原样")
    restore.keyEquivalent = "\r"
    restore.setAccessibilityHelp("恢复 \(initial)。也可以按回车键或 Esc 键。")
    let keep = alert.addButton(withTitle: forStartup ? "确认并继续" : "保留至注销")
    keep.keyEquivalent = ""
    keep.setAccessibilityHelp(forStartup ? "继续应用并保存默认设置。" : "只在本次登录期间保留此模式。")
    label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    label.alignment = .center
    update(Self.seconds)
    label.frame = NSRect(x: 0, y: 0, width: 232, height: ceil(label.intrinsicContentSize.height))
    alert.accessoryView = label
    alert.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
  }

  /// 恢复按钮已绑定回车，另为本确认框处理 Esc 和 Command 加句点键。
  /// 退出模态循环（包括倒计时结束或原屏幕断开）时立即移除监听。
  func runModal() -> NSApplication.ModalResponse {
    let window = alert.window
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard event.window === window, NSApp.modalWindow === window else { return event }
      let keys = event.modifierFlags.intersection([.command, .option, .control, .shift])
      let key = event.charactersIgnoringModifiers
      guard (keys.isEmpty && key == "\u{1b}") || (keys == .command && key == ".") else { return event }
      NSApp.stopModal(withCode: .alertFirstButtonReturn)
      return nil
    }
    defer { if let monitor { NSEvent.removeMonitor(monitor) } }
    return alert.runModal()
  }

  func update(_ remaining: Int) {
    label.textColor = remaining <= 5 ? .labelColor : .secondaryLabelColor
    label.stringValue = "\(remaining) 秒后自动恢复"
    label.setAccessibilityLabel(label.stringValue)
  }
}
