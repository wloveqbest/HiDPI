import AppKit
import HiDPICore

extension NSAlert {
  /// 由 AppKit 排好文字和按钮后，再将对话框移到目标外屏。
  /// 找不到原屏幕时保留系统默认位置，执行操作前由调用方重新核对。
  @MainActor func present(on display: DisplayIdentity?) -> NSApplication.ModalResponse {
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    layout()
    NSApp.activate(ignoringOtherApps: true)
    display?.center(window)
    return runModal()
  }
}

/// 输入期间只查询打开对话框时的档位，避免每次按键都访问显示驱动。
/// 交回尺寸后，主程序会重新判断该尺寸可以直接预览还是需要补建。
@MainActor final class CustomResolutionPrompt: NSObject, NSTextFieldDelegate {
  private static let width: CGFloat = 232
  let alert = NSAlert()
  let input = NSTextField(frame: NSRect(x: 0, y: 22, width: CustomResolutionPrompt.width, height: 24))
  let hint = NSTextField(labelWithString: "")
  private let catalog: DisplayCatalog
  private let canAdd: Bool

  init(_ catalog: DisplayCatalog) {
    self.catalog = catalog
    canAdd = catalog.screen.supportsStartup
    super.init()
    alert.alertStyle = .informational
    alert.messageText = "自定义 HiDPI"
    alert.informativeText = canAdd ? "输入桌面分辨率，例如 2240×1260。" : "请输入系统已有的 HiDPI 分辨率。"
    input.bezelStyle = .roundedBezel
    input.cell?.usesSingleLineMode = true
    input.alignment = .center
    input.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    input.setAccessibilityLabel("桌面分辨率，宽乘以高")
    input.placeholderString = "宽 × 高"
    input.stringValue = catalog.current.size.description
    input.delegate = self
    hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    hint.frame = NSRect(x: 0, y: 0, width: Self.width, height: 17)
    hint.alignment = .center
    let form = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 46))
    form.addSubview(input)
    form.addSubview(hint)
    alert.accessoryView = form
    alert.addButton(withTitle: "继续").keyEquivalent = "\r"
    alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
    alert.window.initialFirstResponder = input
    refresh()
  }

  private var size: DesktopSize? { DesktopSize(input.stringValue) }

  func controlTextDidChange(_ notification: Notification) { refresh() }

  func refresh() {
    func show(_ text: String, action: String? = nil) {
      hint.stringValue = text
      hint.textColor = .secondaryLabelColor
      input.setAccessibilityHelp(text)
      let next = alert.buttons[0]
      next.title = action ?? "继续"
      next.isEnabled = action != nil
      next.setAccessibilityHelp(text)
    }
    guard let size else { return show("请按“宽 × 高”输入两个正整数") }
    // 系统已有的档位可直接预览，不受新建档位的尺寸限制。
    if let mode = catalog.quickMode(size), mode.hiDPI {
      if mode.sameRendering(as: catalog.current) { return show("当前已使用此 HiDPI 模式") }
      return show("渲染 \(mode.pixels) · 预览 \(DisplayTiming.confirmationSeconds) 秒", action: "预览")
    }
    guard canAdd else { return show("此显示器没有对应的 HiDPI 模式") }
    guard AirProfile.canRequest(size) else { return show("补建范围为宽 640–2560，高 360–1440") }
    // 下一步会核对已安装的配置并显示选项，当前按钮不直接写入。
    show("渲染 \(size.doubled) · 需补建或激活", action: "继续…")
  }

  func run() -> DesktopSize? {
    guard alert.present(on: catalog.screen) == .alertFirstButtonReturn else { return nil }
    refresh()
    return alert.buttons[0].isEnabled ? size : nil
  }
}
