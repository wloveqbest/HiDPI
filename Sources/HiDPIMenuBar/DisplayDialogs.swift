import AppKit
import HiDPICore

extension NSAlert {
  /// Position after AppKit has sized the text and buttons. The invisible
  /// built-in display must not receive a dialog intended for the external one.
  @MainActor func present(on display: DisplayIdentity?) -> NSApplication.ModalResponse {
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    layout()
    NSApp.activate(ignoringOtherApps: true)
    display?.center(window)
    return runModal()
  }
}

/// Work only with the menu's snapshot while typing. The caller rechecks
/// the live display and mode list before starting any operation.
@MainActor final class CustomResolutionPrompt: NSObject, NSTextFieldDelegate {
  let alert = NSAlert()
  let input = NSTextField(frame: NSRect(x: 0, y: 22, width: 232, height: 24))
  let hint = NSTextField(labelWithString: "")
  private let catalog: DisplayCatalog
  private let canAdd: Bool

  init(_ catalog: DisplayCatalog) {
    self.catalog = catalog
    canAdd = catalog.screen.supportsStartup
    super.init()
    alert.alertStyle = .informational
    alert.messageText = "自定义 HiDPI"
    alert.informativeText = "输入桌面分辨率，例如 2240×1260。"
    input.alignment = .center
    input.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    input.setAccessibilityLabel("桌面分辨率，宽乘高")
    input.placeholderString = "宽 × 高"
    input.stringValue = catalog.current.size.description
    input.delegate = self
    hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    hint.frame = NSRect(x: 0, y: 0, width: 232, height: 17)
    hint.alignment = .center
    let form = NSView(frame: NSRect(x: 0, y: 0, width: 232, height: 46))
    form.addSubview(input)
    form.addSubview(hint)
    alert.accessoryView = form
    alert.addButton(withTitle: "继续")
    alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
    alert.window.initialFirstResponder = input
    refresh()
  }

  private var size: DesktopSize? {
    let fields = input.stringValue.components(separatedBy: CharacterSet(charactersIn: "xX×*＊ｘＸ"))
    guard fields.count == 2,
          let w = Int(fields[0].trimmingCharacters(in: .whitespacesAndNewlines)),
          let h = Int(fields[1].trimmingCharacters(in: .whitespacesAndNewlines)),
          (1...Int(UInt32.max / 2)).contains(w), (1...Int(UInt32.max / 2)).contains(h) else { return nil }
    return DesktopSize(w, h)
  }

  func controlTextDidChange(_ notification: Notification) { refresh() }

  func refresh() {
    func show(_ text: String, enabled: Bool = false) {
      hint.stringValue = text
      hint.textColor = .secondaryLabelColor
      input.setAccessibilityHelp(text)
      alert.buttons[0].isEnabled = enabled
    }
    guard let size else { return show("请按“宽 × 高”输入两个正整数") }
    if let mode = catalog.quickMode(size), mode.hiDPI {
      if mode.sameRendering(as: catalog.current) { return show("当前已使用此 HiDPI 档位") }
      return show("渲染 \(mode.pixels) · 预览 15 秒", enabled: true)
    }
    guard canAdd else { return show("此显示器没有该 HiDPI 档位") }
    guard AirProfile.canRequest(size) else { return show("可补建范围为 640–2560 × 360–1440") }
    show("渲染 \(size.doubled) · 需补建档位", enabled: true)
  }

  func run() -> DesktopSize? {
    guard alert.present(on: catalog.screen) == .alertFirstButtonReturn else { return nil }
    refresh()
    return alert.buttons[0].isEnabled ? size : nil
  }
}
